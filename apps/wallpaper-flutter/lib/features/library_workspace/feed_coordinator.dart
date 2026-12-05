import '../../models/source_instance.dart';
import '../../models/wallpaper_asset.dart';
import '../../services/content_policy_controller.dart';
import '../../services/gallery_feed.dart';
import '../../services/source_manager.dart';
import 'view_state.dart';

enum _LoadIntent { saved, discover, page, nearEnd }

/// Library pagination owns fetch decisions; widgets supply only a near-end
/// intent. The source manager owns fetching, the policy owns plugin ordering.
class LibraryFeedCoordinator {
  LibraryFeedCoordinator({
    required this.policy,
    required this.onChanged,
    int? shuffleSeed,
    double Function(WallpaperAsset asset)? tasteScorer,
  }) : _feed = GalleryFeed(
         policy,
         shuffleSeed: shuffleSeed,
         tasteScorer: tasteScorer,
       ) {
    policy.addListener(onChanged);
  }
  final ContentPolicyController policy;
  final void Function() onChanged;
  final GalleryFeed _feed;
  SourceManager? _sources;
  Future<void>? _appending;
  Future<bool>? _appendingEarlier;
  Future<void>? _fetching;
  List<WallpaperAsset>? _retainedVisible;
  Set<String> _sourceIds = {};
  bool _accepting = true, _loaded = false, _searchActive = false;
  int? get shuffleSeed => _feed.shuffleSeed;
  void setShuffleSeed(int? seed) => _feed.setShuffleSeed(seed);
  void setPersistedOrder(Iterable<String> ids) => _feed.setPersistedOrder(ids);
  bool get hasPersistedOrder => _feed.hasPersistedOrder;
  bool get shouldReinterleaveInitialFeed => _feed.shouldReinterleaveInitialFeed;
  void lockSequence({bool interleaveFavorites = true}) =>
      _feed.lockSequence(interleaveFavorites: interleaveFavorites);
  void promoteFavoriteInSequence(String id, {int afterSlot = -1}) =>
      _feed.promoteFavoriteInSequence(id, afterSlot: afterSlot);
  bool ensureAssetVisible(String id, {int? preferredSlot}) =>
      _feed.ensureAssetVisible(id, preferredSlot: preferredSlot);
  bool get loading => _appending != null || _fetching != null;
  bool get loadingEarlier => _appendingEarlier != null;
  bool get hasBuffered => _feed.hasBuffered;
  bool get hasEarlier => _feed.hasEarlier;
  bool get waitingForSources => _sources?.waitingForSources ?? false;
  bool get waitingForWifi => _sources?.waitingForWifi ?? false;
  String? get sourceError => _sources?.globalError;
  bool get searchActive => _searchActive;
  bool get hasSearchableSources => _sources?.hasSearchableSources ?? false;
  int get totalMatched => _feed.totalCandidates;
  List<WallpaperAsset> get allMatched => _feed.allMatched;
  List<WallpaperAsset> get visible => _feed.visible.isNotEmpty
      ? _feed.visible
      : (_retainedVisible ?? _feed.visible);
  List<WallpaperAsset> get earlierVisible => _feed.earlierVisible;
  Future<void> get pending async {
    await _appending;
    await _appendingEarlier;
    await _fetching;
  }

  LibraryFeedState get state {
    final sources = _sources;
    return LibraryFeedState(
      loading: loading,
      busy: sources?.busy ?? false,
      waitingForWifi: waitingForWifi,
      waitingForSources: waitingForSources,
      hasMore: sources?.hasMore(_sourceIds) ?? false,
      hasUnfetched: sources?.hasUnfetched(_sourceIds) ?? false,
      hasBuffered: hasBuffered,
      canRefresh:
          _accepting &&
          !(sources?.busy ?? false) &&
          (sources?.canUpdateLibrary(_sourceIds) ?? false),
      error: sourceError,
      updateLabel: sources?.updatingSource,
      instances: [
        for (final instance in sources?.instances ?? const <SourceInstance>[])
          LibrarySourceInstanceSummary(
            id: instance.id,
            pluginId: instance.pluginId,
            name: instance.name,
            enabled: instance.effectiveEnabled,
            failures: {
              for (final failure in sources!.failures.entries)
                if (failure.key.$1 == instance.id)
                  failure.key.$2: failure.value,
            },
          ),
      ],
    );
  }

  void attach(SourceManager sources) {
    if (_sources != null) throw StateError('Source manager already attached');
    _sources = sources;
    sources.addListener(onChanged);
  }

  void reconcile(
    Iterable<WallpaperAsset> assets,
    LibraryQuery query,
    Iterable<WallpaperSource> sourceCatalog, {
    bool reset = false,
    bool clearPersistedOrder = false,
    Set<String> bannedIds = const {},
    int minDisplayWidth = 0,
    int minDisplayHeight = 0,
  }) {
    _sourceIds =
        query.sourceFilters ??
        sourceCatalog.map((source) => source.name).toSet();
    _searchActive = query.search.trim().isNotEmpty;
    _feed.reconcile(
      assets.where(
        (asset) =>
            !bannedIds.contains(asset.id) &&
            query.matches(
              asset,
              minDisplayWidth: minDisplayWidth,
              minDisplayHeight: minDisplayHeight,
            ),
      ),
    );
    if (reset) {
      _retainedVisible = null;
      _loaded = false;
      _feed.reset(clearPersistedOrder: clearPersistedOrder);
    } else if (_feed.shouldReinterleaveInitialFeed) {
      if (_feed.visible.isNotEmpty) {
        _retainedVisible = List.unmodifiable(_feed.visible);
      }
      _loaded = false;
      _feed.reset(clearPersistedOrder: false);
    }
  }

  Future<void> loadSavedPage() => _load(_LoadIntent.saved);

  Future<void> startDiscovery() => _load(_LoadIntent.discover);

  Future<void> ensureMore({bool nearEnd = false}) =>
      _load(nearEnd ? _LoadIntent.nearEnd : _LoadIntent.page);

  Future<bool> loadEarlier() {
    if (!_accepting || _searchActive) return Future.value(false);
    if (_appendingEarlier case final running?) return running;
    if (!_feed.hasEarlier) return Future.value(false);
    final task = _feed.prependEarlier();
    _appendingEarlier = task;
    onChanged();
    return task.whenComplete(() {
      _appendingEarlier = null;
      onChanged();
    });
  }

  /// Immediately reveals a buffered local page (e.g. after toggling a filter)
  /// without waiting for any in-flight background network source update.
  Future<void> ensureBufferedPage() {
    if (!_accepting || !_feed.hasBuffered) return Future.value();
    if (_loaded && _feed.visible.length >= _feed.pageSize) {
      return Future.value();
    }
    return _appendBuffered();
  }

  Future<void> _appendBuffered() {
    if (_appending case final running?) return running;
    final task = () async {
      await _feed.loadMore();
      _loaded = true;
      _retainedVisible = null;
    }();
    _appending = task;
    onChanged();
    return task.whenComplete(() {
      _appending = null;
      onChanged();
    });
  }

  Future<void> _load(_LoadIntent intent) {
    if (!_accepting) return Future.value();
    final nearEnd = intent == _LoadIntent.nearEnd;
    final needsInitialFill = !_loaded || _feed.visible.length < _feed.pageSize;
    final canAppend =
        _appending == null &&
        (needsInitialFill || nearEnd) &&
        _feed.hasBuffered;
    final sources = _sources;
    final totalCached = _feed.visible.length + _feed.bufferedCount;
    final hasEnoughCachedForStartup =
        intent == _LoadIntent.discover && totalCached >= _feed.pageSize;
    final canFetchForIntent = switch (intent) {
      _LoadIntent.saved => false,
      _LoadIntent.discover =>
        !hasEnoughCachedForStartup &&
            (sources?.hasUnfetched(_sourceIds) ?? false),
      _LoadIntent.page =>
        totalCached < _feed.pageSize &&
            (sources?.hasUnfetched(_sourceIds) ?? false),
      _LoadIntent.nearEnd =>
        _feed.bufferedCount < _feed.pageSize &&
            ((sources?.hasUnfetched(_sourceIds) ?? false) ||
                (sources?.hasMore(_sourceIds) ?? false)),
    };
    final wantFetch =
        !_searchActive &&
        _fetching == null &&
        sources != null &&
        !sources.busy &&
        !sources.waitingForWifi &&
        sources.globalError == null &&
        sources.canUpdateLibrary(_sourceIds) &&
        canFetchForIntent;
    if (!canAppend && !wantFetch) {
      return _appending ?? _fetching ?? Future.value();
    }

    Future<void> appendTask = Future.value();
    if (canAppend) {
      appendTask = _appendBuffered();
    }

    if (!wantFetch) return appendTask;

    // On normal page or near-end checks, skip network fetch if local buffer
    // already holds a full unseen page ahead. On startup discovery, never burn
    // online API quota if the local cache already has at least a full page.
    final shouldFetchAfterAppend =
        intent == _LoadIntent.discover && !hasEnoughCachedForStartup ||
        !canAppend ||
        (intent == _LoadIntent.page && totalCached < _feed.pageSize) ||
        (nearEnd && _feed.bufferedCount < _feed.pageSize);
    if (!shouldFetchAfterAppend) return appendTask;

    final fetchTask = () async {
      if (canAppend) await appendTask;
      if (!_accepting) return;
      final cachedNow = _feed.visible.length + _feed.bufferedCount;
      final stillNeedsFetch = switch (intent) {
        _LoadIntent.saved => false,
        _LoadIntent.discover => cachedNow < _feed.pageSize,
        _LoadIntent.page => cachedNow < _feed.pageSize,
        _LoadIntent.nearEnd => _feed.bufferedCount < _feed.pageSize,
      };
      if (!stillNeedsFetch) {
        return;
      }
      final currentSources = _sources;
      if (currentSources == null ||
          currentSources.busy ||
          currentSources.waitingForWifi ||
          currentSources.globalError != null) {
        return;
      }
      final initial = currentSources.hasUnfetched(_sourceIds);
      if (!currentSources.canUpdateLibrary(_sourceIds) ||
          (!initial &&
              !(intent == _LoadIntent.nearEnd &&
                  currentSources.hasMore(_sourceIds)))) {
        return;
      }
      await currentSources.updateLibrary(
        _sourceIds,
        more: !initial,
        onlyUnfetched: initial,
        foldersOnly: false,
      );
      if (_accepting && _feed.hasBuffered) {
        await _appendBuffered();
      }
    }();
    _fetching = fetchTask;
    onChanged();
    return fetchTask.whenComplete(() {
      _fetching = null;
      onChanged();
    });
  }

  /// Streams newly downloaded wallpapers onto the Home grid as soon as each
  /// source finishes, without waiting for slower providers in the same batch.
  Future<void> revealStreamedBatch() async {
    if (!_accepting || !_feed.hasBuffered) return;
    if (_retainedVisible == null &&
        _appending == null &&
        _fetching == null &&
        _feed.visible.length >= _feed.pageSize) {
      return;
    }
    await _appendBuffered();
  }

  Future<OnlineSearchResult> searchOnline(
    String query, {
    Set<String>? sourceFilters,
  }) async {
    final sources = _sources;
    if (sources == null || !_accepting) return const OnlineSearchResult();
    return sources.searchOnline(query, pluginIds: sourceFilters);
  }

  Future<void> updateSources({bool retry = false}) {
    if (!_accepting) return Future.value();
    if (_fetching case final pending?) return pending;
    final sources = _sources;
    if (sources == null || sources.busy) return Future.value();
    final task = () async {
      await sources.updateLibrary(_sourceIds, retry: retry);
      if (_accepting && _feed.hasBuffered) {
        await _appendBuffered();
      }
    }();
    _fetching = task;
    onChanged();
    return task.whenComplete(() {
      _fetching = null;
      onChanged();
    });
  }

  Future<void> suspend() async {
    _accepting = false;
    await pending;
  }

  void resume() {
    _accepting = true;
  }

  void dispose() {
    _accepting = false;
    policy.removeListener(onChanged);
    _sources?.removeListener(onChanged);
  }
}
