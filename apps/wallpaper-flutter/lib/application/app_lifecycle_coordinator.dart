import 'dart:async';

import 'package:flutter/foundation.dart';

import '../capabilities/wallpaper_actions.dart'
    show UnresolvedWallpaperTransactions;
import '../features/account_workspace/controller.dart';
import '../features/automation_workspace/controller.dart';
import '../features/library_workspace/controller.dart';
import '../features/plugins_workspace/controller.dart';
import '../features/settings_workspace/controller.dart';
import '../features/sources_workspace/controller.dart';
import '../features/wallpaper_session/controller.dart';
import '../features/wallpaper_sync/controller.dart';
import '../models/app_state_models.dart';
import '../models/persisted_app_data.dart';
import '../services/app_state_repository.dart';
import '../services/application_data_session.dart';
import '../services/core_bridge.dart';
import '../services/source_manager.dart';
import '../services/wallpaper_execution_queue.dart';
import '../services/wallpaper_history_projection.dart';
import '../services/window_control.dart';
import 'bootstrap.dart';
import 'default_sources_bootstrap.dart';
import 'persistence.dart';
import 'selection_effects_coordinator.dart';
import 'state_snapshots.dart';
import 'wallpaper_sync_auth.dart';

/// Coordinates application startup, portable data restoration, deferred
/// background tasks, OS wake/display events, memory trimming, and clean quit.
final class AppLifecycleCoordinator {
  AppLifecycleCoordinator({
    required this.coreBridge,
    required this.stateRepository,
    required this.library,
    required this.pluginsWorkspace,
    required this.sourcesWorkspace,
    required this.sources,
    required this.settingsWorkspace,
    required this.accountWorkspace,
    required this.automationWorkspace,
    required this.wallpaperSession,
    required this.wallpaperSync,
    required this.wallpaperSyncBridge,
    required this.snapshots,
    required this.persistence,
    required this.dataSession,
    required this.selectionEffects,
    required this.isDisposed,
    required this.refreshLibrarySourceCatalog,
    required this.onInitializedTrayBind,
    this.onDesktopFilterChanged,
    required this.selectLibrarySection,
    required this.recordError,
    required this.notifyHost,
  });

  final CoreBridge coreBridge;
  final AppStateRepository stateRepository;
  final LibraryWorkspaceController library;
  final PluginsWorkspaceController pluginsWorkspace;
  final SourcesWorkspaceController sourcesWorkspace;
  final SourceManager sources;
  final SettingsWorkspaceController settingsWorkspace;
  final AccountWorkspaceController accountWorkspace;
  final AutomationWorkspaceController automationWorkspace;
  final WallpaperSession wallpaperSession;
  final WallpaperSyncController wallpaperSync;
  final WallpaperSyncStateBridge wallpaperSyncBridge;
  final ApplicationSnapshots snapshots;
  final ApplicationPersistence persistence;
  final ApplicationDataSession dataSession;
  final SelectionEffectsCoordinator selectionEffects;
  final bool Function() isDisposed;
  final VoidCallback refreshLibrarySourceCatalog;
  final VoidCallback onInitializedTrayBind;
  final VoidCallback? onDesktopFilterChanged;
  final VoidCallback selectLibrarySection;
  final void Function(String component, String event, Object error) recordError;
  final VoidCallback notifyHost;

  Future<void>? _initializationFuture;
  Timer? _deferredBackgroundTimer;
  Timer? _postBootstrapTrimTimer;
  bool _initializationComplete = false;
  bool _quitting = false;
  String? _commandError;

  bool get initializationComplete => _initializationComplete;
  String? get commandError => _commandError;
  bool get isBootstrappingCore =>
      coreBridge is NativeCoreBridge &&
      _initializationFuture != null &&
      !_initializationComplete;

  Future<void> initialize() {
    if (_initializationFuture case final pending?) return pending;
    final task = _initialize();
    _initializationFuture = task;
    if (coreBridge is NativeCoreBridge) {
      library.notifyBootstrapChanged();
      sourcesWorkspace.notifyBootstrapChanged();
    }
    return task;
  }

  Future<void> prepareToQuit() async {
    _quitting = true;
    cancelDeferredBackground();
    accountWorkspace.abortNetworkForQuit();
    wallpaperSync.abortNetworkForQuit();
    pluginsWorkspace.abortNetworkForQuit();
    sources.abortForQuit();
    if (_initializationFuture case final pending?) {
      await pending;
    }
    await dataSession.shutdown();
  }

  void cancelDeferredBackground() {
    _deferredBackgroundTimer?.cancel();
    _deferredBackgroundTimer = null;
    _postBootstrapTrimTimer?.cancel();
    _postBootstrapTrimTimer = null;
  }

  void _scheduleDeferredBackground() {
    cancelDeferredBackground();
    if (isDisposed() || _quitting || dataSession.paused) return;
    _deferredBackgroundTimer = Timer(const Duration(milliseconds: 1500), () {
      _deferredBackgroundTimer = null;
      if (isDisposed() || _quitting || dataSession.paused) return;
      library.startBackgroundLoading();
      if (coreBridge is NativeCoreBridge) {
        unawaited(_runOneTimeHdUpgrade());
      }
      if (settingsWorkspace.autoCheckUpdates) {
        unawaited(settingsWorkspace.checkForUpdates(silent: true));
      }
      accountWorkspace.startBackground();
      pluginsWorkspace.startBackground();
      if (coreBridge is NativeCoreBridge) {
        _postBootstrapTrimTimer = Timer(const Duration(seconds: 3), () {
          _postBootstrapTrimTimer = null;
          if (isDisposed() || _quitting || dataSession.paused) return;
          unawaited(trimMemory());
          unawaited(WindowControl.trimWorkingSet());
        });
      }
    });
  }

  Future<void> _runOneTimeHdUpgrade() async {
    if (isDisposed() ||
        _quitting ||
        dataSession.paused ||
        !coreBridge.available) {
      return;
    }
    try {
      final done = await coreBridge.request('get_setting', const {
        'key': 'sources.hd_upgrade_v1',
      });
      if (done == 'done' || isDisposed() || _quitting || dataSession.paused) {
        return;
      }
      final outcome = await coreBridge.request('sources', const {
        'command': 'upgrade_low_res_assets',
        'retire_unupgradable': true,
      });
      if (isDisposed() || _quitting || dataSession.paused || outcome is! Map) {
        return;
      }
      final upgraded = (outcome['upgraded'] as num?)?.toInt() ?? 0;
      final deduplicated = (outcome['deduplicated'] as num?)?.toInt() ?? 0;
      final retired = (outcome['retired'] as num?)?.toInt() ?? 0;
      final failed = (outcome['failed'] as num?)?.toInt() ?? 0;
      if (failed == 0) {
        await coreBridge.request('set_setting', const {
          'key': 'sources.hd_upgrade_v1',
          'value': 'done',
        });
      }
      if (!isDisposed() &&
          !_quitting &&
          !dataSession.paused &&
          upgraded + deduplicated + retired > 0) {
        await library.refreshSources();
      }
    } on Object {
      // Best-effort background migration; retries cleanly if interrupted.
    }
  }

  Future<void> _initialize() async {
    await _restorePortableData();
    if (isDisposed() || _quitting) return;
    await pluginsWorkspace.initialize(
      installBundled: coreBridge is NativeCoreBridge,
    );
    if (isDisposed() || _quitting) return;
    var defaultSourcesBootstrapped = false;
    if (coreBridge is NativeCoreBridge) {
      try {
        defaultSourcesBootstrapped = await bootstrapDefaultSources(
          bridge: coreBridge,
          plugins: pluginsWorkspace,
          sources: sources,
          localeTag: settingsWorkspace.locale.value?.toLanguageTag(),
        );
        if (defaultSourcesBootstrapped && !isDisposed() && !_quitting) {
          refreshLibrarySourceCatalog();
        }
      } catch (error) {
        recordError('sources', 'default_bootstrap_failed', error);
      }
    }
    if (isDisposed() || _quitting) return;
    if (defaultSourcesBootstrapped ||
        pluginsWorkspace.lastBootstrapUpdated ||
        library.assets.isEmpty ||
        coreBridge is! NativeCoreBridge) {
      await library.refreshSources();
    }
    if (isDisposed() || _quitting) return;
    final native = coreBridge is NativeCoreBridge;
    if (!native) {
      library.startBackgroundLoading();
    }
    await Future.wait([
      wallpaperSession.initialize(),
      settingsWorkspace.initialize(),
    ]);
    if (isDisposed() || _quitting) return;
    if (coreBridge.available) await automationWorkspace.initialize();
    if (isDisposed() || _quitting) return;
    await accountWorkspace.initialize();
    if (isDisposed() || _quitting) return;
    await wallpaperSyncBridge.initializeAndSyncAccount();
    if (isDisposed() || _quitting) return;
    _initializationComplete = true;
    library.notifyBootstrapChanged();
    sourcesWorkspace.notifyBootstrapChanged();
    persistence.initialized();
    persistence.scheduleState();
    persistence.scheduleSettings();
    if (!native) {
      accountWorkspace.startBackground();
      if (accountWorkspace.syncEnabled) await accountWorkspace.synchronizeNow();
    }
    if (isDisposed() || _quitting) return;
    try {
      await automationWorkspace.runtime.manual(
        WallpaperExecutionKind.displayProbe,
        (lease) => wallpaperSession.recover(),
        pauseAutomation: false,
      );
    } on UnresolvedWallpaperTransactions {
      // Surfaced via WallpaperSessionRecoveryPanel and window_actions.
    } catch (error) {
      wallpaperSession.history.recordError(error);
    }
    if (isDisposed() || _quitting) return;
    _reconcileDaemonDesktopPosition();
    onDesktopFilterChanged?.call();
    await automationWorkspace.runtime.start();
    if (isDisposed() || _quitting) return;
    if (native) {
      if (!dataSession.paused) _scheduleDeferredBackground();
    } else {
      pluginsWorkspace.startBackground();
    }
    onInitializedTrayBind();
    notifyHost();
  }

  Future<void> _restorePortableData() async {
    await library.taste.load();
    if (isDisposed()) return;
    try {
      final values = await Future.wait<Object>([
        stateRepository.loadState(),
        stateRepository.loadSettings(),
      ]);
      if (isDisposed()) return;
      final saved = values[0] as PersistedAppState;
      await library.initialize(restored: snapshots.restoredLibraryState(saved));
      if (isDisposed()) return;
      _applyPersistedState(snapshots.migrateLocalIdentity(saved));
      _applyPersistedSettings(values[1] as PersistedAppSettings);
      persistence.restoredSettings();
    } catch (error) {
      if (isDisposed()) return;
      persistence.recordRestoreError(error);
    }
    selectionEffects.refreshGallery();
    selectionEffects.refreshDetail();
    notifyHost();
  }

  void _applyPersistedState(PersistedAppState saved) {
    final availableIds = library.catalog.byId.keys.toSet();
    wallpaperSession.restoreState(saved, availableIds);
    final activeDesktopId = resolveCurrentDesktopAsset(
      wallpaperSession,
      library,
    )?.id;
    final restoredSelection =
        (activeDesktopId != null && availableIds.contains(activeDesktopId))
        ? activeDesktopId
        : (availableIds.contains(saved.selectedWallpaperId)
              ? saved.selectedWallpaperId
              : null);
    library.select(restoredSelection, reveal: restoredSelection != null);
    automationWorkspace.restoreLegacy(enabled: saved.rotationEnabled);
  }

  void _reconcileDaemonDesktopPosition() {
    if (isDisposed()) return;
    final availableIds = library.catalog.byId;
    final lockScreenIds = <String>{};
    DateTime? latestSessionDesktopAt;
    for (final entry in wallpaperSession.history.entries) {
      if (entry.action == HistoryAction.lockScreen) {
        lockScreenIds.add(entry.id);
      } else if (entry.success) {
        final occurredUtc = entry.occurredAt.toUtc();
        if (latestSessionDesktopAt == null ||
            occurredUtc.isAfter(latestSessionDesktopAt)) {
          latestSessionDesktopAt = occurredUtc;
        }
      }
    }
    final coreDesktopEvents = coreBridge.available
        ? library.recentCoreHistory
              .where(
                (event) => event.succeeded && !lockScreenIds.contains(event.id),
              )
              .toList(growable: false)
        : library.recentCoreHistory.take(0).toList(growable: false);
    final displays = wallpaperSession.displays.view.displays;
    final aliases = wallpaperSession.displays.data.aliases;
    final currentBindings = wallpaperSession.displays.data.stableBindings;
    var updated = false;

    if (coreDesktopEvents.isNotEmpty) {
      if (displays.isNotEmpty) {
        for (final display in displays) {
          final matched =
              coreDesktopEvents
                  .where(
                    (event) =>
                        event.displayId == null ||
                        event.displayId == display.id ||
                        aliases[event.displayId] == display.id ||
                        isSyntheticFallbackDisplayId(event.displayId!),
                  )
                  .firstOrNull ??
              (displays.length == 1 ? coreDesktopEvents.first : null);
          if (matched == null || !availableIds.containsKey(matched.assetId)) {
            continue;
          }
          final newerThanSession =
              latestSessionDesktopAt == null ||
              matched.appliedAt.isAfter(latestSessionDesktopAt);
          final currentBinding = currentBindings[display.id];
          if ((newerThanSession || currentBinding == null) &&
              currentBinding != matched.assetId) {
            wallpaperSession.displays.rememberWallpaper(
              display.id,
              matched.assetId,
              notifyPersistence: false,
            );
            updated = true;
          }
        }
      } else {
        final newest = coreDesktopEvents.first;
        if (availableIds.containsKey(newest.assetId) &&
            (latestSessionDesktopAt == null ||
                newest.appliedAt.isAfter(latestSessionDesktopAt))) {
          updated = true;
        }
      }
    }

    final newestCore = coreDesktopEvents.isNotEmpty
        ? coreDesktopEvents.first
        : null;
    final activeId =
        resolveCurrentDesktopAsset(wallpaperSession, library)?.id ??
        (newestCore != null && availableIds.containsKey(newestCore.assetId)
            ? newestCore.assetId
            : null);
    var selectionChanged = false;
    if (activeId != null &&
        availableIds.containsKey(activeId) &&
        activeId != library.view.selected?.id) {
      library.select(activeId, reveal: true);
      selectionChanged = true;
    }
    if (!updated && !selectionChanged) return;
    library.syncAmbient();
    if (updated) persistence.scheduleState();
    selectionEffects.refreshDetail();
    notifyHost();
  }

  void _applyPersistedSettings(PersistedAppSettings saved) {
    wallpaperSession.restoreSettings(saved);
    settingsWorkspace.restorePreferences(saved);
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

  Future<void> handleExternalCommand(List<String> arguments) async {
    if (isDisposed() || dataSession.paused) {
      throw StateError('The data session is not accepting imports');
    }
    late final List<String> images;
    try {
      images = resolveExternalImportImages(arguments);
    } on FormatException catch (error) {
      _commandError = error.message;
      recordError('application', 'invalid_launch_arguments', error);
      notifyHost();
      return;
    }
    if (images.isEmpty) return;
    selectLibrarySection();
    await library.importFiles(images);
  }

  Future<void> handleSystemResume() async {
    if (!_initializationComplete || isDisposed()) return;
    await automationWorkspace.handleWake();
    unawaited(wallpaperSync.handleSystemResume());
    if (accountWorkspace.signedIn && accountWorkspace.syncEnabled) {
      unawaited(accountWorkspace.synchronizeNow());
    }
  }

  void handleDisplayMetricsChanged() {
    if (_initializationComplete && !isDisposed()) {
      wallpaperSession.displayMetricsChanged();
      onDesktopFilterChanged?.call();
    }
  }

  Future<void> trimMemory() async {
    if (isDisposed() || !coreBridge.available || dataSession.paused) return;
    try {
      await coreBridge.request('trim_memory');
    } on Object {
      // Best-effort memory trim when hidden or minimized.
    }
    if (coreBridge case final NativeCoreBridge native) {
      native.trimIdleWorkers();
    }
  }

  void dispose() {
    cancelDeferredBackground();
  }
}
