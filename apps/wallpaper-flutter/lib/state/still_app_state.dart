import 'dart:async';

import 'package:flutter/foundation.dart';

import '../application/app_lifecycle_coordinator.dart';
import '../application/bootstrap.dart';
import '../application/cross_domain_wiring.dart';
import '../application/diagnostics.dart';
import '../application/persistence.dart';
import '../application/selection_effects_coordinator.dart';
import '../application/state_snapshots.dart';
import '../application/tray_integration.dart';
import '../application/wallpaper_sync_auth.dart';
import '../features/account_workspace/controller.dart';
import '../features/account_workspace/sync_domains.dart';
import '../features/automation_workspace/controller.dart';
import '../features/library_workspace/controller.dart';
import '../features/plugins_workspace/controller.dart';
import '../features/settings_workspace/controller.dart';
import '../features/sources_workspace/controller.dart';
import '../features/wallpaper_session/controller.dart';
import '../features/wallpaper_sync/controller.dart';
import '../features/wallpaper_sync/peer_feed_hydrator.dart';
import '../features/widgets_workspace/controller.dart';
import '../models/asset_identity.dart';
import '../models/plugin_ui.dart';
import '../models/wallpaper_asset.dart';
import '../platform/portable_paths.dart';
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
import '../services/portable_data_service.dart';
import '../services/portable_log_service.dart';
import '../services/source_manager.dart';
import '../services/startup_service.dart';
import '../services/story_translation_service.dart';
import '../services/sync_service.dart';
import '../services/wallpaper_application_service.dart';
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
  }) {
    final resolvedPaths = wallpaperService?.paths ?? PortablePaths.discover();
    _coreBridge = coreBridge ?? discoverCoreBridge(resolvedPaths);
    _wallpaperService =
        wallpaperService ??
        createDefaultWallpaperService(
          paths: resolvedPaths,
          coreBridge: _coreBridge,
        );
    _stateRepository =
        stateRepository ??
        PortableAppStateRepository(paths: _wallpaperService.paths);
    _logSink = logSink ?? PortableLogService(paths: _wallpaperService.paths);
    final cacheStore =
        coreCacheStore ??
        PortableCoreCacheStore(paths: _wallpaperService.paths);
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
      persistPreferences: () => _persistence.scheduleSettings(),
      downloadPreferencesChanged: () {
        sources.downloadPreferencesChanged();
        unawaited(_syncDesktopFilterToCore());
      },
      invalidateThumbnails: (ids) => library.invalidateThumbnails(ids),
      diagnostics: () async => buildSettingsDiagnostics(
        core: _coreBridge,
        library: library,
        wallpaper: wallpaperSession,
        automation: automationWorkspace,
        account: accountWorkspace,
        persistenceError: _persistence.error,
      ),
      logs: _logSink,
      coreBridge: _coreBridge,
      onError: (event, error) => _recordError('settings', event, error),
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
      localStore:
          localLibraryRepository ??
          LocalLibraryRepository(
            paths: _wallpaperService.paths,
            core: _coreBridge,
          ),
      libraryItemsPath: _wallpaperService.paths.libraryItems,
      metadata: LibraryMetadataService(_coreBridge),
      contentPolicy: ContentPolicyController(_coreBridge),
      initialAssets: initialWallpapers,
      onChanged: (change) => _selectionEffects.handleLibraryChanged(change),
      primaryDisplaySize: _primaryDisplaySize,
      tasteProfile: LocalTasteProfile(
        storagePath: '${_wallpaperService.paths.root}/taste_profile.json',
      ),
      isBootstrapping: () => bootstrapping,
      preferencesListenable: settingsWorkspace.preferencesListenable,
      onTileSizeChanged: settingsWorkspace.setGalleryTileSize,
      onLocalPersistenceChanged: () => _persistence.scheduleLocalState(),
    );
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
      },
    );
    storyTranslation = StoryTranslationService(_coreBridge);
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
    );
    automationWorkspace = AutomationWorkspaceController(
      runtime: runtime,
      newId: newAppUuid,
      persistState: () => _persistence.scheduleState(),
      persistSettings: () => _persistence.scheduleSettings(),
      displayAliases: () => wallpaperSession.displays.data.aliases,
    );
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
      persistState: () => _persistence.scheduleState(),
      persistRoutineState: () => _persistence.scheduleRoutineState(),
      persistSettings: () => _persistence.scheduleSettings(),
      checkpointSettings: (data) => _stateRepository.saveSettings(
        _snapshots.captureSettings(displayData: data),
      ),
      onManualPause: () {
        _lastManualDesktopApplyUtc = DateTime.now().toUtc();
        automationWorkspace.noteManualPause();
      },
      onAutomaticApplied: (id, {sequenceSlot}) {
        _selectionEffects.handleAutomaticApplied(
          id,
          sequenceSlot: sequenceSlot,
        );
      },
      onDesktopApplied: (asset, {displayId}) =>
          _wiring.handleLocalDesktopApplied(asset, displayId: displayId),
      onDesktopRestored: (asset, {displayId}) =>
          _wiring.handleLocalDesktopRestored(asset, displayId: displayId),
      rotationInterval: () => automationWorkspace.view.interval,
    );
    _sessionReady = true;
    _downloadPolicy = DownloadPolicy(
      wifiOnly: () => settingsWorkspace.wifiOnly,
      quality: () => settingsWorkspace.downloadQuality,
      landscapeOnly: () => settingsWorkspace.importLandscapeOnly,
      minResolution: () => settingsWorkspace.importMinResolution,
      primaryDisplaySize: _primaryDisplaySize,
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
        if (initializationComplete) accountWorkspace.notifyLocalChange();
      },
    );
    pluginsWorkspace = PluginsWorkspaceController(
      bridge: _coreBridge,
      paths: _wallpaperService.paths,
      sources: sources,
      processing: processing,
      policy: library.contentPolicy,
      translation: storyTranslation,
      ui: pluginUi,
      widgets: widgetsWorkspace,
      downloadPolicy: _downloadPolicy,
      onCatalogChanged: () {
        wallpaperSession.preview.refresh();
        _wiring.refreshLibrarySourceCatalog();
        library.clearSelectionIfHidden();
      },
      onError: (code, error) => _recordError('plugins', code, error),
    );
    sourcesWorkspace = SourcesWorkspaceController(
      manager: sources,
      catalogChanges: pluginsWorkspace,
      plugins: () => pluginsWorkspace.sourcePlugins,
      reloadCatalog: pluginsWorkspace.reloadAfterCommit,
      inventoryError: () => pluginsWorkspace.inventoryError,
      onConfigurationChanged: () {
        if (_disposed) return;
        _wiring.refreshLibrarySourceCatalog();
        _selectionEffects.refreshGallery();
        if (initializationComplete) accountWorkspace.notifyLocalChange();
      },
      isBootstrapping: () => bootstrapping,
    );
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
        localDeviceId: () => resolvedSyncService is SyncDataService
            ? resolvedSyncService.deviceId
            : null,
        persist: () => _persistence.flush(),
      ),
      onPreferencesChanged: (_) => _persistence.scheduleSettings(),
      onError: (event, error) => _recordError('sync', event, error),
      onNotice: (event, data) => unawaited(
        _logSink.write(
          level: StillLogLevel.info,
          component: 'sync',
          event: event,
          data: data,
        ),
      ),
    );
    wallpaperSession.processing.onPreferencesChanged = () {
      if (!_disposed && initializationComplete) {
        accountWorkspace.notifyLocalChange();
      }
    };
    wallpaperSync = buildWallpaperSyncController(
      paths: _wallpaperService.paths,
      syncService: resolvedSyncService,
      account: accountWorkspace,
      library: library,
      wallpaperSession: wallpaperSession,
      lastManualApplyUtc: () => _lastManualDesktopApplyUtc,
      isAutoRotationEnabled: () => automationWorkspace.view.enabled,
      onSyncedDesktopApplied: runtime.deferNextRotation,
      downloadPolicy: _downloadPolicy,
    );
    runtime.shouldRunAutomaticRotation = () => wallpaperSync.isRotationLeader;
    _wallpaperSyncBridge = WallpaperSyncStateBridge(
      account: accountWorkspace,
      pluginUi: pluginUi,
      wallpaperSync: wallpaperSync,
      syncService: resolvedSyncService,
    );
    wallpaperSync.onP2pMetadataChanged = () =>
        unawaited(_wallpaperSyncBridge.publishP2pPresenceIfNeeded());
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
      onRoutineLocalChange: accountWorkspace.notifyRoutineLocalChange,
      onError: (event, error) => _recordError('storage', event, error),
    );
    _dataSession = ApplicationDataSession(
      bridge: _coreBridge,
      handoff: (closed) async {
        if (closed) _lifecycle.cancelDeferredBackground();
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
      participants: _buildParticipants(),
    );
    _selectionEffects = SelectionEffectsCoordinator(
      library: library,
      wallpaperSession: wallpaperSession,
      settingsWorkspace: settingsWorkspace,
      storyTranslation: storyTranslation,
      widgetsWorkspace: widgetsWorkspace,
      wallpaperSync: wallpaperSync,
      coreBridge: _coreBridge,
      downloadPolicy: _downloadPolicy,
      wallpaperService: _wallpaperService,
      isInitializationComplete: () => initializationComplete,
      isDisposed: () => _disposed,
      isWindowVisible: () => _windowVisible,
      scheduleStatePersist: () => _persistence.scheduleState(),
      notifySyncIfInitialized: () {
        if (!_disposed && initializationComplete) {
          accountWorkspace.notifyLocalChange();
        }
      },
      notifyHost: _notifyIfActive,
      recordError: _recordError,
      pluginSupportsResolve: (pluginId) => pluginsWorkspace.sourcePlugins.any(
        (plugin) => plugin.id == pluginId && plugin.supportsResolve,
      ),
    )..bind();
    _wiring = CrossDomainWiring(
      library: library,
      settingsWorkspace: settingsWorkspace,
      pluginUi: pluginUi,
      automationWorkspace: automationWorkspace,
      wallpaperSession: wallpaperSession,
      sources: sources,
      widgetsWorkspace: widgetsWorkspace,
      pluginsWorkspace: pluginsWorkspace,
      sourcesWorkspace: sourcesWorkspace,
      accountWorkspace: accountWorkspace,
      wallpaperSync: wallpaperSync,
      wallpaperSyncBridge: _wallpaperSyncBridge,
      persistence: _persistence,
      navigation: _navigation,
      selectionEffects: _selectionEffects,
      isDisposed: () => _disposed,
      isInitializationComplete: () => initializationComplete,
      onManualDesktopApply: (utc) {
        _lastManualDesktopApplyUtc = utc;
        runtime.deferNextRotation();
      },
      recordError: _recordError,
      notifyHost: _notifyIfActive,
    )..bind();
    _wiring.onOpenSection = selectSection;
    _wiring.onOpenPluginPage = selectPluginPage;
    _wiring.pluginActionsProvider = () => pluginNavigationEntries
        .where(
          (route) =>
              route.placement == 'drawer' &&
              route.pluginId.startsWith('org.wallpaper.') &&
              !route.pluginId.startsWith('still.'),
        )
        .toList(growable: false);
    _lifecycle = AppLifecycleCoordinator(
      coreBridge: _coreBridge,
      stateRepository: _stateRepository,
      library: library,
      pluginsWorkspace: pluginsWorkspace,
      sourcesWorkspace: sourcesWorkspace,
      sources: sources,
      settingsWorkspace: settingsWorkspace,
      accountWorkspace: accountWorkspace,
      automationWorkspace: automationWorkspace,
      wallpaperSession: wallpaperSession,
      wallpaperSync: wallpaperSync,
      wallpaperSyncBridge: _wallpaperSyncBridge,
      snapshots: _snapshots,
      persistence: _persistence,
      dataSession: _dataSession,
      selectionEffects: _selectionEffects,
      isDisposed: () => _disposed,
      refreshLibrarySourceCatalog: _wiring.refreshLibrarySourceCatalog,
      onInitializedTrayBind: _wiring.bindTray,
      onDesktopFilterChanged: () => unawaited(_syncDesktopFilterToCore()),
      selectLibrarySection: () => selectSection(AppSection.library),
      recordError: _recordError,
      notifyHost: _notifyIfActive,
    );
    _lifecycleReady = true;
  }

  late final WallpaperApplicationService _wallpaperService;
  late final AppStateRepository _stateRepository;
  late final CoreBridge _coreBridge;
  late final StillLogSink _logSink;
  late final DownloadPolicy _downloadPolicy;
  late final ApplicationSnapshots _snapshots;
  late final ApplicationPersistence _persistence;
  late final ApplicationDataSession _dataSession;
  late final WallpaperSyncStateBridge _wallpaperSyncBridge;
  late final SelectionEffectsCoordinator _selectionEffects;
  late final CrossDomainWiring _wiring;
  late final AppLifecycleCoordinator _lifecycle;
  final _navigation = AppNavigation();
  PluginUiRoute Function(LibraryView)? _libraryRoute;
  final Map<AppSection, PluginUiRoute> _domainRoutes = {};
  DateTime? _lastManualDesktopApplyUtc;
  bool _sessionReady = false;
  bool _pluginsReady = false;
  bool _lifecycleReady = false;
  bool _disposed = false;
  bool _windowVisible = true;

  late final LibraryWorkspaceController library;
  late final SourceManager sources;
  late final PluginsWorkspaceController pluginsWorkspace;
  late final SourcesWorkspaceController sourcesWorkspace;
  late final PluginUiService pluginUi;
  late final SettingsWorkspaceController settingsWorkspace;
  late final AccountWorkspaceController accountWorkspace;
  late final WallpaperSession wallpaperSession;
  late final AutomationWorkspaceController automationWorkspace;
  late final StoryTranslationService storyTranslation;
  late final WidgetsWorkspaceController widgetsWorkspace;
  late final WallpaperSyncController wallpaperSync;

  bool get windowVisible => _windowVisible;
  bool get bootstrapping =>
      (_lifecycleReady && _lifecycle.isBootstrappingCore) ||
      (_pluginsReady && pluginsWorkspace.bootstrapping);
  AppSection get section => _navigation.section.value;
  ValueListenable<AppSection> get sectionListenable => _navigation.section;
  ValueListenable<int> get galleryListenable =>
      _selectionEffects.galleryListenable;
  ValueListenable<int> get detailListenable =>
      _selectionEffects.detailListenable;
  ValueListenable<PluginUiRoute?> get pluginPageListenable =>
      _navigation.pluginPage;
  PluginUiRoute? get activePluginPage => _navigation.pluginPage.value;
  List<PluginUiRoute> get pluginNavigationEntries =>
      _navigation.entries(pluginUi);
  String? get persistenceError =>
      (_lifecycleReady ? _lifecycle.commandError : null) ??
      _persistence.error ??
      library.view.error;
  bool get initializationComplete =>
      _lifecycleReady && _lifecycle.initializationComplete;
  bool get coreBridgeAvailable => _coreBridge.available;
  bool get dataOperationsPaused => _dataSession.paused;

  List<DataSessionParticipant> _buildParticipants() =>
      buildDataSessionParticipants(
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
      );

  (int, int) _primaryDisplaySize() {
    if (!_sessionReady) return (0, 0);
    final p = wallpaperSession.displays.view.primaryDisplay;
    if (p == null) return (0, 0);
    return (p.width ?? 0, p.height ?? 0);
  }

  Future<void> _syncDesktopFilterToCore() async {
    if (_disposed || !_coreBridge.available) return;
    final (minW, minH) = _downloadPolicy.minDimensions;
    try {
      await Future.wait([
        _coreBridge.request('set_setting', {
          'key': 'desktop.filter.landscape_only',
          'value': _downloadPolicy.landscapeOnly ? 'true' : 'false',
        }),
        _coreBridge.request('set_setting', {
          'key': 'desktop.filter.min_width',
          'value': '$minW',
        }),
        _coreBridge.request('set_setting', {
          'key': 'desktop.filter.min_height',
          'value': '$minH',
        }),
      ]);
    } on Object {
      // Best-effort sync to SQLite planner settings; tests without core ignore.
    }
  }

  void _notifyIfActive() {
    if (!_disposed) notifyListeners();
  }

  void _recordError(String component, String event, Object error) =>
      recordAppError(_logSink, component, event, error);

  void setWindowVisible(bool visible) {
    final becameVisible = !_windowVisible && visible;
    _windowVisible = visible;
    if (becameVisible && _lifecycleReady) {
      _selectionEffects.handleWindowVisibilityChanged(visible: true);
    }
  }

  Future<void> trimMemory() => _lifecycle.trimMemory();

  void initializePlatform() => unawaited(initialize());

  Future<void> initialize() => _lifecycle.initialize();

  Future<void> prepareToQuit() {
    return _lifecycle.prepareToQuit();
  }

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

  void selectPluginPage(PluginUiRoute route) {
    _navigation.selectPlugin(pluginUi, route);
    notifyListeners();
  }

  void selectPluginPageForSetup(String pluginId, String pageId) {
    _navigation.configurePlugin(pluginUi, pluginId, pageId);
    notifyListeners();
  }

  void selectSection(AppSection value) {
    _navigation.selectSection(value);
    if (_domainRoutes[value] case final route?) {
      _navigation.open(route);
      _selectionEffects.refreshDetail();
      notifyListeners();
      return;
    }
    switch (value) {
      case AppSection.library:
        library.setView(LibraryView.home);
        if (_libraryRoute case final route?) {
          _navigation.open(route(LibraryView.home));
        }
      case AppSection.localLibrary:
        library.setView(LibraryView.saved);
        if (_libraryRoute case final route?) {
          _navigation.open(route(LibraryView.saved));
        }
      case AppSection.favorites:
        library.setView(LibraryView.favorites);
        if (_libraryRoute case final route?) {
          _navigation.open(route(LibraryView.favorites));
        }
      default:
        break;
    }
    _selectionEffects.refreshGallery();
    _selectionEffects.refreshDetail();
    notifyListeners();
  }

  Future<void> handleExternalCommand(List<String> arguments) =>
      _lifecycle.handleExternalCommand(arguments);

  Future<void> handleSystemResume() => _lifecycle.handleSystemResume();

  void handleDisplayMetricsChanged() =>
      _lifecycle.handleDisplayMetricsChanged();

  @override
  void dispose() {
    _disposed = true;
    _lifecycle.dispose();
    _wiring.dispose();
    _selectionEffects.dispose();
    widgetsWorkspace.dispose();
    wallpaperSync.dispose();
    pluginUi.dispose();
    _navigation.dispose();
    storyTranslation.dispose();
    pluginsWorkspace.dispose();
    sourcesWorkspace.dispose();
    wallpaperSession.dispose();
    automationWorkspace.dispose();
    library.dispose();
    accountWorkspace.dispose();
    settingsWorkspace.dispose();
    _persistence.dispose();
    super.dispose();
  }
}
