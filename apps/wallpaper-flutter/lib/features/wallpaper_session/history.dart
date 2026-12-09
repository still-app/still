import 'package:flutter/foundation.dart';

import '../../models/app_state_models.dart';
import '../../models/asset_identity.dart';
import '../../models/persisted_app_data.dart';
import '../../models/wallpaper_asset.dart';
import '../../platform/wallpaper_platform.dart';
import '../../services/wallpaper_history_projection.dart';
import '../../services/wallpaper_operations_service.dart';

/// Owns the disposable ledger projection and legacy/offline history. Native
/// results are read from the existing transaction store, never recorded twice.
final class WallpaperHistory extends ChangeNotifier {
  WallpaperHistory({
    required this.operations,
    required this.assets,
    required this.displays,
    required this.newId,
    required this.persist,
    this.displayAliases,
  });

  final WallpaperOperationsService operations;
  final Iterable<WallpaperAsset> Function() assets;
  final List<DisplayDescriptor> Function() displays;
  final String Function() newId;
  final VoidCallback persist;
  final Map<String, String> Function()? displayAliases;
  final List<WallpaperHistoryEntry> _entries = [];
  bool _disposed = false;
  String? _error;
  List<WallpaperHistoryEntry> get entries => List.unmodifiable(_entries);
  String? get error => _error;

  void recordError(Object? failure) {
    _error = failure?.toString();
    _changed();
  }

  Future<void> refresh() async {
    if (_disposed || !operations.durable) return;
    final journal = await operations.transactions.store.history();
    if (_disposed) return;
    _replace(
      projectWallpaperHistory(
        journal: journal,
        cached: _entries,
        assets: assets(),
        displays: displays(),
        displayAliases: displayAliases?.call() ?? const {},
      ),
    );
  }

  /// Re-resolves cached entries once display enumeration or alias migration
  /// completes so startup ordering never freezes false disconnected labels.
  void reprojectDisplays() {
    if (_disposed) return;
    final currentDisplays = displays();
    if (currentDisplays.isEmpty) return;
    final currentAliases = displayAliases?.call() ?? const {};
    var changed = false;
    for (var i = 0; i < _entries.length; i++) {
      final entry = _entries[i];
      if (entry.action == HistoryAction.lockScreen || entry.displayId == null) {
        continue;
      }
      final resolved = resolveHistoryDisplay(
        entry.displayId,
        currentDisplays,
        aliases: currentAliases,
      );
      final nextTarget = resolved?.target;
      final nextName = resolved?.name ?? entry.displayName;
      if (nextTarget != entry.displayTarget || nextName != entry.displayName) {
        _entries[i] = entry.withDisplay(
          displayTarget: nextTarget,
          displayName: nextName,
        );
        changed = true;
      }
    }
    if (changed) _changed();
  }

  void restore(Iterable<PersistedHistoryItem> saved) {
    _entries
      ..clear()
      ..addAll([
        for (final item in saved)
          if (HistoryAction.values
                  .where((value) => value.name == item.action)
                  .firstOrNull
              case final action?)
            WallpaperHistoryEntry(
              id: item.id,
              wallpaperId: item.wallpaperId,
              action: action,
              displayTarget: item.displayTarget,
              occurredAt: item.occurredAt.toLocal(),
              success: item.success,
              error: item.error,
              title: item.title,
              assetPath: item.assetPath,
              sourceUri: item.sourceUri,
              operationId: item.operationId,
              displayId: item.displayId,
              displayName: item.displayName,
            ),
      ]);
    _changed();
  }

  List<PersistedHistoryItem> get saved => [
    for (final entry in _entries)
      PersistedHistoryItem(
        id: entry.id,
        wallpaperId: entry.wallpaperId,
        action: entry.action.name,
        displayTarget: entry.displayTarget,
        occurredAt: entry.occurredAt,
        success: entry.success,
        error: entry.error,
        title: entry.title,
        assetPath: entry.assetPath,
        sourceUri: entry.sourceUri,
        operationId: entry.operationId,
        displayId: entry.displayId,
        displayName: entry.displayName,
      ),
  ];

  WallpaperHistoryEntry record(
    String assetId,
    HistoryAction action,
    int? target, {
    bool success = true,
    String? error,
    String? title,
    String? assetPath,
    String? sourceUri,
    bool notifyPersistence = true,
  }) {
    final asset = assets().where((item) => item.id == assetId).firstOrNull;
    final currentDisplays = displays();
    final matchedDisplay =
        action != HistoryAction.lockScreen &&
            target != null &&
            target > 0 &&
            target <= currentDisplays.length
        ? currentDisplays[target - 1]
        : null;
    final entry = WallpaperHistoryEntry(
      id: newId(),
      wallpaperId: assetId,
      action: action,
      displayTarget: target,
      occurredAt: DateTime.now(),
      success: success,
      error: error,
      title: title ?? asset?.title,
      assetPath: assetPath ?? asset?.assetPath,
      sourceUri: sourceUri ?? asset?.sourceUri,
      displayId: matchedDisplay?.id,
      displayName: matchedDisplay?.name,
    );
    if (operations.durable && isCoreAssetId(assetId)) {
      final index = _entries.indexWhere(
        (record) =>
            record.operationId == operations.lastOperationId &&
            record.wallpaperId == assetId &&
            (record.displayTarget == target || target == 0),
      );
      if (index < 0) return entry;
      final enriched = _entries[index] = _entries[index].withMetadata(
        title: entry.title,
        assetPath: entry.assetPath,
        sourceUri: entry.sourceUri,
      );
      _changed(save: notifyPersistence);
      return enriched;
    }
    _entries.insert(0, entry);
    if (_entries.length > 100) _entries.removeLast();
    _changed(save: notifyPersistence);
    return entry;
  }

  /// Used for accepted sync events; decoding remains with the sync protocol.
  void merge(String id, WallpaperHistoryEntry? entry) {
    _entries.removeWhere((item) => item.id == id);
    if (entry != null) _entries.add(entry);
    _entries.sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
    if (_entries.length > 100) _entries.removeRange(100, _entries.length);
    _changed(save: true);
  }

  void removeLegacy(
    WallpaperHistoryEntry? entry, {
    bool notifyPersistence = true,
  }) {
    if (entry == null || entry.operationId != null) return;
    if (_entries.remove(entry)) _changed(save: notifyPersistence);
  }

  /// The session calls this inside its one execution queue.
  Future<void> clear() async {
    try {
      if (operations.durable)
        await operations.transactions.store.clearHistory();
      _entries.clear();
      _error = null;
      _changed(save: true);
    } catch (failure) {
      recordError(failure);
    }
  }

  void _replace(Iterable<WallpaperHistoryEntry> entries) {
    _entries
      ..clear()
      ..addAll(entries);
    _changed(save: true);
  }

  void _changed({bool save = false}) {
    if (_disposed) return;
    if (save) persist();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
