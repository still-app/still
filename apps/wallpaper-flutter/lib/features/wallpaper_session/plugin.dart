import 'package:material_ui/material_ui.dart';

import '../../models/app_state_models.dart';
import '../../models/plugin_ui.dart';
import '../../models/wallpaper_asset.dart';
import '../../plugins/plugin_contributions.dart';
import 'controller.dart';
import 'views/displays_page.dart';
import 'views/history_page.dart';

/// The wallpaper domain declares its own daily-use surfaces. The window does
/// not choose pages, inspect transactions or own driver/display configuration.
final class WallpaperSessionPlugin extends ChangeNotifier
    implements PluginContributionProvider {
  WallpaperSessionPlugin({
    required this.session,
    required this.assetLookup,
    this.resolveEntryAsset,
    required this.fallbackAsset,
    required this.showAsset,
    required this.chooseWallpaper,
    this.isFavorite,
    this.onToggleFavorite,
    this.favoritesListenable,
    this.historyExtensions,
    this.displayExtensions = const [],
  });
  static const id = 'org.still.core.wallpaper';
  final WallpaperSession session;
  final WallpaperAsset? Function(String) assetLookup;
  final WallpaperAsset? Function(WallpaperHistoryEntry)? resolveEntryAsset;
  final WallpaperAsset? Function() fallbackAsset;
  final void Function(String) showAsset, chooseWallpaper;
  final bool Function(String)? isFavorite;
  final void Function(String)? onToggleFavorite;
  final Listenable? favoritesListenable;
  final WidgetBuilder? historyExtensions;
  final List<WidgetBuilder> displayExtensions;
  @override
  String get ownerId => id;

  PluginUiRoute get historyRoute => const PluginUiRoute(
    pluginId: id,
    pageId: 'history',
    icon: 'history',
    title: {
      'en': 'History',
      'zh': '历史',
      'zh-Hant': '歷史記錄',
      'ja': '履歴',
      'ko': '기록',
      'de': 'Verlauf',
      'fr': 'Historique',
      'es': 'Historial',
      'pt': 'Histórico',
      'it': 'Cronologia',
      'ru': 'История',
      'ar': 'السجل',
    },
    placement: 'navigation',
  );
  PluginUiRoute get displaysRoute => const PluginUiRoute(
    pluginId: id,
    pageId: 'displays',
    icon: 'displays',
    title: {
      'en': 'Displays',
      'zh': '显示器',
      'zh-Hant': '顯示器',
      'ja': 'ディスプレイ',
      'ko': '디스플레이',
      'de': 'Bildschirme',
      'fr': 'Écrans',
      'es': 'Pantallas',
      'pt': 'Monitores',
      'it': 'Schermi',
      'ru': 'Экраны',
      'ar': 'الشاشات',
    },
    placement: 'navigation',
  );

  @override
  Iterable<PluginPageContribution> get pages => [
    PluginPageContribution(
      route: historyRoute,
      order: 3,
      body: (_) => WallpaperHistoryPage(
        history: session.history,
        actions: session,
        retry: session.retryAccounting,
        clear: session.clearHistory,
        assetLookup: assetLookup,
        resolveEntryAsset: resolveEntryAsset,
        showAsset: showAsset,
        isFavorite: isFavorite,
        onToggleFavorite: onToggleFavorite,
        favoritesListenable: favoritesListenable,
        extensions: historyExtensions,
      ),
    ),
    PluginPageContribution(
      route: displaysRoute,
      order: 5,
      body: (_) => WallpaperDisplaysPage(
        displays: session.displays,
        drivers: session.drivers,
        processing: session.processing,
        processingChanges: session.preview,
        onSetDefaultProcessing: session.setDefaultProcessing,
        wallpaperForDisplay: (id) =>
            assetLookup(session.displays.data.stableBindings[id] ?? ''),
        onChooseWallpaper: chooseWallpaper,
        fallbackAsset: fallbackAsset,
        extensions: displayExtensions,
      ),
    ),
  ];
}
