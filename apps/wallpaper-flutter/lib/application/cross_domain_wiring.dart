import 'dart:async';

import 'package:flutter/foundation.dart';

import '../features/account_workspace/controller.dart';
import '../features/automation_workspace/controller.dart';
import '../features/library_workspace/controller.dart';
import '../features/plugins_workspace/controller.dart';
import '../features/settings_workspace/controller.dart';
import '../features/sources_workspace/controller.dart';
import '../features/wallpaper_session/controller.dart';
import '../features/wallpaper_sync/controller.dart';
import '../features/widgets_workspace/controller.dart';
import '../models/plugin_ui.dart';
import '../models/wallpaper_asset.dart';
import '../services/app_navigation.dart';
import '../services/plugin_ui_service.dart';
import '../services/source_manager.dart';
import 'persistence.dart';
import 'selection_effects_coordinator.dart';
import 'tray_integration.dart';
import 'wallpaper_sync_auth.dart';

/// Wires reactive cross-domain observers and owns the tray bridge once startup
/// finishes, keeping [StillAppState] free of manual listener orchestration.
final class CrossDomainWiring {
  CrossDomainWiring({
    required this.library,
    required this.settingsWorkspace,
    required this.pluginUi,
    required this.automationWorkspace,
    required this.wallpaperSession,
    required this.sources,
    required this.widgetsWorkspace,
    required this.pluginsWorkspace,
    required this.sourcesWorkspace,
    required this.accountWorkspace,
    required this.wallpaperSync,
    required this.wallpaperSyncBridge,
    required this.persistence,
    required this.navigation,
    required this.selectionEffects,
    required this.isDisposed,
    required this.isInitializationComplete,
    required this.onManualDesktopApply,
    required this.recordError,
    required this.notifyHost,
  });

  final LibraryWorkspaceController library;
  final SettingsWorkspaceController settingsWorkspace;
  final PluginUiService pluginUi;
  final AutomationWorkspaceController automationWorkspace;
  final WallpaperSession wallpaperSession;
  final SourceManager sources;
  final WidgetsWorkspaceController widgetsWorkspace;
  final PluginsWorkspaceController pluginsWorkspace;
  final SourcesWorkspaceController sourcesWorkspace;
  final AccountWorkspaceController accountWorkspace;
  final WallpaperSyncController wallpaperSync;
  final WallpaperSyncStateBridge wallpaperSyncBridge;
  final ApplicationPersistence persistence;
  final AppNavigation navigation;
  final SelectionEffectsCoordinator selectionEffects;
  final bool Function() isDisposed;
  final bool Function() isInitializationComplete;
  final void Function(DateTime utc) onManualDesktopApply;
  final void Function(String component, String event, Object error) recordError;
  final VoidCallback notifyHost;

  StillTrayIntegration? _tray;
  bool? _lastAutomationEnabled;

  void Function(AppSection)? onOpenSection;
  void Function(PluginUiRoute)? onOpenPluginPage;
  List<PluginUiRoute> Function()? pluginActionsProvider;

  void bind() {
    settingsWorkspace.addListener(_onSettingsChanged);
    pluginUi.addListener(_onPluginUiChanged);
    automationWorkspace.addListener(_onAutomationChanged);
    wallpaperSession.addListener(_onWallpaperChanged);
    library.attachAutomation(automationWorkspace.runtime);
    library.attachCurrentDesktop(
      () => resolveCurrentDesktopAsset(wallpaperSession, library),
    );
    library.attachSourceManager(sources);
    widgetsWorkspace.addListener(_onNotifyIfActive);
    pluginsWorkspace.addListener(_onNotifyIfActive);
    sourcesWorkspace.addListener(_onNotifyIfActive);
    accountWorkspace.addListener(_onAccountWorkspaceChanged);
    library.metadata.addListener(_onNotifySyncIfInitialized);
    library.taste.addListener(_onNotifySyncIfInitialized);
    library.contentPolicy.addListener(_onNotifySyncIfInitialized);
    pluginsWorkspace.updates.addListener(_onNotifySyncIfInitialized);
    wallpaperSync.addListener(_onNotifyIfActive);
    persistence.addListener(_onNotifyIfActive);
  }

  void bindTray() {
    _tray?.dispose();
    _tray = StillTrayIntegration(
      library: library,
      wallpaperSession: wallpaperSession,
      automation: automationWorkspace,
      settings: settingsWorkspace,
      widgets: widgetsWorkspace,
      pluginActionsProvider: pluginActionsProvider,
      onOpenSection: onOpenSection,
      onOpenPluginPage: onOpenPluginPage,
    )..bind();
  }

  void syncTray() => _tray?.syncTooltip();

  void refreshLibrarySourceCatalog() {
    final sourcePlugins = pluginsWorkspace.sourcePlugins;
    sources.setSearchablePlugins([
      for (final plugin in sourcePlugins)
        if (plugin.supportsSearch) plugin.id,
    ]);
    final knownSources = [
      for (final plugin in sourcePlugins)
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

  void handleLocalDesktopApplied(WallpaperAsset asset, {String? displayId}) {
    final nowUtc = DateTime.now().toUtc();
    onManualDesktopApply(nowUtc);
    unawaited(wallpaperSync.recordManualDesktopApply(nowUtc));
    library.taste.recordDesktopApply(asset);
    library.syncAmbient();
    _tray?.syncTooltip();
    triggerAutoWallpaperSync(
      wallpaperSync: wallpaperSync,
      asset: asset,
      onError: recordError,
    );
  }

  void handleLocalDesktopRestored(WallpaperAsset asset, {String? displayId}) {
    library.syncAmbient();
    _tray?.syncTooltip();
  }

  void _onNotifyIfActive() {
    if (!isDisposed()) notifyHost();
  }

  void _onNotifySyncIfInitialized() {
    if (!isDisposed() && isInitializationComplete()) {
      accountWorkspace.notifyLocalChange();
    }
  }

  void _onSettingsChanged() {
    if (isDisposed()) return;
    if (isInitializationComplete()) {
      wallpaperSync.handleNetworkPolicyChanged();
    }
    _tray?.syncTooltip();
    selectionEffects.refreshDetail();
    notifyHost();
  }

  void _onPluginUiChanged() {
    if (isDisposed()) return;
    navigation.reconcile(pluginUi);
    wallpaperSyncBridge.reconcilePluginEnabled();
    notifyHost();
  }

  void _onAutomationChanged() {
    if (isDisposed()) return;
    final enabled = automationWorkspace.view.enabled;
    if (_lastAutomationEnabled != enabled) {
      _lastAutomationEnabled = enabled;
      if (isInitializationComplete()) {
        wallpaperSync.notifyRotationCapabilityChanged();
      }
    }
    selectionEffects.refreshDetail();
    _tray?.syncTooltip();
    _onNotifySyncIfInitialized();
    notifyHost();
  }

  void _onWallpaperChanged() {
    if (isDisposed()) return;
    library.syncAmbient();
    selectionEffects.refreshDetail();
    _tray?.syncTooltip();
    widgetsWorkspace.notifyContextChanged(wallpaperChanged: true);
    notifyHost();
  }

  void _onAccountWorkspaceChanged() {
    if (isDisposed()) return;
    if (isInitializationComplete()) wallpaperSyncBridge.reconcileAccount();
    notifyHost();
  }

  void dispose() {
    _tray?.dispose();
    _tray = null;
    library.metadata.removeListener(_onNotifySyncIfInitialized);
    library.taste.removeListener(_onNotifySyncIfInitialized);
    library.contentPolicy.removeListener(_onNotifySyncIfInitialized);
    pluginsWorkspace.updates.removeListener(_onNotifySyncIfInitialized);
    widgetsWorkspace.removeListener(_onNotifyIfActive);
    wallpaperSync.removeListener(_onNotifyIfActive);
    pluginUi.removeListener(_onPluginUiChanged);
    pluginsWorkspace.removeListener(_onNotifyIfActive);
    sourcesWorkspace.removeListener(_onNotifyIfActive);
    wallpaperSession.removeListener(_onWallpaperChanged);
    automationWorkspace.removeListener(_onAutomationChanged);
    accountWorkspace.removeListener(_onAccountWorkspaceChanged);
    settingsWorkspace.removeListener(_onSettingsChanged);
    persistence.removeListener(_onNotifyIfActive);
  }
}
