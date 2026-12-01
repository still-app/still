import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../widgets/wallpaper_image.dart';
import '../controller.dart';

int dockImagePixelWidth(
  BuildContext context,
  WallpaperAsset asset,
  Size area,
  BoxFit fit,
) {
  final heightBasedWidth = area.height * asset.aspectRatio;
  final renderedWidth = fit == BoxFit.contain
      ? (area.width < heightBasedWidth ? area.width : heightBasedWidth)
      : (area.width > heightBasedWidth ? area.width : heightBasedWidth);
  final pixels =
      (renderedWidth * MediaQuery.devicePixelRatioOf(context) / 128).ceil() *
      128;
  return pixels.clamp(1, asset.width);
}

/// Full-bleed blurred background image behind the Dock content. Keeps a single
/// mounted [WallpaperImage] so stepping between wallpapers swaps providers in
/// place with zero widget unmount/remount churn.
class DockBackgroundBackdrop extends StatelessWidget {
  const DockBackgroundBackdrop({super.key, required this.controller});

  final LibraryWorkspaceController controller;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => ValueListenableBuilder<String?>(
      valueListenable: controller.selectedIdListenable,
      builder: (context, _, _) {
        final asset = controller.view.selected;
        if (asset == null) return const SizedBox.shrink();
        return Stack(
          fit: StackFit.expand,
          children: [
            ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: WallpaperImage(
                path: asset.assetPath,
                revision: asset.id,
                fit: BoxFit.cover,
                cacheWidth: dockImagePixelWidth(
                  context,
                  asset,
                  constraints.biggest,
                  BoxFit.cover,
                ),
              ),
            ),
            IgnorePointer(
              child: SizedBox.expand(
                key: ValueKey(('dock-image-background', asset.id)),
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// Foreground wallpaper stage inside the Dock with static close/hide buttons
/// and an isolated favorite toggle that only rebuilds on favorite state flips.
class DockImageStage extends StatelessWidget {
  const DockImageStage({super.key, required this.controller});

  final LibraryWorkspaceController controller;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      ColoredBox(
        color: const Color(0xFF20252A).withValues(alpha: .46),
        child: const SizedBox.expand(),
      ),
      LayoutBuilder(
        builder: (context, bounds) => ValueListenableBuilder<String?>(
          valueListenable: controller.selectedIdListenable,
          builder: (context, _, _) {
            final asset = controller.view.selected;
            if (asset == null) return const SizedBox.shrink();
            return Stack(
              fit: StackFit.expand,
              children: [
                WallpaperImage(
                  path: asset.assetPath,
                  revision: asset.id,
                  fit: BoxFit.contain,
                  cacheWidth: dockImagePixelWidth(
                    context,
                    asset,
                    bounds.biggest,
                    BoxFit.contain,
                  ),
                ),
                IgnorePointer(
                  child: SizedBox.expand(
                    key: ValueKey(('dock-original-image', asset.id)),
                  ),
                ),
              ],
            );
          },
        ),
      ),
      PositionedDirectional(
        start: 8,
        top: 8,
        child: ColoredBox(
          color: const Color(0xFF20252A).withValues(alpha: .64),
          child: IconButton(
            key: const ValueKey('clear-wallpaper-selection'),
            tooltip: context.l10n.cancelSelection,
            onPressed: () => controller.select(null),
            style: IconButton.styleFrom(
              minimumSize: const Size(40, 40),
              maximumSize: const Size(40, 40),
              padding: const EdgeInsets.all(8),
            ),
            icon: const Icon(Icons.close, size: 20),
          ),
        ),
      ),
      PositionedDirectional(
        end: 8,
        top: 8,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ColoredBox(
              color: const Color(0xFF20252A).withValues(alpha: .64),
              child: ValueListenableBuilder<bool>(
                valueListenable: controller.selectedFavoriteListenable,
                builder: (context, favorite, _) => IconButton(
                  key: const ValueKey('dock-favorite-button'),
                  tooltip: favorite
                      ? context.l10n.removeFavorite
                      : context.l10n.favorite,
                  onPressed: () {
                    final id = controller.view.selected?.id;
                    if (id != null) controller.toggleFavorite(id);
                  },
                  style: IconButton.styleFrom(
                    minimumSize: const Size(40, 40),
                    maximumSize: const Size(40, 40),
                    padding: const EdgeInsets.all(8),
                  ),
                  icon: Icon(
                    favorite ? Icons.favorite : Icons.favorite_border,
                    size: 20,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            ColoredBox(
              color: const Color(0xFF20252A).withValues(alpha: .64),
              child: IconButton(
                key: const ValueKey('hide-wallpaper-button'),
                tooltip: context.l10n.hideWallpaper,
                onPressed: () => _hideCurrent(context),
                style: IconButton.styleFrom(
                  minimumSize: const Size(40, 40),
                  maximumSize: const Size(40, 40),
                  padding: const EdgeInsets.all(8),
                ),
                icon: const Icon(Icons.visibility_off_outlined, size: 20),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  void _hideCurrent(BuildContext context) {
    final hidden = controller.view.selected;
    if (hidden == null) return;
    final hadMultiple = controller.view.visible.length > 1;
    if (hadMultiple) controller.stepSelection(1);
    controller.banAsset(hidden.id);
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('${context.l10n.hideWallpaper}: ${hidden.title}'),
          action: SnackBarAction(
            label: context.l10n.undoAction,
            onPressed: () => controller.unbanAsset(hidden.id),
          ),
        ),
      );
  }
}
