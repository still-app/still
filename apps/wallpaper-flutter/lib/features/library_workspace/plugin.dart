import 'package:material_ui/material_ui.dart';

import '../../capabilities/image_preview.dart';
import '../../capabilities/wallpaper_actions.dart';
import '../../models/plugin_ui.dart';
import '../../plugins/plugin_contributions.dart';
import '../../widgets/wallpaper_image.dart';
import 'controller.dart';
import 'presentation/slots.dart';
import 'views/library_toolbar.dart';
import 'views/library_workspace_page.dart';

/// The compiled library module contributes its own destinations and surfaces.
/// Its controller owns the catalog and lifecycle; the window receives no
/// library collections, navigation cases or loading policy.
final class LibraryWorkspacePlugin extends ChangeNotifier
    implements PluginContributionProvider {
  LibraryWorkspacePlugin({
    required this.controller,
    required this.actions,
    required this.preview,
    this.slots = const LibraryPresentationSlots(),
  });

  static const id = 'org.still.core.library';
  final LibraryWorkspaceController controller;
  final WallpaperActions actions;
  final ImagePreviewCapability preview;
  final LibraryPresentationSlots slots;

  @override
  String get ownerId => id;

  PluginUiRoute route(LibraryView view) => PluginUiRoute(
    pluginId: ownerId,
    pageId: view.name,
    title: switch (view) {
      LibraryView.home => const {
        'en': 'Home',
        'zh': '首页',
        'zh-Hant': '首頁',
        'ja': 'ホーム',
        'ko': '홈',
        'de': 'Startseite',
        'fr': 'Accueil',
        'es': 'Inicio',
        'pt': 'Início',
        'it': 'Home',
        'ru': 'Главная',
        'ar': 'الرئيسية',
      },
      LibraryView.saved => const {
        'en': 'Local library',
        'zh': '本地图库',
        'zh-Hant': '本機圖庫',
        'ja': 'ローカルライブラリ',
        'ko': '로컬 라이브러리',
        'de': 'Lokale Bibliothek',
        'fr': 'Bibliothèque locale',
        'es': 'Biblioteca local',
        'pt': 'Biblioteca local',
        'it': 'Libreria locale',
        'ru': 'Локальная библиотека',
        'ar': 'المكتبة المحلية',
      },
      LibraryView.favorites => const {
        'en': 'Favorites',
        'zh': '收藏',
        'zh-Hant': '收藏',
        'ja': 'お気に入り',
        'ko': '즐겨찾기',
        'de': 'Favoriten',
        'fr': 'Favoris',
        'es': 'Favoritos',
        'pt': 'Favoritos',
        'it': 'Preferiti',
        'ru': 'Избранное',
        'ar': 'المفضلة',
      },
    },
    icon: switch (view) {
      LibraryView.home => 'gallery',
      LibraryView.saved => 'local_library',
      LibraryView.favorites => 'favorite',
    },
    placement: 'navigation',
  );

  @override
  Iterable<PluginPageContribution> get pages => [
    for (final view in LibraryView.values)
      PluginPageContribution(
        route: route(view),
        order: view.index,
        defaultDestination: view == LibraryView.home,
        onActivate: () => controller.setView(view),
        backdrop: (_) => _LibraryBackdrop(controller: controller),
        toolbar: (_) =>
            LibraryWorkspaceToolbar(controller: controller, slots: slots),
        body: (_) => LibraryWorkspacePage(
          controller: controller,
          actions: actions,
          preview: preview,
          slots: slots,
        ),
      ),
  ];
}

class _LibraryBackdrop extends StatelessWidget {
  const _LibraryBackdrop({required this.controller});
  final LibraryWorkspaceController controller;
  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ValueListenableBuilder<AmbientBackdropRecord?>(
      valueListenable: controller.ambientAssetListenable,
      builder: (context, ambient, _) => ambient == null
          ? const SizedBox.shrink()
          : Opacity(
              opacity: isDark ? 0.55 : 0.28,
              child: WallpaperImage(
                path: ambient.path,
                revision: ambient.id,
                cacheWidth: 640,
                fit: BoxFit.cover,
              ),
            ),
    );
  }
}
