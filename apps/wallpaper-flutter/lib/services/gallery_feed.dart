import 'dart:math';

import '../models/content_policy.dart';
import '../models/wallpaper_asset.dart';
import 'content_policy_controller.dart';
import 'core_library.dart';

/// A paged view of the catalog. Fetching sources stays with SourceManager;
/// plugins order future pages without moving pictures already on screen.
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
  final List<String> _earlierIds = [];
  Future<void>? _loading;
  Future<bool>? _loadingEarlier;
  bool _started = false;

  void reconcile(Iterable<WallpaperAsset> catalog) {
    final records = catalog.toList();
    final current = {for (final asset in records) asset.id: asset};
    // Keep the displayed representative when two sources supply identical
    // bytes, even if a later source refresh changes catalog enumeration order.
    final unique = _mergeDuplicates([
      for (final id in policy.visibleIds)
        if (current[id] case final asset?) asset,
      ...records,
    ]);
    _assets = unique;
    _earlierIds.removeWhere((id) => !unique.containsKey(id));
    final groups = <String, List<ContentPolicyCandidate>>{};
    var longest = 0;
    for (final asset in unique.values) {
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
      final visible = {...policy.visibleIds, ..._earlierIds};
      final rng = Random(seed);
      // Shuffle group rotation order and unshown candidates inside each group
      // so every session opens with a fresh cross-source interleaved gallery
      // without ever moving pictures already displayed on screen.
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
        final priorSeen = [
          for (final item in group)
            if (!visible.contains(item.id) && policy.hasSeen(item.id)) item,
        ]..shuffle(rng);
        void rankBucket(List<ContentPolicyCandidate> bucket) {
          if (tasteScorer case final score?) {
            // 70% local taste affinity + 30% fresh serendipity jitter so unseen
            // candidates adapt gently without collapsing discovery diversity.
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
        rankBucket(priorSeen);
        group
          ..clear()
          ..addAll(shown)
          ..addAll(freshUnseen)
          ..addAll(priorSeen);
      }
    }
    _candidates = [
      for (var index = 0; index < longest; index++)
        for (final group in orderedGroups)
          if (index < group.length) group[index],
    ];
    policy.reconcileCandidates(_candidates);
  }

  bool get shouldReinterleaveInitialFeed {
    if (!_started || _assets.isEmpty) return false;
    final visibleIds = policy.visibleIds;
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
    final visible = policy.visibleIds.toSet();
    return _candidates.where((item) => !visible.contains(item.id)).length;
  }

  List<WallpaperAsset> get visible => [
    for (final id
        in _started
            ? policy.visibleIds
            : policy.bridge.available
            ? const <String>[]
            : _candidates.take(pageSize).map((item) => item.id))
      if (_assets[id] case final asset?) asset,
  ];

  List<WallpaperAsset> get earlierVisible => [
    for (final id in _earlierIds)
      if (_assets[id] case final asset?) asset,
  ];

  bool get hasEarlier {
    if (!_started && policy.bridge.available) return false;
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

  bool get hasBuffered => policy.hasBuffered;

  Future<void> loadMore() => _loading ??= _append().whenComplete(() {
    _loading = null;
  });

  Future<void> _append() async {
    await policy.appendCandidates(const [], limit: pageSize);
    _started = true;
  }

  Future<bool> prependEarlier() =>
      _loadingEarlier ??= _prepend().whenComplete(() {
        _loadingEarlier = null;
      });

  Future<bool> _prepend() async {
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

  void reset() {
    _started = false;
    _earlierIds.clear();
    policy.resetFeed();
    policy.reconcileCandidates(_candidates);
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
    final bucket = groups.putIfAbsent(key, () => []);
    bucket.add(asset);
    if (bucket.length > longest) longest = bucket.length;
  }
  if (groups.length <= 1) return assets.toList(growable: false);
  final buckets = groups.values.toList(growable: false);
  return [
    for (var row = 0; row < longest; row++)
      for (final bucket in buckets)
        if (row < bucket.length) bucket[row],
  ];
}
