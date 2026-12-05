import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../application/persistence.dart';
import '../features/account_workspace/controller.dart';
import '../features/automation_workspace/controller.dart';
import '../features/library_workspace/controller.dart';
import '../features/plugins_workspace/controller.dart';
import '../features/settings_workspace/controller.dart';
import '../features/sources_workspace/controller.dart';
import '../features/wallpaper_session/controller.dart';
import '../features/wallpaper_sync/controller.dart';
import '../features/widgets_workspace/controller.dart';
import '../l10n/l10n.dart';
import '../models/persisted_app_data.dart';
import '../models/plugin_ui.dart';
import '../models/wallpaper_asset.dart';
import '../services/application_data_session.dart';
import '../services/external_link.dart';
import '../services/plugin_ui_service.dart';
import '../services/portable_log_service.dart';
import '../services/story_translation_service.dart';
import '../services/window_control.dart';
import 'tray_menu.dart';

List<DataSessionParticipant> buildDataSessionParticipants({
  required AccountWorkspaceController account,
  required ApplicationPersistence persistence,
  required SettingsWorkspaceController settings,
  required WallpaperSession wallpaper,
  required PluginsWorkspaceController plugins,
  required SourcesWorkspaceController sources,
  required LibraryWorkspaceController library,
  required PluginUiService pluginUi,
  required StoryTranslationService storyTranslation,
  required WidgetsWorkspaceController widgets,
  required WallpaperSyncController wallpaperSync,
  required StillLogSink logSink,
}) => [
  DataSessionParticipant(suspend: account.suspend, resume: account.resume),
  DataSessionParticipant(
    suspend: persistence.suspend,
    resume: persistence.resume,
  ),
  DataSessionParticipant(suspend: settings.suspend, resume: settings.resume),
  DataSessionParticipant(suspend: wallpaper.suspend, resume: wallpaper.resume),
  DataSessionParticipant(
    suspend: () => Future.wait([plugins.suspend(), sources.suspend()]),
    resume: () {
      sources.resume();
      plugins.resume();
    },
  ),
  DataSessionParticipant(suspend: library.suspend, resume: library.resume),
  DataSessionParticipant(suspend: pluginUi.suspend, resume: pluginUi.resume),
  DataSessionParticipant(
    suspend: storyTranslation.suspend,
    resume: storyTranslation.resume,
  ),
  DataSessionParticipant(suspend: widgets.suspend, resume: widgets.resume),
  DataSessionParticipant(
    suspend: wallpaperSync.suspend,
    resume: () => unawaited(wallpaperSync.resume()),
  ),
  if (logSink is PortableLogService)
    DataSessionParticipant(suspend: logSink.suspend, resume: logSink.resume),
];

/// Bridges native Windows/desktop system tray actions, menu entries, and live
/// tooltip status to the Flutter library, playback, widget, and session owners.
class StillTrayIntegration {
  StillTrayIntegration({
    required this.library,
    required this.wallpaperSession,
    required this.automation,
    this.settings,
    this.widgets,
    this.pluginActionsProvider,
    this.onOpenSection,
    this.onOpenPluginPage,
    Future<bool> Function(String uri)? openExternal,
  }) : _openExternal = openExternal ?? ExternalLink.open;

  final LibraryWorkspaceController library;
  final WallpaperSession wallpaperSession;
  final AutomationWorkspaceController automation;
  final SettingsWorkspaceController? settings;
  final WidgetsWorkspaceController? widgets;
  final List<PluginUiRoute> Function()? pluginActionsProvider;
  final void Function(AppSection section)? onOpenSection;
  final void Function(PluginUiRoute route)? onOpenPluginPage;
  final Future<bool> Function(String uri) _openExternal;

  String? _lastTooltip;
  String? _lastMenuSignature;
  bool _bound = false;

  void bind() {
    if (_bound) return;
    _bound = true;
    WindowControl.setTrayActionHandler(_handleAction);
    settings?.preferencesListenable.addListener(syncTooltip);
    settings?.locale.addListener(syncTooltip);
    widgets?.addListener(syncTooltip);
    syncTooltip();
  }

  void dispose() {
    if (!_bound) return;
    _bound = false;
    settings?.preferencesListenable.removeListener(syncTooltip);
    settings?.locale.removeListener(syncTooltip);
    widgets?.removeListener(syncTooltip);
    WindowControl.setTrayActionHandler(null);
  }

  void syncTooltip() {
    final active = _currentDesktopOrSelectedAsset();
    final playing = automation.view.enabled;
    final locale =
        settings?.locale.value ?? resolveSupportedLocale(Platform.localeName);
    final l10n = lookupAppLocalizations(locale);
    final statusLabel = playing ? l10n.statusBarRotating : l10n.statusBarPaused;
    final parts = <String>['Still', statusLabel];
    if (active != null && active.title.trim().isNotEmpty) {
      parts.add(active.title.trim());
    }
    final next = parts.join(' · ');
    if (next != _lastTooltip) {
      _lastTooltip = next;
      unawaited(WindowControl.updateTrayTooltip(next));
    }
    _syncMenu(active, playing, l10n);
  }

  void _syncMenu(WallpaperAsset? active, bool playing, AppLocalizations l10n) {
    final prefs = settings?.trayMenu ?? const TrayMenuPreferences();
    final isFavorited =
        active != null && library.savedState.favoriteIds.contains(active.id);
    final menuItems = buildTrayMenuItems(
      preferences: prefs,
      l10n: l10n,
      activeWallpaper: active,
      rotationEnabled: playing,
      isFavorited: isFavorited,
      widgets: trayWidgetInstances(widgets),
      pluginActions: pluginActionsProvider?.call() ?? const [],
    );
    final signature = jsonEncode(menuItems);
    if (signature == _lastMenuSignature) return;
    _lastMenuSignature = signature;
    unawaited(WindowControl.updateTrayMenu(menuItems));
  }

  WallpaperAsset? _currentDesktopOrSelectedAsset() {
    final bindings = wallpaperSession.displays.data.stableBindings;
    final primaryId = wallpaperSession.displays.view.displays.firstOrNull?.id;
    final id = primaryId != null
        ? bindings[primaryId]
        : bindings.values.firstOrNull;
    if (id != null) {
      final asset = library.asset(id);
      if (asset != null) return asset;
    }
    return library.view.selected;
  }

  void _handleAction(String action) {
    if (action.startsWith('widget:')) {
      final widgetId = action.substring('widget:'.length);
      final controller = widgets;
      if (controller != null && controller.accepting) {
        unawaited(
          controller.editInstance(
            widgetId,
            (current) => current.copyWith(enabled: !current.enabled),
          ),
        );
      }
      return;
    }
    if (action.startsWith('nav:')) {
      final target = action.substring('nav:'.length);
      final section = switch (target) {
        'library' => AppSection.library,
        'favorites' => AppSection.favorites,
        'settings' => AppSection.settings,
        _ => null,
      };
      if (section != null) onOpenSection?.call(section);
      return;
    }
    if (action.startsWith('plugin:')) {
      final key = action.substring('plugin:'.length);
      final route = pluginActionsProvider
          ?.call()
          .where((item) => item.key == key)
          .firstOrNull;
      if (route != null) onOpenPluginPage?.call(route);
      return;
    }
    switch (action) {
      case 'next_wallpaper':
        unawaited(automation.rotateNow());
      case 'toggle_playback':
        unawaited(automation.setEnabled(!automation.view.enabled));
      case 'favorite_current':
        final asset = _currentDesktopOrSelectedAsset();
        if (asset != null) unawaited(library.toggleFavorite(asset.id));
      case 'open_source':
        final asset = _currentDesktopOrSelectedAsset();
        if (hasOpenableSourceUri(asset)) {
          unawaited(_openExternal(asset!.sourceUri.trim()));
        }
    }
    syncTooltip();
  }
}
