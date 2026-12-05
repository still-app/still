import '../models/app_state_models.dart';
import '../models/wallpaper_asset.dart';
import '../platform/wallpaper_platform.dart';
import 'wallpaper_transaction_store.dart';

/// Normalizes a source page URI for cross-device history matching by
/// stripping tracking query parameters (`utm_*`) and trailing slashes.
String? normalizeHistorySourceUri(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  final cleanQuery = <String, String>{};
  for (final entry in uri.queryParameters.entries) {
    if (!entry.key.toLowerCase().startsWith('utm_')) {
      cleanQuery[entry.key] = entry.value;
    }
  }
  final normalizedPath = uri.path.endsWith('/') && uri.path.length > 1
      ? uri.path.substring(0, uri.path.length - 1)
      : uri.path;
  final normalized = Uri(
    scheme: uri.scheme.toLowerCase(),
    host: uri.host.toLowerCase(),
    port: uri.hasPort ? uri.port : null,
    path: normalizedPath,
    queryParameters: cleanQuery.isEmpty ? null : cleanQuery,
  );
  return normalized.toString();
}

/// Resolves a history entry against local catalog assets when cross-device
/// synced records have a different asset UUID than this device's downloaded file.
WallpaperAsset? resolveHistoryAsset({
  required Iterable<WallpaperAsset> assets,
  Map<String, WallpaperAsset>? byId,
  required String id,
  String? contentHash,
  String? sourceUri,
  String? title,
}) {
  if (id.isNotEmpty) {
    final direct = byId != null
        ? byId[id]
        : assets.where((asset) => asset.id == id).firstOrNull;
    if (direct != null) return direct;
  }
  final normalizedHash = contentHash?.trim().toLowerCase();
  if (normalizedHash != null && normalizedHash.isNotEmpty) {
    for (final asset in assets) {
      if (asset.contentHash?.trim().toLowerCase() == normalizedHash) {
        return asset;
      }
    }
  }
  final normalizedUri = normalizeHistorySourceUri(sourceUri);
  if (normalizedUri != null) {
    for (final asset in assets) {
      if (normalizeHistorySourceUri(asset.sourceUri) == normalizedUri) {
        return asset;
      }
    }
  }
  final normalizedTitle = title?.trim().toLowerCase();
  if (normalizedTitle != null && normalizedTitle.length >= 4) {
    final expectedHost = normalizedUri == null
        ? null
        : Uri.tryParse(normalizedUri)?.host;
    WallpaperAsset? firstTitleMatch;
    for (final asset in assets) {
      if (asset.title.trim().toLowerCase() == normalizedTitle) {
        if (expectedHost == null ||
            Uri.tryParse(asset.sourceUri)?.host.toLowerCase() == expectedHost) {
          return asset;
        }
        firstTitleMatch ??= asset;
      }
    }
    if (firstTitleMatch != null) return firstTitleMatch;
  }
  return null;
}

/// Windows exposes `DISPLAY#Default_Monitor#...` or `legacy_monitor_*` when
/// monitors sleep, wake, or predate native EDID/device-path display IDs.
bool isSyntheticFallbackDisplayId(String id) {
  final lower = id.toLowerCase();
  return lower.contains('display#default_monitor#') ||
      lower.startsWith('legacy_monitor_');
}

/// Resolves a stored journal display ID against active [displays] and known
/// legacy [aliases].
({int target, String name})? resolveHistoryDisplay(
  String? displayId,
  List<DisplayDescriptor> displays, {
  Map<String, String> aliases = const {},
}) {
  if (displayId == null || displays.isEmpty) return null;
  final exact = <String, int>{};
  final lower = <String, int>{};
  for (var i = 0; i < displays.length; i++) {
    final target = i + 1;
    exact[displays[i].id] = target;
    lower[displays[i].id.toLowerCase()] = target;
    for (final alias in displays[i].legacyIds) {
      exact.putIfAbsent(alias, () => target);
      lower.putIfAbsent(alias.toLowerCase(), () => target);
    }
  }
  for (final entry in aliases.entries) {
    final mapped = exact[entry.value] ?? lower[entry.value.toLowerCase()];
    if (mapped != null) {
      exact.putIfAbsent(entry.key, () => mapped);
      lower.putIfAbsent(entry.key.toLowerCase(), () => mapped);
    }
  }
  var resolved = exact[displayId] ?? lower[displayId.toLowerCase()];
  if (resolved == null && isSyntheticFallbackDisplayId(displayId)) {
    final primary = displays.indexWhere((d) => d.isPrimary);
    resolved = (primary >= 0 ? primary : 0) + 1;
  }
  if (resolved == null) return null;
  return (target: resolved, name: displays[resolved - 1].name);
}

/// A disposable view of the ledger. Legacy/offline and remote history keeps
/// its identity; native operation records are replaced from their one ledger.
List<WallpaperHistoryEntry> projectWallpaperHistory({
  required List<WallpaperTransactionHistoryEntry> journal,
  required Iterable<WallpaperHistoryEntry> cached,
  required Iterable<WallpaperAsset> assets,
  required List<DisplayDescriptor> displays,
  Map<String, String> displayAliases = const {},
}) {
  final previous = {for (final entry in cached) entry.id: entry};
  final pictures = {for (final asset in assets) asset.id: asset};
  HistoryAction actionFor(WallpaperTransactionHistoryEntry event) {
    if (event.kind == 'lock_screen' || event.kind == 'undo_lock_screen') {
      return HistoryAction.lockScreen;
    }
    return event.ruleId == null
        ? HistoryAction.desktop
        : HistoryAction.rotation;
  }

  final entries =
      {
        for (final entry in cached)
          if (entry.operationId == null)
            entry.id: (() {
              if (entry.assetPath != null && entry.assetPath!.isNotEmpty) {
                return entry;
              }
              final resolved = resolveHistoryAsset(
                assets: assets,
                byId: pictures,
                id: entry.wallpaperId,
                sourceUri: entry.sourceUri,
                title: entry.title,
              );
              return resolved == null
                  ? entry
                  : entry.withMetadata(
                      title: resolved.title,
                      assetPath: resolved.assetPath,
                      sourceUri: resolved.sourceUri,
                    );
            })(),
        for (final event in journal)
          event.id: (() {
            final action = actionFor(event);
            final isLock = action == HistoryAction.lockScreen;
            final resolved = isLock || event.displayId == null
                ? null
                : resolveHistoryDisplay(
                    event.displayId,
                    displays,
                    aliases: displayAliases,
                  );
            return WallpaperHistoryEntry(
              id: event.id,
              operationId: event.operationId,
              wallpaperId: event.assetId,
              displayId: event.displayId,
              displayName: isLock || event.displayId == null
                  ? null
                  : (resolved?.name ?? previous[event.id]?.displayName),
              action: action,
              displayTarget: isLock
                  ? null
                  : event.displayId == null
                  ? 0
                  : resolved?.target,
              occurredAt: event.appliedAt.toLocal(),
              success: event.succeeded,
              error: event.errorCode,
              title:
                  pictures[event.assetId]?.title ?? previous[event.id]?.title,
              assetPath:
                  pictures[event.assetId]?.assetPath ??
                  previous[event.id]?.assetPath,
              sourceUri:
                  pictures[event.assetId]?.sourceUri ??
                  previous[event.id]?.sourceUri,
            );
          })(),
      }.values.toList()..sort((a, b) {
        final time = b.occurredAt.compareTo(a.occurredAt);
        return time != 0 ? time : b.id.compareTo(a.id);
      });
  return entries.take(100).toList(growable: false);
}
