import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/asset_identity.dart';
import '../../models/wallpaper_asset.dart';
import '../../services/automation_controller.dart';
import '../../services/content_policy_controller.dart';
import '../../services/core_bridge.dart';
import '../../services/core_favorites.dart';
import '../../services/core_hidden_assets.dart';
import '../../services/gallery_feed.dart';
import '../../services/library_metadata_service.dart';
import '../../services/local_library_repository.dart';
import '../../services/local_taste_profile.dart';
import '../../services/source_manager.dart';
import 'catalog.dart';
import 'core_sync.dart';
import 'dock_slices.dart';
import 'feed_coordinator.dart';
import 'masonry_tracker.dart';
import 'view_state.dart';
import 'watch_coordinator.dart';

export 'catalog.dart' show LibraryCatalogSnapshot;
export 'dock_slices.dart';
export 'view_state.dart';

part 'controller_projection.dart';

/// Owns the complete library workspace. Persistence, wallpaper application and
/// global navigation consume its snapshots; none can mutate its collections.
class LibraryWorkspaceController extends ChangeNotifier {
  LibraryWorkspaceController({
    required this.core,
    required this.localStore,
    required this.libraryItemsPath,
    required this.metadata,
    required this.contentPolicy,
    SourceManager? sourceManager,
    List<WallpaperAsset> initialAssets = const [],
    Iterable<WallpaperSource> sourceCatalog = const [],
    this.onChanged,
    int? shuffleSeed,
    (int, int) Function()? primaryDisplaySize,
    LocalTasteProfile? tasteProfile,
    bool Function()? isBootstrapping,
  }) : _favorites = {
         for (final asset in initialAssets)
           if (asset.favorite) asset.id,
       },
       _sources = sourceCatalog.toList(),
       _coreFavorites = CoreFavorites(core),
       _coreHidden = CoreHiddenAssets(core),
       _primaryDisplaySize = primaryDisplaySize,
       _isBootstrapping = isBootstrapping,
       taste = tasteProfile ?? LocalTasteProfile(storagePath: '') {
    _catalog = LibraryCatalog(metadata: metadata, initialAssets: initialAssets);
    _catalog.setSourceLabels(_sources);
    _coreSync = LibraryCoreSync(
      core: core,
      libraryItemsPath: libraryItemsPath,
      catalog: _catalog,
      localStore: localStore,
      favorites: _coreFavorites,
      hidden: _coreHidden,
    );
    _feed = LibraryFeedCoordinator(
      policy: contentPolicy,
      onChanged: _feedChanged,
      shuffleSeed: shuffleSeed,
      tasteScorer: taste.score,
    );
    if (sourceManager != null) _feed.attach(sourceManager);
    _watch = LibraryWatchCoordinator(
      store: localStore,
      refresh: refreshLocal,
      onChanged: _diagnosticsChanged,
    );
    metadata.addListener(_metadataChanged);
    _project(const {});
  }
  final CoreBridge core;
  final LocalLibraryStore localStore;
  final String libraryItemsPath;
  final LibraryMetadataService metadata;
  final ContentPolicyController contentPolicy;
  final void Function(LibraryChange)? onChanged;
  final LocalTasteProfile taste;
  final CoreFavorites _coreFavorites;
  final CoreHiddenAssets _coreHidden;
  late final LibraryCatalog _catalog;
  late final LibraryCoreSync _coreSync;
  late final LibraryFeedCoordinator _feed;
  late final LibraryWatchCoordinator _watch;
  final Set<String> _favorites;
  final Set<String> _banned = {};
  final (int, int) Function()? _primaryDisplaySize;
  final bool Function()? _isBootstrapping;
  bool get bootstrapping => _isBootstrapping?.call() ?? false;
  void notifyBootstrapChanged() => _emit(const {});
  final Map<String, int> _favoriteVersions = {};
  final Set<Future<bool>> _favoriteWrites = {};
  final _tracker = LibraryMasonryTracker();
  final _slices = LibraryDockSlices();
  final Map<LibraryView, LibraryQuery> _queries = {
    for (final view in LibraryView.values) view: const LibraryQuery(),
  };
  List<WallpaperSource> _sources;
  LibraryView _activeView = LibraryView.home;
  String? _selectedId, _error;
  final Map<String, String> _capabilityErrors = {};
  bool _accepting = true, _disposed = false, _projecting = false, _busy = false;
  bool _importing = false;
  int _reconciledPolicyGeneration = -1, _scrollRequestVersion = 0;
  AutomationController? _automation;
  WallpaperAsset? Function()? _currentDesktopAsset;

  void attachCurrentDesktop(WallpaperAsset? Function() resolver) {
    _currentDesktopAsset = resolver;
    syncAmbient();
  }

  void syncAmbient() {
    if (!_disposed)
      _slices.update(_view, activeDesktop: _currentDesktopAsset?.call());
  }

  /// The dock projects the same automatic wallpaper owner as its workspace.
  /// Browsing never owns a timer, application queue, or second enabled state.
  void attachAutomation(AutomationController automation) {
    if (_automation != null) throw StateError('Automation already attached');
    _automation = automation;
    automation.addListener(_automaticWallpaperChanged);
    _automaticWallpaperChanged();
  }

  void _automaticWallpaperChanged() => _emit(const {});
  Future<void> _tail = Future.value();
  Future<void>? _initializing;
  LocalLibraryScanReport? _scanReport;
  LocalLibraryImportReport? _importReport;
  late LibraryViewState _view;
  LibraryViewState get view => _view;
  LibraryCatalogSnapshot get catalog => _catalog.snapshot;
  List<WallpaperAsset> get assets => catalog.assets;
  List<WallpaperSource> get sourceChoices => List.unmodifiable(_sourceChoices);
  Map<String, String> get identityMigration =>
      localStore is LocalLibraryIdentityMigration
      ? Map.unmodifiable(
          (localStore as LocalLibraryIdentityMigration).migratedAssetIds,
        )
      : const {};
  bool get coreFavoritesReady => _coreFavorites.ready;
  LibrarySavedState get savedState => LibrarySavedState(
    favoriteIds: Set.unmodifiable(_favorites),
    bannedIds: Set.unmodifiable(_banned),
    selectedAssetId: _selectedId,
    sourceFilters: _queries[LibraryView.home]!.sourceFilters,
    landscapeOnly: _queries[LibraryView.home]!.landscapeOnly,
    fitScreenResolution: _queries[LibraryView.home]!.fitScreenResolution,
    toneFilter: _queries[LibraryView.home]!.toneFilter,
  );
  WallpaperAsset? asset(String id) => catalog.byId[id];
  ValueListenable<int> get masonryListenable => _tracker.revision;
  ValueListenable<int> get scrollRequestListenable => _tracker.scrollRequest;
  ValueListenable<WallpaperAsset?> get selectedAssetListenable =>
      _slices.selectedAsset;
  ValueListenable<String?> get selectedIdListenable => _slices.selectedId;
  ValueListenable<bool> get selectedFavoriteListenable =>
      _slices.selectedFavorite;
  ValueListenable<PlaybackStripRecord> get playbackStripListenable =>
      _slices.playbackStrip;
  ValueListenable<DockGeometryRecord> get dockGeometryListenable =>
      _slices.dockGeometry;
  ValueListenable<AmbientBackdropRecord?> get ambientAssetListenable =>
      _slices.ambientAsset;
  ValueListenable<LibraryStatusRecord> get statusSummaryListenable =>
      _slices.statusSummary;
  ValueListenable<bool> get searchOpenListenable => _slices.searchOpen;
  void setSearchOpen(bool value) => _slices.searchOpen.value = value;
  double scrollOffsetFor(LibraryView view) => _tracker.scrollOffsetFor(view);
  ValueListenable<bool> selectionFor(String id) =>
      _tracker.selectionFor(id, _selectedId);
  Future<void> get pending async {
    await _tail;
    await Future.wait(_favoriteWrites.toList());
    await _coreFavorites.pending;
    await _coreHidden.pending;
    await _feed.pending;
    await taste.flush();
  }

  void attachSourceManager(SourceManager sources) => _feed.attach(sources);

  void _applySavedState(
    LibrarySavedState restored,
    Map<String, String> migrations,
  ) {
    _favorites
      ..clear()
      ..addAll(restored.favoriteIds.map((id) => migrations[id] ?? id));
    _banned
      ..clear()
      ..addAll(restored.bannedIds.map((id) => migrations[id] ?? id));
    _selectedId =
        migrations[restored.selectedAssetId] ?? restored.selectedAssetId;
    final query = _queries[LibraryView.home]!;
    _queries[LibraryView.home] = query.copyWith(
      sourceFilters: restored.sourceFilters == null
          ? null
          : Set.unmodifiable(restored.sourceFilters!),
      keepSourceFilters: false,
      landscapeOnly: restored.landscapeOnly,
      fitScreenResolution: restored.fitScreenResolution,
      toneFilter: restored.toneFilter,
    );
  }

  void restoreSavedState(LibrarySavedState restored) {
    final migrations = identityMigration;
    _applySavedState(restored, migrations);
    _project({
      LibraryChangeDomain.favorites,
      LibraryChangeDomain.selection,
    }, migrations: migrations);
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    if (!_accepting || _disposed)
      return Future.error(StateError('Library is suspended'));
    final task = _tail.then((_) async {
      _busy = true;
      _emit({LibraryChangeDomain.diagnostics});
      try {
        return await operation();
      } finally {
        _busy = false;
        _emit({LibraryChangeDomain.diagnostics});
      }
    });
    _tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  Future<void> initialize({
    LibrarySavedState restored = const LibrarySavedState(),
  }) => _initializing ??= _initialize(restored);

  Future<void> _initialize(LibrarySavedState restored) async {
    await _enqueue(() async {
      if (localStore case final LocalLibraryLayoutPreparation prep) {
        await prep.ensureReady();
      }
      if (localStore case final LocalLibraryCachedSnapshot cachedStore) {
        final cached = await cachedStore.readCachedSnapshot();
        if (cached.isNotEmpty) {
          _catalog.replaceLocal(cached);
          _applySavedState(restored, const {});
          _project({
            LibraryChangeDomain.catalog,
            LibraryChangeDomain.selection,
          });
        }
      }
      // Subscribe before the initial scan so the scan-to-watch handoff has no
      // gap and does not trigger a second full cold-start verification scan.
      if (!_disposed && _accepting) {
        _watch.start(reconcile: false);
      }
      await _readOptional('metadata', metadata.load);
      final local = await localStore.scan();
      _catalog.replaceLocal(local);
      _captureDiagnostics();
      final migrations = identityMigration;
      _applySavedState(restored, migrations);
      // Local originals are usable immediately; native metadata, indexing,
      // source hydration and policy ordering have independent failure domains.
      _project({LibraryChangeDomain.catalog, LibraryChangeDomain.selection});
      await _readAuxiliary(loadPolicy: true);
      _project({
        LibraryChangeDomain.catalog,
        LibraryChangeDomain.favorites,
        LibraryChangeDomain.selection,
      }, migrations: migrations);
    });
    if (!_disposed && _accepting) {
      await _feed.loadSavedPage();
      _watch.start(reconcile: false);
    }
  }

  /// Start discovery after application dependencies are ready. The feed owns
  /// its accepted task and maintenance drain; startup never waits for a source.
  void startBackgroundLoading() {
    if (!_accepting || _disposed) return;
    unawaited(_feed.startDiscovery().catchError(_failed));
    if (core.available) {
      unawaited(
        _coreSync
            .backfillThumbnails(isActive: () => _accepting && !_disposed)
            .then((updated) {
              if (updated > 0 && _accepting && !_disposed) {
                unawaited(refreshSources());
              }
            }),
      );
      unawaited(
        _coreSync
            .backfillPalettes(isActive: () => _accepting && !_disposed)
            .then((updated) {
              if (updated > 0 && _accepting && !_disposed) {
                unawaited(refreshSources());
              }
            }),
      );
    }
  }

  Future<void> _readOptional(
    String capability,
    Future<void> Function() read,
  ) async {
    try {
      await read();
      _capabilityErrors.remove(capability);
    } catch (error) {
      _capabilityErrors[capability] = '$capability: $error';
      _emit({LibraryChangeDomain.error});
    }
  }

  Future<void> _readAuxiliary({bool loadPolicy = false}) async {
    await _readOptional('index', _indexAndRestoreFavorites);
    await _readOptional('sources', _readSources);
    // Indexing can revive content whose edits were omitted while it was retired.
    // Hydrate after the fresh core records, before the final projection.
    await _readOptional('metadata', metadata.load);
    if (loadPolicy) await _readOptional('ordering', contentPolicy.load);
  }

  Future<void> _readSources() async {
    final known = localStore is LocalLibraryContentHashes
        ? (localStore as LocalLibraryContentHashes).scannedContentHashes.keys
              .toSet()
        : const <String>{};
    await _coreSync.readSources(knownExistingPaths: known);
    _capabilityErrors.remove('sources');
  }

  Future<void> _indexAndRestoreFavorites() async {
    final restored = await _coreSync.indexAndRestore(
      currentFavorites: _favorites,
      favoriteVersions: _favoriteVersions,
      currentBanned: _banned,
    );
    restored.favorites?.mergeInto(_favorites, _favoriteVersions);
    if (restored.hidden case final hidden?) {
      _banned
        ..clear()
        ..addAll(hidden);
    }
  }

  void _captureDiagnostics() {
    if (localStore case final LocalLibraryDiagnostics diagnostics) {
      _scanReport = diagnostics.lastScanReport;
      _importReport = diagnostics.lastImportReport;
    }
  }

  Future<void> refreshLocal() async {
    try {
      await _enqueue(() async {
        _catalog.replaceLocal(await localStore.scan());
        _captureDiagnostics();
        await _readAuxiliary();
        _error = null;
        _project({
          LibraryChangeDomain.catalog,
          LibraryChangeDomain.persistence,
        });
      });
    } catch (error) {
      _failed(error);
    }
  }

  Future<LocalLibraryImportReport?> importFiles(Iterable<String> paths) async {
    try {
      return await _enqueue(() async {
        _importing = true;
        _emit({LibraryChangeDomain.diagnostics});
        try {
          _importReport = null;
          _catalog.replaceLocal(await localStore.importFiles(List.of(paths)));
          _captureDiagnostics();
          await _readAuxiliary();
          _error = null;
          _project({
            LibraryChangeDomain.catalog,
            LibraryChangeDomain.persistence,
          });
          return _importReport;
        } finally {
          _importing = false;
          _emit({LibraryChangeDomain.diagnostics});
        }
      });
    } catch (error) {
      _failed(error);
      return null;
    }
  }

  Future<void> refreshSources() async {
    // An already accepted source fetch may finish as suspension closes ingress.
    // Native writes are drained by its owner; resume rereads its final snapshot.
    if (!_accepting || _disposed) return;
    try {
      await _enqueue(() async {
        await _readSources();
        _error = null;
        _project({LibraryChangeDomain.catalog});
      });
      if (_accepting && !_disposed && _activeView == LibraryView.home) {
        await _feed.revealStreamedBatch();
      }
    } catch (error) {
      _failed(error);
    }
  }

  void setSourceCatalog(
    Iterable<WallpaperSource> sources, {
    Iterable<WallpaperSource>? knownSources,
  }) {
    _sources = List.of(sources);
    // Availability affects discovery, not the identity of already saved work.
    // Keep labels for disabled providers without adding unused filter entries.
    _catalog.setSourceLabels(knownSources ?? _sources);
    _project({LibraryChangeDomain.catalog});
  }

  void setView(LibraryView value) {
    if (_activeView == value || _disposed) return;
    _activeView = value;
    _clearHiddenSelection();
    _emit({LibraryChangeDomain.selection});
  }

  void setQuery(LibraryQuery query, {LibraryView? view}) {
    if (_disposed) return;
    final target = view ?? _activeView;
    final previous = _queries[target]!;
    final next = query.copyWith(
      sourceFilters: query.sourceFilters == null
          ? null
          : Set.unmodifiable(query.sourceFilters!),
      keepSourceFilters: false,
    );
    _queries[target] = next;
    if (target == LibraryView.home) {
      final sourcesChanged = !setEquals(
        previous.sourceFilters,
        next.sourceFilters,
      );
      // Aesthetic filter toggles (landscape / resolution / tone) filter
      // in-place without wiping already-displayed matching wallpapers to a
      // blank screen; immediately top up from local cache in the background
      // without waiting on any slow network download.
      _reconcileHomeFeed(reset: sourcesChanged);
      unawaited(_feed.ensureBufferedPage().catchError(_failed));
    }
    _clearHiddenSelection();
    _emit({LibraryChangeDomain.selection, LibraryChangeDomain.persistence});
  }

  void rerankFeed() {
    if (_disposed) return;
    _reconcileHomeFeed(reset: true);
    unawaited(_feed.ensureBufferedPage().catchError(_failed));
    _emit({LibraryChangeDomain.catalog});
  }

  /// Permanently hides a wallpaper from the gallery and Rust automation pool
  /// until explicitly restored from the filter menu.
  void banAsset(String id) {
    if (_disposed || !_banned.add(id)) return;
    if (catalog.byId[id] case final hidden?) taste.recordHide(hidden);
    final clearSelection = _selectedId == id;
    if (clearSelection) _selectedId = null;
    _reconcileHomeFeed(reset: false);
    if (core.available && isCoreAssetId(id)) {
      unawaited(_coreHidden.set(id, true).catchError((Object _) {}));
    }
    _emit({
      LibraryChangeDomain.catalog,
      LibraryChangeDomain.persistence,
      if (clearSelection) LibraryChangeDomain.selection,
    });
  }

  void unbanAsset(String id) {
    if (_disposed || !_banned.remove(id)) return;
    if (catalog.byId[id] case final restored?) taste.revertHide(restored);
    _reconcileHomeFeed(reset: false);
    if (core.available && isCoreAssetId(id)) {
      unawaited(_coreHidden.set(id, false).catchError((Object _) {}));
    }
    _emit({LibraryChangeDomain.catalog, LibraryChangeDomain.persistence});
  }

  void clearBanned() {
    if (_disposed || _banned.isEmpty) return;
    _banned.clear();
    _reconcileHomeFeed(reset: true);
    if (core.available) {
      unawaited(_coreHidden.clear().catchError((Object _) {}));
    }
    _emit({LibraryChangeDomain.catalog, LibraryChangeDomain.persistence});
  }

  (int, int) get _displayBounds => _primaryDisplaySize?.call() ?? (0, 0);

  void _reconcileHomeFeed({bool reset = false}) {
    final (minW, minH) = _displayBounds;
    _projecting = true;
    _feed.reconcile(
      catalog.assets,
      _queries[LibraryView.home]!,
      _sourceChoices,
      reset: reset,
      bannedIds: _banned,
      minDisplayWidth: minW,
      minDisplayHeight: minH,
    );
    _projecting = false;
  }

  void setScrollOffset(double value, {LibraryView? view}) {
    if (!value.isFinite || value < 0 || _disposed) return;
    final target = view ?? _activeView;
    _tracker.recordScrollOffset(target, value);
    final current = _queries[target]!;
    if (current.scrollOffset == value) return;
    _queries[target] = current.withScroll(value);
    _view = _view.withQueries(_queries);
  }

  void select(String? id, {bool reveal = false}) {
    if (_disposed || id != null && !catalog.byId.containsKey(id)) return;
    if (id == _selectedId && !reveal) return;
    _selectedId = id;
    if (reveal && id != null) {
      _scrollRequestVersion++;
      _tracker.bumpScrollRequest(_scrollRequestVersion);
    }
    _emit({LibraryChangeDomain.selection, LibraryChangeDomain.persistence});
  }

  void toggleSelection(String id) => select(_selectedId == id ? null : id);

  void locateSelected() {
    if (_disposed || _selectedId == null) return;
    select(_selectedId, reveal: true);
  }

  /// Steps sequentially through the currently visible gallery order.
  WallpaperAsset? stepSelection(int delta) {
    if (_disposed) return null;
    final list = _visible;
    if (list.isEmpty) return null;
    final current = _selectedId == null
        ? -1
        : list.indexWhere((a) => a.id == _selectedId);
    final nextIndex = current < 0
        ? (delta >= 0 ? 0 : list.length - 1)
        : (current + delta) % list.length;
    final next = list[nextIndex];
    select(next.id, reveal: true);
    if (_activeView == LibraryView.home && nextIndex >= list.length - 6) {
      unawaited(ensureMore(nearEnd: true));
    }
    return next;
  }

  Future<bool> setPlaying(bool value) async {
    if (!_accepting || _disposed) return false;
    try {
      return await _automation?.setEnabled(value, startImmediately: true) ??
          false;
    } catch (error) {
      _failed(error);
      return false;
    }
  }

  Future<bool> toggleFavorite(String id) =>
      setFavorite(id, !_favorites.contains(id));

  Future<bool> applyRemoteFavorite(
    String id,
    bool value, {
    String? contentHash,
  }) async {
    var targetId = id;
    if (!catalog.byId.containsKey(targetId) &&
        contentHash != null &&
        contentHash.isNotEmpty) {
      final matched = catalog.assets
          .where((asset) => asset.contentHash == contentHash)
          .firstOrNull;
      if (matched != null) {
        targetId = matched.id;
      }
    }
    return setFavorite(targetId, value);
  }

  Future<void> applyRemoteHidden(
    String id,
    bool hidden, {
    String? contentHash,
  }) async {
    if (_disposed) return;
    var targetId = id;
    if (!catalog.byId.containsKey(targetId) &&
        contentHash != null &&
        contentHash.isNotEmpty) {
      final matched = catalog.assets
          .where((asset) => asset.contentHash == contentHash)
          .firstOrNull;
      if (matched != null) {
        targetId = matched.id;
      }
    }
    final changed = hidden ? _banned.add(targetId) : _banned.remove(targetId);
    if (!changed) return;
    final clearSelection = hidden && _selectedId == targetId;
    if (clearSelection) _selectedId = null;
    _reconcileHomeFeed(reset: false);
    if (core.available && isCoreAssetId(targetId)) {
      await _coreHidden.set(targetId, hidden).catchError((Object _) {});
    }
    _emit({
      LibraryChangeDomain.catalog,
      LibraryChangeDomain.persistence,
      if (clearSelection) LibraryChangeDomain.selection,
    });
  }

  Future<bool> setFavorite(String id, bool value) {
    if (!_accepting || _disposed) return Future.value(false);
    final before = _favorites.contains(id);
    final version = (_favoriteVersions[id] ?? 0) + 1;
    _favoriteVersions[id] = version;
    _setFavorite(id, value);
    final task = () async {
      try {
        if (core.available && isCoreAssetId(id))
          await _coreFavorites.set(id, value);
        final asset = catalog.byId[id];
        if (before != value && asset != null)
          taste.recordFavorite(asset, value);
        return true;
      } catch (error) {
        if (!_disposed && _favoriteVersions[id] == version)
          _setFavorite(id, before);
        _failed(error);
        return false;
      }
    }();
    _favoriteWrites.add(task);
    unawaited(task.then((_) => _favoriteWrites.remove(task)));
    return task;
  }

  void _setFavorite(String id, bool value) {
    if (value) {
      _favorites.add(id);
    } else {
      _favorites.remove(id);
    }
    final clearSelection =
        _activeView == LibraryView.favorites && _selectedId == id && !value;
    if (clearSelection) _selectedId = null;
    _project({
      LibraryChangeDomain.favorites,
      LibraryChangeDomain.persistence,
      if (clearSelection) LibraryChangeDomain.selection,
    });
  }

  Future<void> ensureMore({bool nearEnd = false}) => _loadFeed(() async {
    if (_activeView != LibraryView.home) return;
    if (_reconciledPolicyGeneration != contentPolicy.generation) {
      _reconciledPolicyGeneration = contentPolicy.generation;
      _reconcileHomeFeed();
    }
    await _feed.ensureMore(nearEnd: nearEnd);
  });

  Future<void> updateSources() => _loadFeed(_feed.updateSources);
  Future<void> retrySources() =>
      _loadFeed(() => _feed.updateSources(retry: true));

  Future<void> _loadFeed(Future<void> Function() operation) async {
    if (!_accepting || _disposed) return;
    try {
      await operation();
    } catch (error) {
      _failed(error);
    }
  }

  void invalidateThumbnails(Set<String> removedPaths) {
    _catalog.invalidateThumbnails(removedPaths);
    _project({LibraryChangeDomain.catalog});
  }

  Future<void> suspend() async {
    _accepting = false;
    await taste.suspend();
    await _watch.suspend();
    await pending;
    await _feed.suspend();
    await metadata.suspend();
    await contentPolicy.suspend();
  }

  Future<void> resume() async {
    if (_disposed) return;
    // Internal recovery deliberately bypasses public ingress. Fresh data must
    // be visible before UI/imports/watchers can accept another operation.
    if (localStore case final LocalLibraryLayoutPreparation prep) {
      await prep.ensureReady();
    }
    _watch.start(reconcile: false, deferEvents: true);
    await _readOptional('metadata', metadata.resume);
    contentPolicy.resume();
    _catalog.replaceLocal(await localStore.scan());
    _captureDiagnostics();
    await _readAuxiliary(loadPolicy: true);
    _error = null;
    _project({LibraryChangeDomain.catalog, LibraryChangeDomain.favorites});
    _feed.resume();
    taste.resume();
    _accepting = true;
    _watch.flushDeferredEvents();
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    _automation?.removeListener(_automaticWallpaperChanged);
    _watch.dispose();
    _feed.dispose();
    metadata.removeListener(_metadataChanged);
    metadata.dispose();
    contentPolicy.dispose();
    _tracker.dispose();
    _slices.dispose();
    taste.dispose();
    super.dispose();
  }
}
