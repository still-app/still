import '../models/app_state_models.dart';
import '../models/wallpaper_asset.dart';
import '../platform/wallpaper_platform.dart';
import 'wallpaper_transaction_store.dart';

/// A disposable view of the ledger. Legacy/offline and remote history keeps
/// its identity; native operation records are replaced from their one ledger.
List<WallpaperHistoryEntry> projectWallpaperHistory({
  required List<WallpaperTransactionHistoryEntry> journal,
  required Iterable<WallpaperHistoryEntry> cached,
  required Iterable<WallpaperAsset> assets,
  required List<DisplayDescriptor> displays,
}) {
  final previous = {for (final entry in cached) entry.id: entry};
  final pictures = {for (final asset in assets) asset.id: asset};
  final targets = {
    for (var i = 0; i < displays.length; i++) displays[i].id: i + 1,
    for (var i = 0; i < displays.length; i++)
      for (final alias in displays[i].legacyIds) alias: i + 1,
  };
  HistoryAction actionFor(WallpaperTransactionHistoryEntry event) {
    if (event.kind == 'lock_screen' || event.kind == 'undo_lock_screen') {
      return HistoryAction.lockScreen;
    }
    return event.ruleId == null
        ? HistoryAction.desktop
        : HistoryAction.rotation;
  }

  int? targetFor(WallpaperTransactionHistoryEntry event) {
    if (actionFor(event) == HistoryAction.lockScreen) return null;
    return event.displayId == null ? 0 : targets[event.displayId];
  }

  final entries =
      {
        for (final entry in cached)
          if (entry.operationId == null) entry.id: entry,
        for (final event in journal)
          event.id: WallpaperHistoryEntry(
            id: event.id,
            operationId: event.operationId,
            wallpaperId: event.assetId,
            displayId: event.displayId,
            action: actionFor(event),
            displayTarget: targetFor(event),
            occurredAt: event.appliedAt.toLocal(),
            success: event.succeeded,
            error: event.errorCode,
            title: pictures[event.assetId]?.title ?? previous[event.id]?.title,
            assetPath:
                pictures[event.assetId]?.assetPath ??
                previous[event.id]?.assetPath,
            sourceUri:
                pictures[event.assetId]?.sourceUri ??
                previous[event.id]?.sourceUri,
          ),
      }.values.toList()..sort((a, b) {
        final time = b.occurredAt.compareTo(a.occurredAt);
        return time != 0 ? time : b.id.compareTo(a.id);
      });
  return entries.take(100).toList(growable: false);
}
