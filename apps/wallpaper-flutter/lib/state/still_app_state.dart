import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../application/bootstrap.dart';
import '../application/default_sources_bootstrap.dart';
import '../application/diagnostics.dart';
import '../application/persistence.dart';
import '../application/state_snapshots.dart';
import '../application/tray_integration.dart';
import '../application/wallpaper_sync_auth.dart';
import '../capabilities/wallpaper_actions.dart'
    show UnresolvedWallpaperTransactions;
import '../features/account_workspace/controller.dart';
import '../features/account_workspace/sync_domains.dart';
import '../features/automation_workspace/controller.dart';
import '../features/library_workspace/controller.dart';
import '../features/plugins_workspace/controller.dart';
import '../features/settings_workspace/controller.dart';
import '../features/sources_workspace/controller.dart';
import '../features/wallpaper_session/controller.dart';
import '../features/wallpaper_session/displays.dart';
import '../features/wallpaper_sync/controller.dart';
import '../features/wallpaper_sync/peer_feed_hydrator.dart';
import '../features/widgets_workspace/controller.dart';
import '../l10n/l10n.dart';
import '../models/asset_identity.dart';
import '../models/persisted_app_data.dart';
import '../models/plugin_ui.dart';
import '../models/source_plugin.dart';
import '../models/wallpaper_asset.dart';
import '../models/wallpaper_story.dart';
import '../plugins/plugin_contributions.dart';
import '../services/app_navigation.dart';
import '../services/app_state_repository.dart';
import '../services/application_data_session.dart';
import '../services/automation_controller.dart';
import '../services/content_policy_controller.dart';
import '../services/core_bridge.dart';
import '../services/core_cache_service.dart';
import '../services/desktop_widget_surface.dart';
import '../services/download_policy.dart';
import '../services/image_processing_service.dart';
import '../services/library_metadata_service.dart';
import '../services/local_library_repository.dart';
import '../services/local_taste_profile.dart';
import '../services/plugin_ui_service.dart';
import '../services/plugin_updates.dart';
import '../services/portable_data_service.dart';
import '../services/portable_log_service.dart';
import '../services/source_manager.dart';
import '../services/startup_service.dart';
import '../services/story_translation_service.dart';
import '../services/sync_service.dart';
import '../services/wallpaper_application_service.dart';
import '../services/wallpaper_execution_queue.dart';
import '../services/window_control.dart';

export '../models/app_state_models.dart';

typedef LocalLibraryWatchHealth = LibraryWatchHealth;

class StillAppState extends ChangeNotifier {
  StillAppState({
    WallpaperApplicationService? wallpaperService,
    AppStateRepository? stateRepository,
    LocalLibraryStore? localLibraryRepository,
    CoreCacheStore? coreCacheStore,
    CoreBridge? coreBridge,
    PortableDataStore? portableDataStore,
    StillLogSink? logSink,
    StartupService? startupService,
    SyncService? syncService,
    DesktopWidgetSurface? desktopWidgetSurface,
    List<WallpaperAsset> initialWallpapers = const [],
  }) : _wallpaperService = wallpaperService ?? WallpaperApplicationService() {
    _stateRepository =
        stateRepository ??
        PortableAppStateRepository(paths: _wallpaperService.paths);
    _coreBridge = coreBridge ?? discoverCoreBridge(_wallpaperService.paths);
    final localStore =
        localLibraryRepository ??
        LocalLibraryRepository(
          paths: _wallpaperService.paths,
          core: _coreBridge,
        );
    final cacheStore =
        coreCacheStore ??
        PortableCoreCacheStore(paths: _wallpaperService.paths);
    final tasteProfile = LocalTasteProfile(
      storagePath: '${_wallpaperService.paths.root}/taste_profile.json',
    );
    _wallpaperService.ensureOriginal = (assetId) async {
      if (!_coreBridge.available || !isCoreAssetId(assetId)) return null;
      final result = await _coreBridge.ensureOriginalAsset(assetId);
      if (result['upgraded'] == true && !_disposed) {
        unawaited(library.refreshSources());
      }
      final path = result['localPath'];
      return path is String && path.isNotEmpty ? path : null;
    };
    library = LibraryWorkspaceController(
      core: _coreBridge,
      localStore: localStore,
      libraryItemsPath: _wallpaperService.paths.libraryItems,
      metadata: LibraryMetadataService(_coreBridge),
      contentPolicy: ContentPolicyController(_coreBridge),
      initialAssets: initialWallpapers,
      onChanged: _libraryChanged,
      primaryDisplaySize: _primaryDisplaySize,
      tasteProfile: tasteProfile,
      isBootstrapping: () => bootstrapping,
      tileSize: () => _galleryTileSize,
      onTileSizeChanged: (value) {
        _galleryTileSize = value;
        settingsWorkspace.setGalleryTileSize(value);
      },
      onLocalPersistenceChanged: () => _persistence.scheduleLocalState(),
    );
    _logSink = logSink ?? PortableLogService(paths: _wallpaperService.paths);
    settingsWorkspace = SettingsWorkspaceController(
      paths: _wallpaperService.paths,
      startup:
          startupService ??
          NativeStartupService(dataRoot: _wallpaperService.paths.root),
      cache: cacheStore,
      portableData:
          portableDataStore ??
          PortableDataService(
            paths: _wallpaperService.paths,
            coreBridge: _coreBridge,
          ),
      dataSession: () => _dataSession,
      persistPreferences: _scheduleSettingsPersist,
      downloadPreferencesChanged: () => sources.downloadPreferencesChanged(),
      invalidateThumbnails: library.invalidateThumbnails,
      diagnostics: () async => buildSettingsDiagnostics(
        core: _coreBridge,
        library: library,
        wallpaper: wallpaperSession,
        automation: automationWorkspace,
        account: accountWorkspace,
        persistenceError: _persistence.error,
      ),
      logs: _logSink,
      onError: (event, error) => _recordError('settings', event, error),
    )..addListener(_settingsChanged);
    pluginUi = PluginUiService(
      _coreBridge,
      onConfigurationCommitted: (id) async {
        if (pluginUi.entry(id)?.descriptor['content_policy'] != null) {
          await library.contentPolicy.load();
          await pluginUi.load();
        }
        if (pluginUi.entry(id)?.descriptor['text_processor'] != null) {
          await storyTranslation.load();
          await pluginUi.load();
        }
        await _wallpaperSyncBridge.applyCommittedPluginConfig(id);
      },
    )..addListener(_pluginUiChanged);
    storyTranslation = StoryTranslationService(_coreBridge)
      ..addListener(_storyTranslationChanged);
    final processing = ImageProcessingService(
      _coreBridge,
      _wallpaperService.paths,
    );
    _wallpaperService.imageProcessing = processing;
    final runtime = AutomationController(
      core: _coreBridge,
      configurationPath: _wallpaperService.paths.automationFile,
      displayIds: () =>
          (wallpaperSession.displays.view.capabilities?.perDisplay ?? false)
          ? [
              for (final display in wallpaperSession.displays.view.displays)
                display.id,
            ]
          : const [],
      applyAction: (action, lease) =>
          wallpaperSession.applyAutomatic(action, lease),
      galleryOrder: () => library.view.visible,
      currentAssetId: () =>
          resolveCurrentDesktopAsset(wallpaperSession, library)?.id ??
          library.view.selected?.id,
    );
    automationWorkspace = AutomationWorkspaceController(
      runtime: runtime,
      newId: newAppUuid,
      persistState: _scheduleStatePersist,
      persistSettings: _scheduleSettingsPersist,
      displayAliases: () => wallpaperSession.displays.data.aliases,
    )..addListener(_automationChanged);
    wallpaperSession = WallpaperSession(
      application: _wallpaperService,
      automation: automationWorkspace.runtime,
      suspendAutomation: automationWorkspace.suspend,
      resumeAutomation: automationWorkspace.resume,
      processing: processing,
      core: _coreBridge,
      locale: settingsWorkspace.locale,
      assets: () => library.assets,
      newId: newAppUuid,
      persistState: _scheduleStatePersist,
      persistSettings: _scheduleSettingsPersist,
      checkpointSettings: (data) => _stateRepository.saveSettings(
        _capturePersistedSettings(displayData: data),
      ),
      onManualPause: () {
        _lastManualDesktopApplyUtc = DateTime.now().toUtc();
        automationWorkspace.noteManualPause();
      },
      onAutomaticApplied: (id) {
        final asset = library.asset(id);
        if (asset != null) {
          library.select(id, reveal: true);
          triggerAutoWallpaperSync(
            pluginUi: pluginUi,
            wallpaperSync: wallpaperSync,
            asset: asset,
            fromAutomaticRotation: true,
            onError: _recordError,
          );
        }
      },
      onDesktopApplied: _handleLocalDesktopApplied,
      rotationInterval: () => automationWorkspace.view.interval,
    )..addListener(_wallpaperChanged);
    library.attachAutomation(runtime);
    library.attachCurrentDesktop(
      () => resolveCurrentDesktopAsset(wallpaperSession, library),
    );
    _sessionReady = true;
    _downloadPolicy = DownloadPolicy(
      wifiOnly: () => settingsWorkspace.wifiOnly,
      quality: () => settingsWorkspace.downloadQuality,
    );
    sources = SourceManager(
      _coreBridge,
      onLibraryChanged: library.refreshSources,
      onPeerHydrate: (instances) {
        if (!wallpaperSync.pluginEnabled ||
            !wallpaperSync.lanEnabled ||
            !wallpaperSync.lanServerRunning) {
          return Future.value((imported: 0, reused: 0));
        }
        return PeerFeedHydrator(
          paths: _wallpaperService.paths,
          bridge: _coreBridge,
          listLocalAssets: () => library.assets,
          onlinePeers: () => wallpaperSync.onlinePairedLanPeers,
          requestFeedManifest: wallpaperSync.requestPeerFeedManifest,
          downloadPeerBlob: wallpaperSync.downloadPeerBlob,
        ).hydrateForInstances(instances);
      },
      downloadPolicy: _downloadPolicy,
      maxConcurrentSources: _coreBridge is NativeCoreBridge ? 3 : 1,
    );
    library.attachSourceManager(sources);
    widgetsWorkspace = WidgetsWorkspaceController(
      bridge: _coreBridge,
      surface: desktopWidgetSurface ?? MethodChannelDesktopWidgetSurface(),
      locale: settingsWorkspace.locale,
      selectedAsset: () => library.view.selected,
      currentDesktopAsset: () =>
          resolveCurrentDesktopAsset(wallpaperSession, library),
      translation: storyTranslation,
      newId: newAppUuid,
      onError: (code, error) => _recordError('widgets', code, error),
      onConfigurationChanged: () {
        if (_initializationComplete) accountWorkspace.notifyLocalChange();
      },
    )..addListener(_notifyIfActive);
    pluginsWorkspace = PluginsWorkspaceController(
      bridge: _coreBridge,
      paths: _wallpaperService.paths,
      sources: sources,
      processing: processing,
      policy: library.contentPolicy,
      translation: storyTranslation,
      ui: pluginUi,
      widgets: widgetsWorkspace,
      download: (url, maxBytes) async {
        await _downloadPolicy.check();
        return downloadChannelFile(url, maxBytes);
      },
      onCatalogChanged: () {
        wallpaperSession.preview.refresh();
        _refreshLibrarySourceCatalog();
        _clearSelectionIfHidden();
      },
      onError: (code, error) => _recordError('plugins', code, error),
    )..addListener(_notifyIfActive);
    sourcesWorkspace = SourcesWorkspaceController(
      manager: sources,
      catalogChanges: pluginsWorkspace,
      plugins: () => pluginsWorkspace.sourcePlugins,
      reloadCatalog: pluginsWorkspace.reloadAfterCommit,
      inventoryError: () => pluginsWorkspace.inventoryError,
      onConfigurationChanged: _sourceConfigurationChanged,
      isBootstrapping: () => bootstrapping,
    )..addListener(_notifyIfActive);
    _pluginsReady = true;
    final resolvedSyncService =
        syncService ?? PortableOidcSyncService(paths: _wallpaperService.paths);
    accountWorkspace = AccountWorkspaceController(
      paths: _wallpaperService.paths,
      service: resolvedSyncService,
      data: WorkspaceSyncData(
        widgets: widgetsWorkspace,
        plugins: pluginsWorkspace,
        storyTranslation: storyTranslation,
        library: library,
        wallpaper: wallpaperSession,
        automation: automationWorkspace,
        sources: sourcesWorkspace,
        settings: settingsWorkspace,
        persist: () => _persistence.flush(),
      ),
      onPreferencesChanged: (_) => _scheduleSettingsPersist(),
      onError: (event, error) => _recordError('sync', event, error),
      onNotice: (event, data) => unawaited(
        _logSink.write(
          level: StillLogLevel.info,
          component: 'sync',
          event: event,
          data: data,
        ),
      ),
    )..addListener(_accountWorkspaceChanged);
    library.metadata.addListener(_notifySyncIfInitialized);
    library.taste.addListener(_notifySyncIfInitialized);
    library.contentPolicy.addListener(_notifySyncIfInitialized);
    pluginsWorkspace.updates.addListener(_notifySyncIfInitialized);
    wallpaperSync = buildWallpaperSyncController(
      paths: _wallpaperService.paths,
      syncService: resolvedSyncService,
      account: accountWorkspace,
      library: library,
      wallpaperSession: wallpaperSession,
      lastManualApplyUtc: () => _lastManualDesktopApplyUtc,
      downloadPolicy: _downloadPolicy,
    )..addListener(_notifyIfActive);
    _wallpaperSyncBridge = WallpaperSyncStateBridge(
      account: accountWorkspace,
      pluginUi: pluginUi,
      wallpaperSync: wallpaperSync,
      syncService: resolvedSyncService,
    );
    _snapshots = ApplicationSnapshots(
      library: library,
      wallpaper: wallpaperSession,
      automation: automationWorkspace,
      settings: settingsWorkspace,
      account: accountWorkspace,
    );
    _persistence = ApplicationPersistence(
      repository: _stateRepository,
      snapshots: _snapshots,
      beforeFlush: () async => await library.pending,
      onLocalChange: accountWorkspace.notifyLocalChange,
      onError: (event, error) => _recordError('storage', event, error),
    )..addListener(_notifyIfActive);
    _dataSession = ApplicationDataSession(
      bridge: _coreBridge,
      handoff: (closed) async {
        if (closed) _cancelDeferredBackground();
        final bridge = _coreBridge;
        if (bridge is NativeCoreBridge && bridge.profileLeaseReady) {
          await WindowControl.setDataMaintenance(closed);
        }
      },
      onChanged: () {
        settingsWorkspace.sessionChanged();
        if (!_disposed) notifyListeners();
      },
      flush: () async {
        if (!_disposed) await _persistence.flush();
        if (_coreBridge.available) await _coreBridge.request('checkpoint');
      },
      participants: buildDataSessionParticipants(
        account: accountWorkspace,
        persistence: _persistence,
        settings: settingsWorkspace,
        wallpaper: wallpaperSession,
        plugins: pluginsWorkspace,
        sources: sourcesWorkspace,
        library: library,
        pluginUi: pluginUi,
        storyTranslation: storyTranslation,
        widgets: widgetsWorkspace,
        wallpaperSync: wallpaperSync,
        logSink: _logSink,
      ),
    );
  }

  bool _sessionReady = false;
  bool _pluginsReady = false;
  bool get bootstrapping =>
      (_coreBridge is NativeCoreBridge &&
          _initializationFuture != null &&
          !_initializationComplete) ||
      (_pluginsReady && pluginsWorkspace.bootstrapping);

  (int, int) _primaryDisplaySize() {
    if (!_sessionReady) return (0, 0);
    final displays = wallpaperSession.displays.view.displays;
    if (displays.isEmpty) return (0, 0);
    final p = displays.first;
    return (p.width ?? 0, p.height ?? 0);
  }

  void _refreshLibrarySourceCatalog() {
    sources.setSearchablePlugins([
      for (final plugin in _sourcePlugins)
        if (plugin.supportsSearch) plugin.id,
    ]);
    final knownSources = [
      for (final plugin in _sourcePlugins)
        WallpaperSource(plugin.id, plugin.name),
    ];
    library.setSourceCatalog(
      knownSources.where(
        (source) => sources.instances.any(
          (instance) =>
              instance.pluginId == source.name && instance.effectiveEnabled,
        ),
      ),
      knownSources: knownSources,
    );
  }

  void _libraryChanged(LibraryChange change) {
    if (_disposed) return;
    if (change.domains.contains(LibraryChangeDomain.selection))
      wallpaperSession.preview.resetChoice();
    if (change.domains.contains(LibraryChangeDomain.catalog)) {
      wallpaperSession.retainAssets(library.catalog.byId.keys.toSet());
      if (_initializationComplete &&
          (change.addedIds.isNotEmpty || change.removedIds.isNotEmpty)) {
        settingsWorkspace.scheduleCacheInspection();
      }
    }
    if (change.domains.contains(LibraryChangeDomain.persistence))
      _scheduleStatePersist();
    final galleryChanged = change.domains.any(
      (domain) =>
          domain != LibraryChangeDomain.selection &&
          domain != LibraryChangeDomain.persistence,
    );
    if (galleryChanged) _refreshGallery();
    _refreshDetail();
    if (change.domains.contains(LibraryChangeDomain.selection)) {
      widgetsWorkspace.notifyContextChanged(selectionChanged: true);
    }
    if (galleryChanged) notifyListeners();
  }

  void _notifyIfActive() {
    if (!_disposed) notifyListeners();
  }

  void _wallpaperChanged() {
    if (_disposed) return;
    library.syncAmbient();
    _refreshDetail();
    _tray?.syncTooltip();
    widgetsWorkspace.notifyContextChanged(wallpaperChanged: true);
    notifyListeners();
  }

  void initializePlatform() => unawaited(initialize());

  Future<void> initialize() {
    if (_initializationFuture case final pending?) return pending;
    final task = _initialize();
    _initializationFuture = task;
    if (_coreBridge is NativeCoreBridge) {
      library.notifyBootstrapChanged();
      sourcesWorkspace.notifyBootstrapChanged();
    }
    return task;
  }

  Future<void> prepareToQuit() async {
    _cancelDeferredBackground();
    await initialize();
    await _dataSession.shutdown();
  }

  late final LibraryWorkspaceController library;
  String _galleryTileSize = 'comfortable';
  final WallpaperApplicationService _wallpaperService;
  late final AppStateRepository _stateRepository;

  late final CoreBridge _coreBridge;

  late final SourceManager sources;
  late final PluginsWorkspaceController pluginsWorkspace;
  late final SourcesWorkspaceController sourcesWorkspace;
  late final PluginUiService pluginUi;
  final _navigation = AppNavigation();
  PluginUiRoute Function(LibraryView)? _libraryRoute;
  final Map<AppSection, PluginUiRoute> _domainRoutes = {};

  /// Transitional callers of the old section API resolve through the module's
  /// declared routes. New window navigation consumes contributions directly.
  void bindPluginContributions(
    PluginContributions contributions, {
    required PluginUiRoute Function(LibraryView) libraryRoute,
    Map<AppSection, PluginUiRoute> domainRoutes = const {},
  }) {
    _libraryRoute = libraryRoute;
    _domainRoutes
      ..clear()
      ..addAll(domainRoutes);
    _navigation.bind(contributions);
  }

  ValueListenable<PluginUiRoute?> get pluginPageListenable =>
      _navigation.pluginPage;
  PluginUiRoute? get activePluginPage => _navigation.pluginPage.value;
  List<PluginUiRoute> get pluginNavigationEntries =>
      _navigation.entries(pluginUi);
  void selectPluginPage(PluginUiRoute route) {
    _navigation.selectPlugin(pluginUi, route);
    notifyListeners();
  }

  void selectPluginPageForSetup(String pluginId, String pageId) {
    _navigation.configurePlugin(pluginUi, pluginId, pageId);
    notifyListeners();
  }

  void _pluginUiChanged() {
    if (_disposed) return;
    _navigation.reconcile(pluginUi);
    _reconcileWallpaperSyncPlugin();
    notifyListeners();
  }

  late final StillLogSink _logSink;
  late final SettingsWorkspaceController settingsWorkspace;
  late final AccountWorkspaceController accountWorkspace;
  late final ApplicationSnapshots _snapshots;
  late final ApplicationPersistence _persistence;
  Future<void>? _initializationFuture;
  Timer? _deferredBackgroundTimer;
  bool _initializationComplete = false;

  void _cancelDeferredBackground() {
    _deferredBackgroundTimer?.cancel();
    _deferredBackgroundTimer = null;
  }

  void _scheduleDeferredBackground() {
    _cancelDeferredBackground();
    _deferredBackgroundTimer = Timer(const Duration(milliseconds: 1500), () {
      _deferredBackgroundTimer = null;
      if (_disposed || _dataOperationsPaused) return;
      library.startBackgroundLoading();
      if (settingsWorkspace.autoCheckUpdates) {
        unawaited(settingsWorkspace.checkForUpdates(silent: true));
      }
      accountWorkspace.startBackground();
      if (accountWorkspace.syncEnabled) {
        unawaited(accountWorkspace.synchronizeNow());
      }
      pluginsWorkspace.startBackground();
    });
  }

  String? _commandError;
  final ValueNotifier<int> _galleryRevision = ValueNotifier(0);
  final ValueNotifier<int> _detailRevision = ValueNotifier(0);

  late final DownloadPolicy _downloadPolicy;
  final Set<String> _upgradingOriginalIds = {};
  final Set<String> _checkedOriginalIds = {};
  late final WallpaperSession wallpaperSession;

  late final AutomationWorkspaceController automationWorkspace;
  bool _disposed = false;

  late final ApplicationDataSession _dataSession;
  bool get _dataOperationsPaused => _dataSession.paused;

  List<SourcePlugin> get _sourcePlugins => pluginsWorkspace.sourcePlugins;

  AppSection get section => _navigation.section.value;
  ValueListenable<AppSection> get sectionListenable => _navigation.section;
  ValueListenable<int> get galleryListenable => _galleryRevision;
  ValueListenable<int> get detailListenable => _detailRevision;

  String? get persistenceError =>
      _commandError ?? _persistence.error ?? library.view.error;
  bool get initializationComplete => _initializationComplete;
  bool get coreBridgeAvailable => _coreBridge.available;
  bool get dataOperationsPaused => _dataOperationsPaused;

  late final StoryTranslationService storyTranslation;
  late final WidgetsWorkspaceController widgetsWorkspace;
  late final WallpaperSyncController wallpaperSync;
  late final WallpaperSyncStateBridge _wallpaperSyncBridge;
  StillTrayIntegration? _tray;
  DateTime? _lastManualDesktopApplyUtc;

  void _reconcileWallpaperSyncPlugin() =>
      _wallpaperSyncBridge.reconcilePluginEnabled();

  void _accountWorkspaceChanged() {
    if (_disposed) return;
    if (_initializationComplete) _wallpaperSyncBridge.reconcileAccount();
    notifyListeners();
  }

  void _handleLocalDesktopApplied(WallpaperAsset asset, {String? displayId}) {
    final nowUtc = DateTime.now().toUtc();
    _lastManualDesktopApplyUtc = nowUtc;
    unawaited(wallpaperSync.recordManualDesktopApply(nowUtc));
    library.taste.recordDesktopApply(asset);
    library.syncAmbient();
    _tray?.syncTooltip();
    triggerAutoWallpaperSync(
      pluginUi: pluginUi,
      wallpaperSync: wallpaperSync,
      asset: asset,
      onError: _recordError,
    );
  }

  void selectSection(AppSection value) {
    _navigation.selectSection(value);
    if (_domainRoutes[value] case final route?) {
      _navigation.open(route);
      _refreshDetail();
      notifyListeners();
      return;
    }
    switch (value) {
      case AppSection.library:
        library.setView(LibraryView.home);
        if (_libraryRoute case final route?)
          _navigation.open(route(LibraryView.home));
      case AppSection.localLibrary:
        library.setView(LibraryView.saved);
        if (_libraryRoute case final route?)
          _navigation.open(route(LibraryView.saved));
      case AppSection.favorites:
        library.setView(LibraryView.favorites);
        if (_libraryRoute case final route?)
          _navigation.open(route(LibraryView.favorites));
      default:
        break;
    }
    _refreshGallery();
    _refreshDetail();
    notifyListeners();
  }

  Future<int> _recoverWallpaperTransactions() => wallpaperSession.recover();

  void _clearSelectionIfHidden() => library.clearSelectionIfHidden();

  void _notifySyncIfInitialized() {
    if (!_disposed && _initializationComplete) {
      accountWorkspace.notifyLocalChange();
    }
  }

  void _automationChanged() {
    if (_disposed) return;
    _refreshDetail();
    _tray?.syncTooltip();
    _notifySyncIfInitialized();
    notifyListeners();
  }

  void _sourceConfigurationChanged() {
    if (_disposed) return;
    _refreshLibrarySourceCatalog();
    _refreshGallery();
    _notifySyncIfInitialized();
  }

  Future<void> _initialize() async {
    await _restorePortableData();
    if (_disposed) return;
    await pluginsWorkspace.initialize(
      installBundled: _coreBridge is NativeCoreBridge,
    );
    if (_disposed) return;
    var defaultSourcesBootstrapped = false;
    if (_coreBridge is NativeCoreBridge) {
      try {
        defaultSourcesBootstrapped = await bootstrapDefaultSources(
          bridge: _coreBridge,
          plugins: pluginsWorkspace,
          sources: sources,
          localeTag: settingsWorkspace.locale.value?.toLanguageTag(),
        );
        if (defaultSourcesBootstrapped && !_disposed) {
          _refreshLibrarySourceCatalog();
        }
      } catch (error) {
        _recordError('sources', 'default_bootstrap_failed', error);
      }
    }
    if (_disposed) return;
    if (defaultSourcesBootstrapped ||
        pluginsWorkspace.lastBootstrapUpdated ||
        library.assets.isEmpty ||
        _coreBridge is! NativeCoreBridge) {
      await library.refreshSources();
    }
    if (_disposed) return;
    final native = _coreBridge is NativeCoreBridge;
    if (!native) {
      library.startBackgroundLoading();
    }
    await Future.wait([_initializePlatform(), settingsWorkspace.initialize()]);
    if (_disposed) return;
    if (_coreBridge.available) await automationWorkspace.initialize();
    if (_disposed) return;
    await accountWorkspace.initialize();
    if (_disposed) return;
    await _wallpaperSyncBridge.initializeAndSyncAccount();
    if (_disposed) return;
    _initializationComplete = true;
    library.notifyBootstrapChanged();
    sourcesWorkspace.notifyBootstrapChanged();
    _persistence.initialized();
    _scheduleStatePersist();
    _scheduleSettingsPersist();
    if (!native) {
      accountWorkspace.startBackground();
      if (accountWorkspace.syncEnabled) await accountWorkspace.synchronizeNow();
    }
    if (_disposed) return;
    try {
      await automationWorkspace.runtime.manual(
        WallpaperExecutionKind.displayProbe,
        (lease) => _recoverWallpaperTransactions(),
        pauseAutomation: false,
      );
    } on UnresolvedWallpaperTransactions {
      // Surfaced via WallpaperSessionRecoveryPanel and window_actions.
    } catch (error) {
      wallpaperSession.history.recordError(error);
    }
    await automationWorkspace.runtime.start();
    if (_disposed) return;
    if (native) {
      if (!_dataOperationsPaused) _scheduleDeferredBackground();
    } else {
      pluginsWorkspace.startBackground();
    }
    _tray = StillTrayIntegration(
      library: library,
      wallpaperSession: wallpaperSession,
      automation: automationWorkspace,
    )..bind();
    notifyListeners();
  }

  Future<void> _restorePortableData() async {
    await library.taste.load();
    if (_disposed) return;
    try {
      final values = await Future.wait<Object>([
        _stateRepository.loadState(),
        _stateRepository.loadSettings(),
      ]);
      if (_disposed) return;
      final saved = values[0] as PersistedAppState;
      await library.initialize(
        restored: _snapshots.restoredLibraryState(saved),
      );
      if (_disposed) return;
      _applyPersistedState(_snapshots.migrateLocalIdentity(saved));
      _applyPersistedSettings(values[1] as PersistedAppSettings);
      _persistence.restoredSettings();
    } catch (error) {
      if (_disposed) return;
      _persistence.recordRestoreError(error);
    }
    _refreshGallery();
    _refreshDetail();
    notifyListeners();
  }

  Future<void> handleExternalCommand(List<String> arguments) async {
    if (_disposed || _dataOperationsPaused) {
      throw StateError('The data session is not accepting imports');
    }
    late final List<String> images;
    try {
      images = resolveExternalImportImages(arguments);
    } on FormatException catch (error) {
      _commandError = error.message;
      _recordError('application', 'invalid_launch_arguments', error);
      notifyListeners();
      return;
    }
    if (images.isEmpty) return;
    selectSection(AppSection.library);
    await library.importFiles(images);
  }

  void _applyPersistedState(PersistedAppState saved) {
    final availableIds = library.catalog.byId.keys.toSet();
    library.select(
      availableIds.contains(saved.selectedWallpaperId)
          ? saved.selectedWallpaperId
          : null,
    );
    wallpaperSession.restoreState(saved, availableIds);
    automationWorkspace.restoreLegacy(enabled: saved.rotationEnabled);
  }

  void _applyPersistedSettings(PersistedAppSettings saved) {
    wallpaperSession.restoreSettings(saved);
    settingsWorkspace.restorePreferences(saved);
    _galleryTileSize = settingsWorkspace.galleryTileSize;
    library.notifyTileSizeChanged();
    accountWorkspace.restorePreferences(
      AccountSyncPreferences.fromPersisted(
        enabled: saved.syncEnabled,
        categories: saved.syncCategories,
      ),
    );
    automationWorkspace.restoreLegacy(
      interval: Duration(seconds: saved.rotationIntervalSeconds),
      favoritesOnly: saved.rotationFavoritesOnly,
      shuffle: saved.rotationShuffle,
    );
  }

  PersistedAppSettings _capturePersistedSettings({
    WallpaperDisplayData? displayData,
  }) => _snapshots.captureSettings(displayData: displayData);
  void _scheduleStatePersist() => _persistence.scheduleState();
  void _scheduleSettingsPersist() => _persistence.scheduleSettings();

  void _settingsChanged() {
    if (!_disposed) {
      _galleryTileSize = settingsWorkspace.galleryTileSize;
      library.notifyTileSizeChanged();
      if (_initializationComplete) wallpaperSync.handleNetworkPolicyChanged();
      _refreshDetail();
      notifyListeners();
    }
  }

  Future<void> _initializePlatform() => wallpaperSession.initialize();

  Future<void> handleSystemResume() async {
    if (_initializationComplete) {
      await automationWorkspace.handleWake();
      unawaited(wallpaperSync.handleSystemResume());
      if (accountWorkspace.signedIn && accountWorkspace.syncEnabled) {
        unawaited(accountWorkspace.synchronizeNow());
      }
    }
  }

  void handleDisplayMetricsChanged() {
    if (_initializationComplete) wallpaperSession.displayMetricsChanged();
  }

  void _recordError(String component, String event, Object error) =>
      recordAppError(_logSink, component, event, error);

  void _refreshGallery() => _galleryRevision.value++;

  void _refreshDetail() {
    _updateStoryTranslation();
    _maybeUpgradeSelectedAsset(library.view.selected);
    _detailRevision.value++;
  }

  void _maybeUpgradeSelectedAsset(WallpaperAsset? asset) {
    if (!_initializationComplete || _disposed || !_coreBridge.available) return;
    if (asset == null || !isCoreAssetId(asset.id)) return;
    final needsUpgrade =
        asset.isPreview ||
        (asset.sourcePluginId == WallpaperSource.unsplash.name &&
            asset.width > 0 &&
            asset.width <= 1080 &&
            asset.height <= 1080);
    if (!needsUpgrade) return;
    if (_upgradingOriginalIds.contains(asset.id) ||
        _checkedOriginalIds.contains(asset.id)) {
      return;
    }
    _upgradingOriginalIds.add(asset.id);
    unawaited(() async {
      try {
        await _downloadPolicy.check();
        _checkedOriginalIds.add(asset.id);
        await _wallpaperService.ensureOriginal?.call(asset.id);
      } catch (_) {
        // Offline, Wi-Fi-only paused, or unavailable original retains preview.
      } finally {
        _upgradingOriginalIds.remove(asset.id);
      }
    }());
  }

  void _updateStoryTranslation() {
    final asset = library.view.selected;
    final language =
        settingsWorkspace.locale.value?.toLanguageTag() ??
        resolveAppLanguageTag(Platform.localeName);
    storyTranslation.setStory(
      text: asset == null ? '' : WallpaperStory.fromAsset(asset).body,
      targetLanguage: language,
    );
  }

  void _storyTranslationChanged() {
    if (_disposed) return;
    _detailRevision.value++;
    widgetsWorkspace.notifyContextChanged();
    _notifySyncIfInitialized();
    notifyListeners();
  }

  @override
  void dispose() {
    _cancelDeferredBackground();
    _tray?.dispose();
    library.metadata.removeListener(_notifySyncIfInitialized);
    library.taste.removeListener(_notifySyncIfInitialized);
    library.contentPolicy.removeListener(_notifySyncIfInitialized);
    pluginsWorkspace.updates.removeListener(_notifySyncIfInitialized);
    storyTranslation.removeListener(_storyTranslationChanged);
    widgetsWorkspace.removeListener(_notifyIfActive);
    widgetsWorkspace.dispose();
    wallpaperSync.removeListener(_notifyIfActive);
    wallpaperSync.dispose();
    pluginUi.removeListener(_pluginUiChanged);
    pluginUi.dispose();
    _navigation.dispose();
    storyTranslation.dispose();

    pluginsWorkspace.removeListener(_notifyIfActive);
    pluginsWorkspace.dispose();
    sourcesWorkspace.removeListener(_notifyIfActive);
    sourcesWorkspace.dispose();
    _disposed = true;
    wallpaperSession.removeListener(_wallpaperChanged);
    wallpaperSession.dispose();
    automationWorkspace.removeListener(_automationChanged);
    automationWorkspace.dispose();

    _galleryRevision.dispose();
    _detailRevision.dispose();
    library.dispose();
    accountWorkspace.removeListener(_accountWorkspaceChanged);
    accountWorkspace.dispose();
    settingsWorkspace.removeListener(_settingsChanged);
    settingsWorkspace.dispose();
    _persistence.removeListener(_notifyIfActive);
    _persistence.dispose();
    super.dispose();
  }
}
