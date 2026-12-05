import 'dart:io';

import 'package:flutter/foundation.dart' show immutable;

import '../../services/core_bridge.dart';
import '../../services/core_favorites.dart';
import '../../services/core_hidden_assets.dart';
import '../../services/local_library_repository.dart';
import 'catalog.dart';

/// Immutable raw row from the SQLite `history_events` table, spanning both
/// main-window transactions and background daemon applies.
@immutable
final class CoreHistoryEvent {
  const CoreHistoryEvent({
    required this.id,
    required this.assetId,
    this.displayId,
    this.ruleId,
    required this.appliedAt,
    required this.succeeded,
  });

  final String id;
  final String assetId;
  final String? displayId;
  final String? ruleId;
  final DateTime appliedAt;
  final bool succeeded;
}

/// A read result stays detached until the controller commits its projection.
/// Reconcile against intent versions at that boundary, after all awaited work.
final class LibraryFavoriteSnapshot {
  LibraryFavoriteSnapshot(Set<String> ids, Map<String, int> versions)
    : _ids = Set.unmodifiable(ids),
      _versions = Map.unmodifiable(versions);

  final Set<String> _ids;
  final Map<String, int> _versions;

  void mergeInto(Set<String> current, Map<String, int> versions) {
    for (final id in {..._ids, ...current}) {
      if (versions[id] != _versions[id]) continue;
      if (_ids.contains(id)) {
        current.add(id);
      } else {
        current.remove(id);
      }
    }
  }
}

/// Encapsulates Rust SQLite core synchronization for the library workspace:
/// snapshot hydration, local-folder indexing, favorites/hidden restoration,
/// and non-blocking bounded background palette backfill.
final class LibraryCoreSync {
  LibraryCoreSync({
    required this.core,
    required this.libraryItemsPath,
    required this.catalog,
    required this.localStore,
    required this.favorites,
    required this.hidden,
  });

  final CoreBridge core;
  final String libraryItemsPath;
  final LibraryCatalog catalog;
  final LocalLibraryStore localStore;
  final CoreFavorites favorites;
  final CoreHiddenAssets hidden;

  bool _backfillingPalettes = false;
  bool _backfillingThumbnails = false;
  List<CoreHistoryEvent> _recentCoreHistory = const [];
  List<CoreHistoryEvent> get recentCoreHistory => _recentCoreHistory;

  Future<void> readSources({Set<String> knownExistingPaths = const {}}) async {
    if (!core.available) return;
    final snapshot = await core.request('snapshot', const {
      'history_limit': 500,
    });
    if (snapshot is! Map || snapshot['assets'] is! List) {
      throw const FormatException('Invalid core library');
    }
    if (snapshot['history'] case final List rawHistory) {
      final parsed = <CoreHistoryEvent>[];
      for (final item in rawHistory) {
        if (item is! Map) continue;
        final id = item['id'];
        final assetId = item['asset_id'];
        final appliedAtRaw = item['applied_at'];
        final appliedAt = appliedAtRaw is String
            ? DateTime.tryParse(appliedAtRaw)
            : null;
        if (id is! String ||
            id.isEmpty ||
            assetId is! String ||
            assetId.isEmpty ||
            appliedAt == null) {
          continue;
        }
        parsed.add(
          CoreHistoryEvent(
            id: id,
            assetId: assetId,
            displayId: item['display_id'] as String?,
            ruleId: item['rule_id'] as String?,
            appliedAt: appliedAt.toUtc(),
            succeeded: item['succeeded'] != false,
          ),
        );
      }
      parsed.sort((a, b) {
        final cmp = b.appliedAt.compareTo(a.appliedAt);
        return cmp != 0 ? cmp : b.id.compareTo(a.id);
      });
      _recentCoreHistory = List.unmodifiable(parsed);
    }
    final candidates = <({Map<String, Object?> row, String path})>[];
    for (final raw in snapshot['assets'] as List) {
      final row = (raw as Map).cast<String, Object?>();
      if (row['local_path'] case final String path
          when row['deleted_at'] == null) {
        candidates.add((row: row, path: path));
      }
    }
    final records = <Map<String, Object?>>[];
    final toCheck = <({Map<String, Object?> row, String path})>[];
    for (final item in candidates) {
      if (knownExistingPaths.contains(item.path)) {
        records.add(item.row);
      } else {
        toCheck.add(item);
      }
    }
    if (toCheck.isNotEmpty) {
      final present = <Map<String, Object?>>{};
      for (var start = 0; start < toCheck.length; start += 8) {
        final batch = toCheck.sublist(
          start,
          (start + 8).clamp(0, toCheck.length),
        );
        final exists = await Future.wait(
          batch.map((item) => File(item.path).exists()),
        );
        for (var i = 0; i < batch.length; i++) {
          if (exists[i]) present.add(batch[i].row);
        }
      }
      // Preserve original snapshot order when merging checked items back.
      records
        ..clear()
        ..addAll(
          candidates
              .where(
                (item) =>
                    knownExistingPaths.contains(item.path) ||
                    present.contains(item.row),
              )
              .map((item) => item.row),
        );
    }
    catalog.replaceCore(
      records,
      snapshot.containsKey('sourceMemberships')
          ? (snapshot['sourceMemberships'] as List)
                .map((row) => (row as Map).cast<String, Object?>())
                .toList()
          : null,
    );
  }

  Future<({LibraryFavoriteSnapshot? favorites, Set<String>? hidden})>
  indexAndRestore({
    required Set<String> currentFavorites,
    required Map<String, int> favoriteVersions,
    required Set<String> currentBanned,
  }) async {
    if (!core.available) {
      return (favorites: null, hidden: null);
    }
    await core.request('scan_path', {
      'path': libraryItemsPath,
      'known_content_hashes': localStore is LocalLibraryContentHashes
          ? (localStore as LocalLibraryContentHashes).scannedContentHashes
          : const <String, String>{},
    });
    final versionsSnapshot = Map<String, int>.of(favoriteVersions);
    final restoredFavorites = await favorites.restore(Set.of(currentFavorites));
    Set<String>? restoredHidden;
    try {
      restoredHidden = await hidden.restore(Set.of(currentBanned));
    } catch (_) {
      // Minimal test bridges may not implement hidden_assets RPCs.
    }
    return (
      favorites: LibraryFavoriteSnapshot(restoredFavorites, versionsSnapshot),
      hidden: restoredHidden,
    );
  }

  Future<int> backfillThumbnails({
    required bool Function() isActive,
    int batchSize = 12,
    int maxRounds = 32,
  }) async {
    if (_backfillingThumbnails || !core.available || !isActive()) return 0;
    _backfillingThumbnails = true;
    var updatedTotal = 0;
    try {
      for (var round = 0; round < maxRounds && isActive(); round++) {
        final raw = await core.request('backfill_thumbnails', {
          'limit': batchSize,
        });
        if (raw is! Map) break;
        final updated = (raw['updated'] as num?)?.toInt() ?? 0;
        final remaining = (raw['remaining'] as num?)?.toInt() ?? 0;
        updatedTotal += updated;
        if (remaining <= 0) break;
      }
    } catch (_) {
      // Optional background thumbnail backfill must never interrupt gallery UX.
    } finally {
      _backfillingThumbnails = false;
    }
    return updatedTotal;
  }

  Future<int> backfillPalettes({
    required bool Function() isActive,
    int batchSize = 16,
    int maxRounds = 32,
  }) async {
    if (_backfillingPalettes || !core.available || !isActive()) return 0;
    _backfillingPalettes = true;
    var updatedTotal = 0;
    try {
      for (var round = 0; round < maxRounds && isActive(); round++) {
        final raw = await core.request('backfill_palettes', {
          'limit': batchSize,
        });
        if (raw is! Map) break;
        final updated = (raw['updated'] as num?)?.toInt() ?? 0;
        final remaining = (raw['remaining'] as num?)?.toInt() ?? 0;
        updatedTotal += updated;
        if (remaining <= 0) break;
      }
    } catch (_) {
      // Optional background palette backfill must never interrupt gallery UX.
    } finally {
      _backfillingPalettes = false;
    }
    return updatedTotal;
  }
}
