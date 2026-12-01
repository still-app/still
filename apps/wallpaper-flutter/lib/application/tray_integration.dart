import 'dart:async';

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
import '../models/wallpaper_asset.dart';
import '../services/application_data_session.dart';
import '../services/plugin_ui_service.dart';
import '../services/portable_log_service.dart';
import '../services/story_translation_service.dart';
import '../services/window_control.dart';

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

/// Bridges native Windows/desktop system tray actions and live tooltip status
/// to the Flutter library, playback, and wallpaper session controllers.
class StillTrayIntegration {
  StillTrayIntegration({
    required this.library,
    required this.wallpaperSession,
    required this.automation,
  });

  final LibraryWorkspaceController library;
  final WallpaperSession wallpaperSession;
  final AutomationWorkspaceController automation;

  String? _lastTooltip;
  bool _bound = false;

  void bind() {
    if (_bound) return;
    _bound = true;
    WindowControl.setTrayActionHandler(_handleAction);
    syncTooltip();
  }

  void dispose() {
    if (!_bound) return;
    _bound = false;
    WindowControl.setTrayActionHandler(null);
  }

  void syncTooltip() {
    final active = _currentDesktopOrSelectedAsset();
    final playing = automation.view.enabled;
    final parts = <String>['Still'];
    if (active != null && active.title.trim().isNotEmpty) {
      parts.add(active.title.trim());
    }
    if (playing) parts.add('▶');
    final next = parts.join(' · ');
    if (next == _lastTooltip) return;
    _lastTooltip = next;
    unawaited(WindowControl.updateTrayTooltip(next));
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
    switch (action) {
      case 'next_wallpaper':
        unawaited(automation.rotateNow());
      case 'toggle_playback':
        unawaited(automation.setEnabled(!automation.view.enabled));
      case 'favorite_current':
        final asset = _currentDesktopOrSelectedAsset();
        if (asset != null) library.toggleFavorite(asset.id);
    }
    syncTooltip();
  }
}
