import 'dart:math';

import '../models/content_policy.dart';
import '../models/wallpaper_asset.dart';
import 'content_policy_controller.dart';
import 'core_library.dart';

/// A persistent, append-only interleaved view of the gallery catalog.
///
/// Existing slot positions stay fixed across restarts, refreshes, and tail
/// appends. Non-favorite items appear at most once in the sequence; favorited
/// items may recur periodically without ever appearing back-to-back.
final class GalleryFeed {
  GalleryFeed(
    this.policy, {
    this.pageSize = 24,
    int? shuffleSeed,
    this.tasteScorer,
  }) : _shuffleSeed = shuffleSeed;

  final ContentPolicyController policy;
  final int pageSize;
  int? _shuffleSeed;
  int? get shuffleSeed => _shuffleSeed;
  void setShuffleSeed(int? seed) => _shuffleSeed = seed;
  final double Function(WallpaperAsset asset)? tasteScorer;
  Map<String, WallpaperAsset> _assets = {};
  List<ContentPolicyCandidate> _candidates = [];
  List<String> _persistedOrder = const [];
  final List<String> _earlierIds = [];
  final Set<String> _displayedIds = {};
  int _revealedCount = 0;
  int _earlierCount = 0;
  Future<void>? _loading;
  Future<bool>? _loadingEarlier;
  bool _started = false;

  bool get _useSlotSequence => policy.activePluginId == null;
  bool get hasPersistedOrder => _persistedOrder.isNotEmpty;

  void setPersistedOrder(Iterable<String> ids) {
    _persistedOrder = List.unmodifiable([
      for (final raw in ids)
        if (raw.trim().isNotEmpty) raw.trim(),
    ]);
  }

  /// Locks the current Home sequence so subsequent refreshes never reorder
  /// existing positions and only append new wallpapers to the tail.
  void lockSequence({bool interleaveFavorites = true}) {
    if (_candidates.isEmpty) return;
    if (_persistedOrder.isEmpty &&
        interleaveFavorites &&
        _shuffleSeed != null &&
        _candidates.length >= 10) {
      final favAssets = [
        for (final asset in _assets.values)
          if (asset.favorite) asset,
      ];
      if (favAssets.isNotEmpty && favAssets.length * 2 <= _candidates.length) {
        _candidates = _interleaveFavorites(
          _candidates,
          favAssets,
          rng: Random(_shuffleSeed! ^ _candidates.length),
        );
      }
    }
    _persistedOrder = List.unmodifiable([
      for (final item in _candidates) item.id,
    ]);
  }

  /// Inserts extra spaced recurrences of a newly favorited wallpaper strictly
  /// ahead of [afterSlot] so earlier slots remain completely fixed.
  void promoteFavoriteInSequence(String id, {int afterSlot = -1}) {
    if (_persistedOrder.isEmpty || _assets[id]?.favorite != true) return;
    final currentOccurrences = _persistedOrder
        .where((entry) => entry == id)
        .length;
    if (currentOccurrences >= 3) return;
    final nextOrder = List<String>.of(_persistedOrder);
    final floor = (afterSlot + 1).clamp(0, nextOrder.length);
    var insertions = 0;
    var target = floor + 10;
    while (target <= nextOrder.length && currentOccurrences + insertions < 3) {
      final prev = target > 0 ? nextOrder[target - 1] : null;
      final next = target < nextOrder.length ? nextOrder[target] : null;
      if (prev != id && next != id) {
        nextOrder.insert(target, id);
        insertions++;
        target += 14;
      } else {
        target++;
      }
    }
    if (insertions > 0) {
      _persistedOrder = List.unmodifiable(nextOrder);
      reconcile(_assets.values);
    }
  }

  void reconcile(Iterable<WallpaperAsset> catalog) {
    final records = catalog.toList();
    final current = {for (final asset in records) asset.id: asset};
    // Keep the displayed representative when two sources supply identical
    // bytes, even if a later source refresh changes catalog enumeration order.
    final visibleIds = _useSlotSequence
        ? _candidates.take(_revealedCount).map((c) => c.id)
        : policy.visibleIds;
    final unique = _mergeDuplicates([
      for (final id in visibleIds)
        if (current[id] case final asset?) asset,
      ...records,
    ]);
    _assets = unique;
    _earlierIds.removeWhere((id) => !unique.containsKey(id));
    _earlierCount = _earlierIds.length;

    if (_persistedOrder.isNotEmpty) {
      final byId = {
        for (final asset in unique.values)
          asset.id: ContentPolicyCandidate(
            asset.id,
            sourceInstanceId: asset.sourceInstanceId,
            sourceInstanceIds: asset.sourceInstanceIds,
          ),
      };
      final preserved = <ContentPolicyCandidate>[];
      final seenNonFavorites = <String>{};
      final covered = <String>{};
      for (final id in _persistedOrder) {
        final candidate = byId[id];
        if (candidate == null) continue;
        final isFavorite = unique[id]?.favorite ?? false;
        if (isFavorite) {
          if (preserved.isNotEmpty && preserved.last.id == id) {
            continue;
          }
          preserved.add(candidate);
          covered.add(id);
        } else if (seenNonFavorites.add(id)) {
          preserved.add(candidate);
          covered.add(id);
        }
      }
      if (preserved.isNotEmpty) {
        final tailAssets = [
          for (final asset in unique.values)
            if (!covered.contains(asset.id)) asset,
        ];
        if (tailAssets.isNotEmpty) {
          var tail = _buildRankedCandidates(tailAssets);
          if (_shuffleSeed != null && tail.length >= 10) {
            final favAssets = [
              for (final asset in unique.values)
                if (asset.favorite) asset,
            ];
            if (favAssets.isNotEmpty && favAssets.length * 2 <= tail.length) {
              tail = _interleaveFavorites(
                tail,
                favAssets,
                previousId: preserved.last.id,
                rng: Random(_shuffleSeed! ^ preserved.length),
              );
            }
          }
          preserved.addAll(tail);
        }
        _candidates = preserved;
        _clampSlotCursors();
        policy.reconcileCandidates(_uniqueCandidatesForPolicy(_candidates));
        return;
      }
    }

    _candidates = _buildRankedCandidates(unique.values);
    _clampSlotCursors();
    policy.reconcileCandidates(_uniqueCandidatesForPolicy(_candidates));
  }

  void _clampSlotCursors() {
    if (_earlierCount > _candidates.length) {
      _earlierCount = _candidates.length;
    }
    final maxForward = (_candidates.length - _earlierCount).clamp(
      0,
      _candidates.length,
    );
    if (_revealedCount > maxForward) {
      _revealedCount = maxForward;
    }
  }

  List<ContentPolicyCandidate> _uniqueCandidatesForPolicy(
    List<ContentPolicyCandidate> items,
  ) {
    final seen = <String>{};
    return [
      for (final item in items)
        if (seen.add(item.id)) item,
    ];
  }

  List<ContentPolicyCandidate> _interleaveFavorites(
    List<ContentPolicyCandidate> batch,
    List<WallpaperAsset> favoriteAssets, {
    String? previousId,
    int interval = 10,
    required Random rng,
  }) {
    if (batch.isEmpty || favoriteAssets.isEmpty) return batch;
    final shuffledFavs = List<WallpaperAsset>.of(favoriteAssets)..shuffle(rng);
    final result = <ContentPolicyCandidate>[];
    var favCursor = 0;
    var nonFavSinceFav = 0;
    String? lastId = previousId;
    for (final item in batch) {
      result.add(item);
      lastId = item.id;
      if (_assets[item.id]?.favorite == true) {
        nonFavSinceFav = 0;
      } else {
        nonFavSinceFav++;
      }
      if (nonFavSinceFav >= interval) {
        for (var tries = 0; tries < shuffledFavs.length; tries++) {
          final fav = shuffledFavs[(favCursor + tries) % shuffledFavs.length];
          if (fav.id != lastId) {
            result.add(
              ContentPolicyCandidate(
                fav.id,
                sourceInstanceId: fav.sourceInstanceId,
                sourceInstanceIds: fav.sourceInstanceIds,
              ),
            );
            lastId = fav.id;
            favCursor = (favCursor + tries + 1) % shuffledFavs.length;
            nonFavSinceFav = 0;
            break;
          }
        }
      }
    }
    return result;
  }

  List<ContentPolicyCandidate> _buildRankedCandidates(
    Iterable<WallpaperAsset> sourceAssets,
  ) {
    final groups = <String, List<ContentPolicyCandidate>>{};
    var longest = 0;
    for (final asset in sourceAssets) {
      final group =
          groups[asset.sourceInstanceId ??
                  asset.sourceInstanceIds.firstOrNull ??
                  asset.source.name] ??=
              [];
      group.add(
        ContentPolicyCandidate(
          asset.id,
          sourceInstanceId: asset.sourceInstanceId,
          sourceInstanceIds: asset.sourceInstanceIds,
        ),
      );
      if (group.length > longest) longest = group.length;
    }
    final orderedGroups = groups.values.toList();
    if (_shuffleSeed case final seed?) {
      final visible = {
        if (_useSlotSequence)
          ..._candidates.take(_revealedCount).map((item) => item.id)
        else
          ...policy.visibleIds,
        ..._earlierIds,
      };
      final seenRanks = policy.exportSeenRanks();
      final rng = Random(seed);
      orderedGroups.shuffle(rng);
      for (final group in orderedGroups) {
        final shown = [
          for (final item in group)
            if (visible.contains(item.id)) item,
        ];
        final freshUnseen = [
          for (final item in group)
            if (!visible.contains(item.id) && !policy.hasSeen(item.id)) item,
        ]..shuffle(rng);
        final priorSeenFavorites = [
          for (final item in group)
            if (!visible.contains(item.id) &&
                policy.hasSeen(item.id) &&
                (_assets[item.id]?.favorite ?? false))
              item,
        ]..shuffle(rng);
        final priorSeenNonFavorites = [
          for (final item in group)
            if (!visible.contains(item.id) &&
                policy.hasSeen(item.id) &&
                !(_assets[item.id]?.favorite ?? false))
              item,
        ]..shuffle(rng);
        void rankBucket(List<ContentPolicyCandidate> bucket) {
          if (tasteScorer case final score?) {
            final keys = <String, double>{
              for (final item in bucket)
                item.id:
                    (_assets[item.id] != null
                            ? score(_assets[item.id]!)
                            : 0.0) *
                        0.70 +
                    (rng.nextDouble() * 0.60 - 0.30),
            };
            bucket.sort((a, b) => (keys[b.id] ?? 0).compareTo(keys[a.id] ?? 0));
          }
        }

        rankBucket(freshUnseen);
        rankBucket(priorSeenFavorites);
        priorSeenNonFavorites.sort(
          (a, b) => (seenRanks[a.id] ?? -1).compareTo(seenRanks[b.id] ?? -1),
        );
        group
          ..clear()
          ..addAll(shown)
          ..addAll(freshUnseen)
          ..addAll(priorSeenFavorites)
          ..addAll(priorSeenNonFavorites);
      }
    }
    return [
      for (var index = 0; index < longest; index++)
        for (final group in orderedGroups)
          if (index < group.length) group[index],
    ];
  }

  bool get shouldReinterleaveInitialFeed {
    if (_persistedOrder.isNotEmpty) return false;
    if (!_started || _assets.isEmpty) return false;
    final visibleIds = _useSlotSequence
        ? _displayedIds.where(_assets.containsKey).toList()
        : policy.visibleIds;
    if (visibleIds.isEmpty || visibleIds.length > pageSize * 2) return false;
    final visibleSources = <String>{
      for (final id in visibleIds)
        if (_assets[id] case final asset?) _assetGroupKey(asset),
    };
    final catalogSources = <String>{
      for (final asset in _assets.values) _assetGroupKey(asset),
    };
    return catalogSources.length > visibleSources.length;
  }

  static String _assetGroupKey(WallpaperAsset asset) =>
      asset.sourceInstanceId ??
      asset.sourceInstanceIds.firstOrNull ??
      asset.source.name;

  int get totalCandidates => _candidates.length;

  List<WallpaperAsset> get allMatched => [
    for (final item in _candidates)
      if (_assets[item.id] case final asset?) asset,
  ];

  int get bufferedCount {
    if (_useSlotSequence) {
      final maxForward = (_candidates.length - _earlierCount).clamp(
        0,
        _candidates.length,
      );
      return (maxForward - _revealedCount).clamp(0, _candidates.length);
    }
    final visible = policy.visibleIds.toSet();
    return _candidates.where((item) => !visible.contains(item.id)).length;
  }

  List<WallpaperAsset> get visible {
    if (_useSlotSequence) {
      if (!_started) {
        if (policy.bridge.available) return const <WallpaperAsset>[];
        return [
          for (final item in _candidates.take(pageSize))
            if (_assets[item.id] case final asset?) asset,
        ];
      }
      return [
        for (final item in _candidates.take(_revealedCount))
          if (_assets[item.id] case final asset?) asset,
      ];
    }
    return [
      for (final id
          in _started
              ? policy.visibleIds
              : policy.bridge.available
              ? const <String>[]
              : _candidates.take(pageSize).map((item) => item.id))
        if (_assets[id] case final asset?) asset,
    ];
  }

  List<WallpaperAsset> get earlierVisible => [
    for (final id in _earlierIds)
      if (_assets[id] case final asset?) asset,
  ];

  bool get hasEarlier {
    if (!_started && policy.bridge.available) return false;
    if (_useSlotSequence) {
      return _revealedCount + _earlierCount < _candidates.length;
    }
    final forward =
        (_started
                ? policy.visibleIds
                : _candidates.take(pageSize).map((item) => item.id))
            .toSet();
    final earlier = _earlierIds.toSet();
    return _candidates.any(
      (item) => !forward.contains(item.id) && !earlier.contains(item.id),
    );
  }

  bool get hasBuffered =>
      _useSlotSequence ? bufferedCount > 0 : policy.hasBuffered;

  Future<void> loadMore() => _loading ??= _append().whenComplete(() {
    _loading = null;
  });

  Future<void> _append() async {
    await policy.appendCandidates(const [], limit: pageSize);
    if (_useSlotSequence) {
      final maxForward = (_candidates.length - _earlierCount).clamp(
        0,
        _candidates.length,
      );
      _revealedCount = (_revealedCount + pageSize).clamp(0, maxForward);
      _displayedIds.addAll(
        _candidates.take(_revealedCount).map((item) => item.id),
      );
    }
    _started = true;
  }

  Future<bool> prependEarlier() =>
      _loadingEarlier ??= _prepend().whenComplete(() {
        _loadingEarlier = null;
      });

  Future<bool> _prepend() async {
    if (_useSlotSequence) {
      final availableTail =
          (_candidates.length - _revealedCount - _earlierCount).clamp(
            0,
            _candidates.length,
          );
      if (availableTail <= 0) return false;
      final endIdx = _candidates.length - _earlierCount;
      final startIdx = max(_revealedCount, endIdx - pageSize);
      final picked = <String>[
        for (var i = endIdx - 1; i >= startIdx; i--) _candidates[i].id,
      ];
      _earlierIds.addAll(picked);
      _earlierCount += picked.length;
      policy.markEmitted(picked);
      _started = true;
      return true;
    }
    final forward =
        (_started
                ? policy.visibleIds
                : _candidates.take(pageSize).map((item) => item.id))
            .toSet();
    final earlier = _earlierIds.toSet();
    final pool = <String>[
      for (final item in _candidates.reversed)
        if (!forward.contains(item.id) && !earlier.contains(item.id)) item.id,
    ];
    if (pool.isEmpty) return false;
    final picked = pool.take(pageSize).toList(growable: false);
    _earlierIds.addAll(picked);
    policy.markEmitted(picked);
    _started = true;
    return true;
  }

  bool ensureAssetVisible(String id, {int? preferredSlot}) {
    final targetIndex =
        (preferredSlot != null &&
            preferredSlot >= 0 &&
            preferredSlot < _candidates.length &&
            _candidates[preferredSlot].id == id)
        ? preferredSlot
        : _candidates.indexWhere((item) => item.id == id);
    if (targetIndex < 0) return false;
    if (_useSlotSequence) {
      if ((_started
              ? targetIndex < _revealedCount
              : (!policy.bridge.available && targetIndex < pageSize)) ||
          _earlierIds.contains(id)) {
        return false;
      }
      final maxForward = (_candidates.length - _earlierCount).clamp(
        0,
        _candidates.length,
      );
      final end = (targetIndex + pageSize).clamp(0, maxForward);
      if (end <= _revealedCount && _started) return false;
      _revealedCount = max(_revealedCount, end);
      _started = true;
      return true;
    }
    if ((_started
            ? policy.visibleIds.contains(id)
            : !policy.bridge.available && targetIndex < pageSize) ||
        _earlierIds.contains(id)) {
      return false;
    }
    policy.ensureEmittedThrough(
      _candidates.map((item) => item.id),
      id,
      tailBuffer: pageSize,
    );
    _started = true;
    return true;
  }

  void reset({bool clearPersistedOrder = false}) {
    if (clearPersistedOrder) _persistedOrder = const [];
    _started = false;
    _revealedCount = 0;
    _earlierCount = 0;
    _earlierIds.clear();
    _displayedIds.clear();
    policy.resetFeed();
    policy.reconcileCandidates(_uniqueCandidatesForPolicy(_candidates));
  }
}

/// Union identities before choosing representatives: a path/hash bridge can
/// connect two earlier groups, and every collapsed source must survive.
Map<String, WallpaperAsset> _mergeDuplicates(List<WallpaperAsset> records) {
  return {
    for (final group in assetIdentityGroups(records, includeContentHash: true))
      group.first.id: group.first.copyWith(
        sourceInstanceIds: List.unmodifiable(
          {
            for (final asset in group) ...[
              if (asset.sourceInstanceId case final id? when id.isNotEmpty) id,
              ...asset.sourceInstanceIds.where((id) => id.isNotEmpty),
            ],
          }.toList()..sort(),
        ),
      ),
  };
}

/// Round-robin interleaves wallpapers across their source instances while
/// preserving relative order within each source.
List<WallpaperAsset> interleaveAssetsBySource(Iterable<WallpaperAsset> assets) {
  final groups = <String, List<WallpaperAsset>>{};
  var longest = 0;
  for (final asset in assets) {
    final key =
        asset.sourceInstanceId ??
        asset.sourceInstanceIds.firstOrNull ??
        asset.source.name;
    final group = groups[key] ??= [];
    group.add(asset);
    if (group.length > longest) longest = group.length;
  }
  return [
    for (var index = 0; index < longest; index++)
      for (final group in groups.values)
        if (index < group.length) group[index],
  ];
}
