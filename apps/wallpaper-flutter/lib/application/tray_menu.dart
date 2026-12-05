import '../features/widgets_workspace/controller.dart';
import '../l10n/l10n.dart';
import '../models/persisted_app_data.dart';
import '../models/plugin_ui.dart';
import '../models/wallpaper_asset.dart';
import '../models/widget_plugin.dart';

/// Returns whether [asset] has an HTTP(S) source page URI that can be
/// opened in the user's browser.
bool hasOpenableSourceUri(WallpaperAsset? asset) {
  if (asset == null) return false;
  final uri = Uri.tryParse(asset.sourceUri.trim());
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty;
}

/// Builds native desktop tray menu entries with structured semantic icons and
/// pure localized labels (no inline Unicode symbol prefixes).
List<Map<String, Object?>> buildTrayMenuItems({
  required TrayMenuPreferences preferences,
  required AppLocalizations l10n,
  WallpaperAsset? activeWallpaper,
  required bool rotationEnabled,
  required bool isFavorited,
  List<WidgetInstance> widgets = const [],
  List<PluginUiRoute> pluginActions = const [],
}) {
  final items = <Map<String, Object?>>[];
  final activeTitle = activeWallpaper?.title.trim();
  final rawDisplayTitle = (activeTitle != null && activeTitle.isNotEmpty)
      ? activeTitle
      : null;
  final displayTitle = rawDisplayTitle != null && rawDisplayTitle.length > 34
      ? '${rawDisplayTitle.substring(0, 33)}…'
      : rawDisplayTitle;
  final rotationStatusLabel = rotationEnabled
      ? l10n.trayRotationActive
      : l10n.trayRotationPaused;

  void addSeparator() {
    if (items.isNotEmpty && items.last['kind'] != 'separator') {
      items.add({'kind': 'separator'});
    }
  }

  items.add({
    'kind': 'item',
    'id': 'open_window',
    'label': l10n.trayOpenStill,
    'icon': 'open',
    'enabled': true,
    'default': true,
  });
  addSeparator();

  var inSubmenuGroup = false;

  void appendSection(String sectionKey) {
    switch (sectionKey) {
      case 'currentWallpaper':
        if (!preferences.showCurrentWallpaper) return;
        addSeparator();
        items.add({
          'kind': 'header',
          'id': 'current_wallpaper',
          'label': displayTitle ?? l10n.trayNoWallpaperSelected,
          'icon': 'wallpaper',
          'enabled': false,
        });
        items.add({
          'kind': 'header',
          'id': 'rotation_status',
          'label': rotationStatusLabel,
          'icon': rotationEnabled ? 'status_active' : 'status_paused',
          'active': rotationEnabled,
          'enabled': false,
        });
        addSeparator();
        inSubmenuGroup = false;
      case 'nextWallpaper':
        if (!preferences.showNextWallpaper) return;
        inSubmenuGroup = false;
        items.add({
          'kind': 'item',
          'id': 'next_wallpaper',
          'label': l10n.trayNextWallpaper,
          'icon': 'next',
          'enabled': true,
        });
      case 'playback':
        if (!preferences.showPlayback) return;
        inSubmenuGroup = false;
        items.add({
          'kind': 'item',
          'id': 'toggle_playback',
          'label': rotationEnabled
              ? l10n.trayPauseRotation
              : l10n.trayResumeRotation,
          'icon': rotationEnabled ? 'pause' : 'play',
          'active': rotationEnabled,
          'enabled': true,
          'checked': false,
        });
      case 'favorite':
        if (!preferences.showFavorite) return;
        inSubmenuGroup = false;
        items.add({
          'kind': 'item',
          'id': 'favorite_current',
          'label': isFavorited
              ? l10n.trayRemoveFavorite
              : l10n.trayFavoriteCurrent,
          'icon': isFavorited ? 'star_filled' : 'star_outline',
          'active': isFavorited,
          'enabled': activeWallpaper != null,
          'checked': false,
        });
      case 'openSource':
        if (!preferences.showOpenSource) return;
        inSubmenuGroup = false;
        items.add({
          'kind': 'item',
          'id': 'open_source',
          'label': l10n.goToSource,
          'icon': 'source_link',
          'enabled': hasOpenableSourceUri(activeWallpaper),
        });
      case 'widgets':
        if (!preferences.showWidgets || widgets.isEmpty) return;
        if (!inSubmenuGroup) {
          addSeparator();
          inSubmenuGroup = true;
        }
        items.add({
          'kind': 'submenu',
          'id': 'widgets',
          'label': l10n.trayWidgetsSubmenu,
          'icon': 'widgets',
          'enabled': true,
          'items': [
            for (final widget in widgets)
              {
                'kind': 'item',
                'id': 'widget:${widget.id}',
                'label': widget.name.trim().isNotEmpty
                    ? widget.name
                    : widget.pluginId,
                'enabled': true,
                'checked': widget.enabled,
              },
          ],
        });
      case 'plugins':
        if (!preferences.showPlugins || pluginActions.isEmpty) return;
        if (!inSubmenuGroup) {
          addSeparator();
          inSubmenuGroup = true;
        }
        items.add({
          'kind': 'submenu',
          'id': 'plugins',
          'label': l10n.trayPluginsSubmenu,
          'icon': 'plugins',
          'enabled': true,
          'items': [
            for (final route in pluginActions)
              {
                'kind': 'item',
                'id': 'plugin:${route.key}',
                'label': route.label(l10n.localeName),
                'enabled': true,
              },
          ],
        });
      case 'quickNavigation':
        if (!preferences.showQuickNavigation) return;
        if (!inSubmenuGroup) {
          addSeparator();
          inSubmenuGroup = true;
        }
        items.add({
          'kind': 'submenu',
          'id': 'quick_nav',
          'label': l10n.trayQuickNavigationSubmenu,
          'icon': 'navigation',
          'enabled': true,
          'items': [
            {
              'kind': 'item',
              'id': 'nav:library',
              'label': l10n.navLibrary,
              'enabled': true,
            },
            {
              'kind': 'item',
              'id': 'nav:favorites',
              'label': l10n.navFavorites,
              'enabled': true,
            },
            {
              'kind': 'item',
              'id': 'nav:settings',
              'label': l10n.navSettings,
              'enabled': true,
            },
          ],
        });
    }
  }

  for (final key in preferences.itemOrder) {
    appendSection(key);
  }

  addSeparator();
  items.add({
    'kind': 'item',
    'id': 'quit',
    'label': l10n.trayQuit,
    'icon': 'quit',
    'enabled': true,
  });
  return items;
}

List<WidgetInstance> trayWidgetInstances(WidgetsWorkspaceController? widgets) {
  if (widgets == null) return const [];
  return widgets.instances
      .where((instance) => widgets.isPluginEnabled(instance.pluginId))
      .toList(growable: false);
}
