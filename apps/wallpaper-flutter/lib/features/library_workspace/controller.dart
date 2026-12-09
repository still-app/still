import 'dart:async';
import 'dart:convert';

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
import '../../services/wallpaper_history_projection.dart';
import '../settings_workspace/preferences.dart';
import 'catalog.dart';
import 'core_sync.dart';
import 'dock_slices.dart';
import 'feed_coordinator.dart';
import 'masonry_tracker.dart';
import 'view_state.dart';
import 'watch_coordinator.dart';

export 'catalog.dart' show LibraryCatalogSnapshot;
export 'core_sync.dart' show CoreHistoryEvent;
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
    ValueListenable<SettingsPreferences>? preferencesListenable,
    String Function()? tileSize,
    void Function(String)? onTileSizeChanged,
    VoidCallback? onLocalPersistenceChanged,
  }) : _favorites = {
         for (final asset in initialAssets)
           if (asset.favorite) asset.id,
       },
       _sources = sourceCatalog.toList(),
       _coreFavorites = CoreFavorites(core),
       _coreHidden = CoreHiddenAssets(core),
       _primaryDisplaySize = primaryDisplaySize,
       _isBootstrapping = isBootstrapping,
       _preferencesListenable = preferencesListenable,
       _tileSize = tileSize,
       _lastObservedTileSize = preferencesListenable?.value.galleryTileSize,
       _onTileSizeChanged = onTileSizeChanged,
       _onLocalPersistenceChanged = onLocalPersistenceChanged,
       taste = tasteProfile ?? LocalTasteProfile(storagePath: '') {
    _preferencesListenable?.addListener(_preferencesChanged);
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
  final ValueListenable<SettingsPreferences>? _preferencesListenable;
  final String Function()? _tileSize;
  String? _lastObservedTileSize;
  final void Function(String)? _onTileSizeChanged;
  final VoidCallback? _onLocalPersistenceChanged;
  bool get bootstrapping => _isBootstrapping?.call() ?? false;
  String get tileSize =>
      _tileSize?.call() ??
      _preferencesListenable?.value.galleryTileSize ??
      'comfortable';

  void _preferencesChanged() {
    if (_disposed) return;
    final next = _preferencesListenable?.value.galleryTileSize;
    if (next == null || next == _lastObservedTileSize) return;
    _lastObservedTileSize = next;
    _emit({LibraryChangeDomain.diagnostics});
  }

  void setTileSize(String value) {
    if (_disposed) return;
    _onTileSizeChanged?.call(value);
    if (_preferencesListenable == null) {
      _emit({LibraryChangeDomain.diagnostics});
    }
  }

  void notifyTileSizeChanged() {
    if (!_disposed) _emit({LibraryChangeDomain.diagnostics});
  }

  void notifyBootstrapChanged() => _emit(const {});
  final Map<String, int> _favoriteVersions = {};
  final Set<Future<bool>> _favoriteWrites = {};
  final Map<String, int> _hiddenVersions = {};
  int _clearBannedGeneration = 0;
  final Set<Future<void>> _hiddenWrites = {};
  final Set<Future<void>> _settingWrites = {};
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
  int _selectedSlotIndex = -1;
  bool _galleryOrderLoaded = false;
  bool _galleryCursorLoaded = false;
  bool _coreCatalogHydrated = false;
  String? _lastPersistedGalleryOrderSignature;
  String? _lastPersistedGalleryCursor;
  AutomationController? _automation;
  WallpaperAsset? Function()? _currentDesktopAsset;

  int get selectedSlotIndex => _selectedSlotIndex;

  static const galleryOrderSettingKey = 'automation.gallery_order';
  static const galleryCursorSettingKey = 'automation.gallery_cursor';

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
  List<WallpaperAsset> get allMatched =>
      _feed.allMatched.isNotEmpty ? _feed.allMatched : _visible;
  List<CoreHistoryEvent> get recentCoreHistory => _coreSync.recentCoreHistory;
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
    feedSeed: _feed.shuffleSeed,
    seenIds: contentPolicy.exportSeenHistory(),
    homeScrollOffset: _tracker.scrollOffsetFor(LibraryView.home),
  );
  WallpaperAsset? asset(String id) => catalog.byId[id];

  WallpaperAsset? resolveAsset({
    required String id,
    String? contentHash,
    String? sourceUri,
    String? title,
  }) => resolveHistoryAsset(
    assets: catalog.assets,
    byId: catalog.byId,
    id: id,
    contentHash: contentHash,
    sourceUri: sourceUri,
    title: title,
  );
  ValueListenable<int> get masonryListenable => _tracker.revision;
  ValueListenable<int> get scrollRequestListenable => _tracker.scrollRequest;
  ValueListenable<LibraryFeedState?> get feedStateListenable =>
      _tracker.feedState;
  ValueListenable<bool> get onlineSearchingListenable => _onlineSearching;
  ValueListenable<String?> get onlineSearchMessageListenable =>
      _onlineSearchMessage;
  bool get canSearchOnline => _feed.hasSearchableSources;
  final ValueNotifier<bool> _onlineSearching = ValueNotifier(false);
  final ValueNotifier<String?> _onlineSearchMessage = ValueNotifier(null);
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
    await Future.wait(_hiddenWrites.toList());
    await Future.wait(_settingWrites.toList());
    await _coreFavorites.pending;
    await _coreHidden.pending;
    await _feed.pending;
    await taste.flush();
  }

  void attachSourceManager(SourceManager sources) => _feed.attach(sources);

  void _applySavedState(
    LibrarySavedState restored,
    Map<String, String> migrations, {
    bool restoreSelection = true,
    bool restoreFavoritesAndBanned = true,
  }) {
    if (restoreFavoritesAndBanned && !_coreFavorites.ready) {
      _favorites
        ..clear()
        ..addAll(restored.favoriteIds.map((id) => migrations[id] ?? id));
    }
    if (restoreFavoritesAndBanned && !_coreHidden.ready) {
      _banned
        ..clear()
        ..addAll(restored.bannedIds.map((id) => migrations[id] ?? id));
    }
    if (restoreSelection) {
      _selectedId =
          migrations[restored.selectedAssetId] ?? restored.selectedAssetId;
    }
    final query = _queries[LibraryView.home]!;
    _queries[LibraryView.home] = query.copyWith(
      sourceFilters: restored.sourceFilters == null
          ? null
          : Set.unmodifiable(restored.sourceFilters!),
      keepSourceFilters: false,
      landscapeOnly: restored.landscapeOnly,
      fitScreenResolution: restored.fitScreenResolution,
      toneFilter: restored.toneFilter,
      scrollOffset: restored.homeScrollOffset,
    );
    if (restored.feedSeed case final seed?) {
      _feed.setShuffleSeed(seed);
    } else if (_feed.shuffleSeed == null && core is NativeCoreBridge) {
      _feed.setShuffleSeed(DateTime.now().microsecondsSinceEpoch);
    }
    if (restored.seenIds.isNotEmpty) {
      contentPolicy.restoreSeenHistory(restored.seenIds);
    }
    _tracker.restoreHomeScrollOffset(restored.homeScrollOffset);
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
          _applySavedState(restored, const {}, restoreSelection: false);
          _project({LibraryChangeDomain.catalog});
        }
      }
      // Subscribe before the initial scan so the scan-to-watch handoff has no
      // gap and does not trigger a second full cold-start verification scan.
      if (!_disposed && _accepting) {
        _watch.start(reconcile: false);
      }
      await _readOptional('metadata', metadata.load);
      await _loadPersistedGalleryOrder();
      final local = await localStore.scan();
      _catalog.replaceLocal(local);
      _captureDiagnostics();
      final migrations = identityMigration;
      _applySavedState(restored, migrations, restoreSelection: false);
      // Local originals are usable immediately; native metadata, indexing,
      // source hydration and policy ordering have independent failure domains.
      _project({LibraryChangeDomain.catalog});
      await _readAuxiliary(loadPolicy: true);
      _coreCatalogHydrated = true;
      _applySavedState(restored, migrations, restoreFavoritesAndBanned: false);
      _project({
        LibraryChangeDomain.catalog,
        LibraryChangeDomain.favorites,
        LibraryChangeDomain.selection,
      }, migrations: migrations);
    });
    if (!_disposed && _accepting) {
      await _feed.loadSavedPage();
      if (_activeView == LibraryView.home && _feed.allMatched.isNotEmpty) {
        final matched = _feed.allMatched;
        var expanded = false;
        if (_selectedSlotIndex >= 0 && _selectedSlotIndex < matched.length) {
          expanded = _feed.ensureAssetVisible(
            matched[_selectedSlotIndex].id,
            preferredSlot: _selectedSlotIndex,
          );
        } else if (restored.homeScrollOffset > 0) {
          final targetSlot = ((restored.homeScrollOffset / 120).ceil() + 24)
              .clamp(0, matched.length - 1);
          expanded = _feed.ensureAssetVisible(
            matched[targetSlot].id,
            preferredSlot: targetSlot,
          );
        }
        if (expanded) {
          _emit({LibraryChangeDomain.catalog});
        }
      }
      _watch.start(reconcile: false);
    }
  }

  Future<void> _loadPersistedGalleryOrder() async {
    _galleryOrderLoaded = true;
    _galleryCursorLoaded = true;
    if (!core.available) return;
    try {
      final raw = await core.request('get_setting', const {
        'key': galleryOrderSettingKey,
      });
      if (raw is String && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final ids = decoded.whereType<String>().toList(growable: false);
          if (ids.isNotEmpty) {
            _feed.setPersistedOrder(ids);
            _lastPersistedGalleryOrderSignature = ids.join('|');
          }
        }
      }
      final rawCursor = await core.request('get_setting', const {
        'key': galleryCursorSettingKey,
      });
      if (rawCursor is String && rawCursor.isNotEmpty) {
        final parsed = int.tryParse(rawCursor.trim());
        if (parsed != null && parsed >= 0) {
          _selectedSlotIndex = parsed;
          _lastPersistedGalleryCursor = '$parsed';
        }
      }
    } catch (_) {
      // Missing or unparseable order/cursor starts cleanly from slot 0.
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
            .then((updated) async {
              if (updated > 0 && _accepting && !_disposed) {
                await refreshSources();
              }
              if (_accepting && !_disposed) {
                final paletteUpdated = await _coreSync.backfillPalettes(
                  isActive: () => _accepting && !_disposed,
                );
                if (paletteUpdated > 0 && _accepting && !_disposed) {
                  await refreshSources();
                }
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
    _reconcileHomeFeed(reset: true, clearPersistedOrder: true);
    unawaited(_feed.ensureBufferedPage().catchError(_failed));
    _emit({LibraryChangeDomain.catalog});
  }

  Future<void> _writeHiddenAsset(
    String id,
    bool next,
    bool before,
    int version,
    int clearGen,
  ) {
    late final Future<void> task;
    task = _coreHidden
        .set(id, next)
        .catchError((Object error) {
          if (!_disposed &&
              _clearBannedGeneration == clearGen &&
              _hiddenVersions[id] == version) {
            final reverted = before ? _banned.add(id) : _banned.remove(id);
            if (reverted) {
              _reconcileHomeFeed(reset: false);
              _emit({
                LibraryChangeDomain.catalog,
                LibraryChangeDomain.persistence,
              });
            }
          }
          _failed(error);
        })
        .whenComplete(() => _hiddenWrites.remove(task));
    _hiddenWrites.add(task);
    return task;
  }

  /// Permanently hides a wallpaper from the gallery and Rust automation pool
  /// until explicitly restored from the filter menu.
  void banAsset(String id) {
    if (_disposed || !_banned.add(id)) return;
    final version = (_hiddenVersions[id] ?? 0) + 1;
    _hiddenVersions[id] = version;
    final clearGen = _clearBannedGeneration;
    if (catalog.byId[id] case final hidden?) taste.recordHide(hidden);
    final clearSelection = _selectedId == id;
    if (clearSelection) _selectedId = null;
    _reconcileHomeFeed(reset: false);
    if (core.available && isCoreAssetId(id)) {
      unawaited(_writeHiddenAsset(id, true, false, version, clearGen));
    }
    _emit({
      LibraryChangeDomain.catalog,
      LibraryChangeDomain.persistence,
      if (clearSelection) LibraryChangeDomain.selection,
    });
  }

  void unbanAsset(String id) {
    if (_disposed || !_banned.remove(id)) return;
    final version = (_hiddenVersions[id] ?? 0) + 1;
    _hiddenVersions[id] = version;
    final clearGen = _clearBannedGeneration;
    if (catalog.byId[id] case final restored?) taste.revertHide(restored);
    _reconcileHomeFeed(reset: false);
    if (core.available && isCoreAssetId(id)) {
      unawaited(_writeHiddenAsset(id, false, true, version, clearGen));
    }
    _emit({LibraryChangeDomain.catalog, LibraryChangeDomain.persistence});
  }

  void clearBanned() {
    if (_disposed || _banned.isEmpty) return;
    final previousBanned = Set<String>.of(_banned);
    final clearGen = ++_clearBannedGeneration;
    _banned.clear();
    _reconcileHomeFeed(reset: true);
    if (core.available) {
      late final Future<void> task;
      task = _coreHidden
          .clear()
          .catchError((Object error) {
            if (!_disposed && _clearBannedGeneration == clearGen) {
              var restored = false;
              for (final id in previousBanned) {
                if (_banned.add(id)) restored = true;
              }
              if (restored) {
                _reconcileHomeFeed(reset: true);
                _emit({
                  LibraryChangeDomain.catalog,
                  LibraryChangeDomain.persistence,
                });
              }
            }
            _failed(error);
          })
          .whenComplete(() => _hiddenWrites.remove(task));
      _hiddenWrites.add(task);
    }
    _emit({LibraryChangeDomain.catalog, LibraryChangeDomain.persistence});
  }

  (int, int) get _displayBounds => _primaryDisplaySize?.call() ?? (0, 0);

  void _reconcileHomeFeed({
    bool reset = false,
    bool clearPersistedOrder = false,
  }) {
    final (minW, minH) = _displayBounds;
    final homeQuery = _queries[LibraryView.home]!;
    if (clearPersistedOrder) {
      _lastPersistedGalleryOrderSignature = null;
    }
    _projecting = true;
    _feed.reconcile(
      catalog.assets,
      homeQuery,
      _sourceChoices,
      reset: reset,
      clearPersistedOrder: clearPersistedOrder,
      bannedIds: _banned,
      minDisplayWidth: minW,
      minDisplayHeight: minH,
    );
    final isUnfilteredHome =
        homeQuery.search.trim().isEmpty &&
        homeQuery.sourceFilters == null &&
        !homeQuery.hasAestheticFilters;
    if (_coreCatalogHydrated &&
        _galleryOrderLoaded &&
        !clearPersistedOrder &&
        isUnfilteredHome &&
        !_feed.hasPersistedOrder &&
        _feed.allMatched.isNotEmpty &&
        !_feed.shouldReinterleaveInitialFeed) {
      _feed.lockSequence();
    } else if (_coreCatalogHydrated &&
        _galleryOrderLoaded &&
        !clearPersistedOrder &&
        isUnfilteredHome &&
        _feed.hasPersistedOrder) {
      _feed.lockSequence(interleaveFavorites: false);
    }
    _projecting = false;
    _persistGalleryOrderIfNeeded(homeQuery);
  }

  void _persistGalleryOrderIfNeeded(LibraryQuery homeQuery) {
    if (!_coreCatalogHydrated ||
        !_galleryOrderLoaded ||
        !core.available ||
        !_accepting ||
        _disposed) {
      return;
    }
    if (homeQuery.search.trim().isNotEmpty ||
        homeQuery.sourceFilters != null ||
        homeQuery.hasAestheticFilters) {
      return;
    }
    final ordered = _feed.allMatched;
    if (ordered.isEmpty) return;
    final ids = [for (final asset in ordered) asset.id];
    final signature = ids.join('|');
    if (signature == _lastPersistedGalleryOrderSignature) return;
    _lastPersistedGalleryOrderSignature = signature;
    late final Future<void> write;
    write = core
        .request('set_setting', {
          'key': galleryOrderSettingKey,
          'value': jsonEncode(ids),
        })
        .then<void>(
          (_) {},
          onError: (Object error) {
            if (_lastPersistedGalleryOrderSignature == signature) {
              _lastPersistedGalleryOrderSignature = null;
            }
            _failed(error);
          },
        )
        .whenComplete(() => _settingWrites.remove(write));
    _settingWrites.add(write);
    unawaited(write);
  }

  void _persistGalleryCursorIfNeeded(int slot) {
    if (!_galleryCursorLoaded ||
        !core.available ||
        !_accepting ||
        _disposed ||
        slot < 0) {
      return;
    }
    final value = '$slot';
    if (value == _lastPersistedGalleryCursor) return;
    _lastPersistedGalleryCursor = value;
    late final Future<void> write;
    write = core
        .request('set_setting', {
          'key': galleryCursorSettingKey,
          'value': value,
        })
        .then<void>(
          (_) {},
          onError: (Object error) {
            if (_lastPersistedGalleryCursor == value) {
              _lastPersistedGalleryCursor = null;
            }
            _failed(error);
          },
        )
        .whenComplete(() => _settingWrites.remove(write));
    _settingWrites.add(write);
    unawaited(write);
  }

  void setScrollOffset(double value, {LibraryView? view}) {
    final target = view ?? _activeView;
    if (!value.isFinite ||
        (target != LibraryView.home && value < 0) ||
        _disposed) {
      return;
    }
    _tracker.recordScrollOffset(target, value);
    final current = _queries[target]!;
    if (current.scrollOffset == value) return;
    _queries[target] = current.withScroll(value);
    _view = _view.withQueries(_queries);
    if (target == LibraryView.home) {
      _onLocalPersistenceChanged?.call();
    }
  }

  void select(String? id, {bool reveal = false, int? slotIndex}) {
    if (_disposed || id != null && !catalog.byId.containsKey(id)) return;
    final list = _activeView == LibraryView.home ? _feed.allMatched : _visible;
    int nextSlot = -1;
    if (id != null) {
      if (slotIndex != null &&
          slotIndex >= 0 &&
          slotIndex < list.length &&
          list[slotIndex].id == id) {
        nextSlot = slotIndex;
      } else if (_selectedSlotIndex >= 0 &&
          _selectedSlotIndex < list.length &&
          list[_selectedSlotIndex].id == id) {
        nextSlot = _selectedSlotIndex;
      } else {
        nextSlot = list.indexWhere((asset) => asset.id == id);
      }
    }
    var expanded = false;
    if (reveal && id != null && _activeView == LibraryView.home) {
      expanded = _feed.ensureAssetVisible(
        id,
        preferredSlot: nextSlot >= 0 ? nextSlot : null,
      );
    }
    if (id == _selectedId &&
        nextSlot == _selectedSlotIndex &&
        !reveal &&
        !expanded) {
      return;
    }
    _selectedId = id;
    _selectedSlotIndex = nextSlot;
    if (nextSlot >= 0 && _activeView == LibraryView.home) {
      _persistGalleryCursorIfNeeded(nextSlot);
    }
    if (reveal && id != null) {
      _scrollRequestVersion++;
      _tracker.bumpScrollRequest(_scrollRequestVersion);
    }
    _emit({
      if (expanded) LibraryChangeDomain.catalog,
      LibraryChangeDomain.selection,
      LibraryChangeDomain.persistence,
    });
  }

  void toggleSelection(String id, {int? slotIndex}) => select(
    _selectedId == id ? null : id,
    slotIndex: _selectedId == id ? null : slotIndex,
  );

  void clearSelectionIfHidden() {
    if (_disposed || _selectedId == null) return;
    final before = _selectedId;
    _clearHiddenSelection();
    if (_selectedId != before) {
      _emit({LibraryChangeDomain.selection});
    }
  }

  void locateSelected() {
    if (_disposed || _selectedId == null) return;
    select(
      _selectedId,
      reveal: true,
      slotIndex: _selectedSlotIndex >= 0 ? _selectedSlotIndex : null,
    );
  }

  int? recordAppliedSlot(String id, {int? sequenceSlot}) {
    if (_disposed) return null;
    final list = _feed.allMatched;
    if (list.isEmpty) return null;
    int slot = -1;
    if (sequenceSlot != null &&
        sequenceSlot >= 0 &&
        sequenceSlot < list.length &&
        list[sequenceSlot].id == id) {
      slot = sequenceSlot;
    } else {
      final start = (_selectedSlotIndex + 1).clamp(0, list.length);
      for (var step = 0; step < list.length; step++) {
        final idx = (start + step) % list.length;
        if (list[idx].id == id) {
          slot = idx;
          break;
        }
      }
    }
    if (slot >= 0) {
      _selectedSlotIndex = slot;
      _persistGalleryCursorIfNeeded(slot);
      if (slot >= list.length - 12) {
        unawaited(ensureMore(nearEnd: true));
      }
      return slot;
    }
    return null;
  }

  /// Steps sequentially through the canonical gallery order (all matched items
  /// on Home, or the active Saved/Favorites slice).
  WallpaperAsset? stepSelection(int delta) {
    if (_disposed) return null;
    final useFullHomeOrder =
        _activeView == LibraryView.home &&
        _queries[LibraryView.home]!.search.trim().isEmpty;
    final list = useFullHomeOrder ? _feed.allMatched : _visible;
    if (list.isEmpty) return null;
    final current =
        (_selectedId != null &&
            _selectedSlotIndex >= 0 &&
            _selectedSlotIndex < list.length &&
            list[_selectedSlotIndex].id == _selectedId)
        ? _selectedSlotIndex
        : (_selectedId == null
              ? -1
              : list.indexWhere((a) => a.id == _selectedId));
    final nextIndex = current < 0
        ? (delta >= 0 ? 0 : list.length - 1)
        : (current + delta) % list.length;
    final next = list[nextIndex];
    select(next.id, reveal: true, slotIndex: nextIndex);
    if (_activeView == LibraryView.home && nextIndex >= list.length - 12) {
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
    final version = (_hiddenVersions[targetId] ?? 0) + 1;
    _hiddenVersions[targetId] = version;
    final clearGen = _clearBannedGeneration;
    final clearSelection = hidden && _selectedId == targetId;
    if (clearSelection) _selectedId = null;
    _reconcileHomeFeed(reset: false);
    _emit({
      LibraryChangeDomain.catalog,
      LibraryChangeDomain.persistence,
      if (clearSelection) LibraryChangeDomain.selection,
    });
    if (core.available && isCoreAssetId(targetId)) {
      await _writeHiddenAsset(targetId, hidden, !hidden, version, clearGen);
    }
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
    if (value && _galleryOrderLoaded) {
      _feed.promoteFavoriteInSequence(id, afterSlot: _selectedSlotIndex);
      _persistGalleryOrderIfNeeded(_queries[LibraryView.home]!);
      _emit(const {});
    }
  }

  Future<void> ensureMore({bool nearEnd = false}) => _loadFeed(() async {
    if (_activeView != LibraryView.home) return;
    if (_reconciledPolicyGeneration != contentPolicy.generation) {
      _reconciledPolicyGeneration = contentPolicy.generation;
      _reconcileHomeFeed();
    }
    await _feed.ensureMore(nearEnd: nearEnd);
    _onLocalPersistenceChanged?.call();
  });

  Future<bool> loadEarlier() async {
    if (_activeView != LibraryView.home || !_accepting || _disposed) {
      return false;
    }
    try {
      if (_reconciledPolicyGeneration != contentPolicy.generation) {
        _reconciledPolicyGeneration = contentPolicy.generation;
        _reconcileHomeFeed();
      }
      final loaded = await _feed.loadEarlier();
      if (loaded) _onLocalPersistenceChanged?.call();
      return loaded;
    } catch (error) {
      _failed(error);
      return false;
    }
  }

  List<String> get popularTags {
    final counts = <String, int>{};
    for (final asset in catalog.assets) {
      if (_banned.contains(asset.id)) continue;
      for (final tag in asset.tags) {
        final trimmed = tag.trim();
        if (trimmed.length < 2 || trimmed.length > 28) continue;
        counts[trimmed] = (counts[trimmed] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) return const [];
    final sorted = counts.entries.toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
    return sorted.take(10).map((entry) => entry.key).toList(growable: false);
  }

  Future<OnlineSearchResult> searchOnline(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || !_accepting || _disposed || _onlineSearching.value) {
      return const OnlineSearchResult();
    }
    _onlineSearching.value = true;
    _onlineSearchMessage.value = null;
    try {
      final result = await _feed.searchOnline(
        trimmed,
        sourceFilters: _queries[LibraryView.home]?.sourceFilters,
      );
      if (!_disposed && result.failures.isNotEmpty && result.totalFound == 0) {
        _onlineSearchMessage.value = result.failures.first;
      }
      return result;
    } catch (error) {
      if (!_disposed) _onlineSearchMessage.value = error.toString();
      return const OnlineSearchResult();
    } finally {
      if (!_disposed) _onlineSearching.value = false;
    }
  }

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
    _preferencesListenable?.removeListener(_preferencesChanged);
    _automation?.removeListener(_automaticWallpaperChanged);
    _watch.dispose();
    _feed.dispose();
    metadata.removeListener(_metadataChanged);
    metadata.dispose();
    contentPolicy.dispose();
    _tracker.dispose();
    _slices.dispose();
    _onlineSearching.dispose();
    _onlineSearchMessage.dispose();
    taste.dispose();
    super.dispose();
  }
}
