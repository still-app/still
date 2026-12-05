import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../capabilities/image_preview.dart';
import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/wallpaper_image.dart';
import '../controller.dart';
import 'dock_reading_pane.dart';

int dockImagePixelWidth(
  BuildContext context,
  WallpaperAsset asset,
  Size area,
  BoxFit fit,
) {
  final safeAssetWidth = asset.width > 0 ? asset.width : 1920;
  final aspect = asset.width > 0 && asset.height > 0
      ? asset.aspectRatio
      : 16 / 9;
  final heightBasedWidth = area.height * aspect;
  final renderedWidth = fit == BoxFit.contain
      ? (area.width < heightBasedWidth ? area.width : heightBasedWidth)
      : (area.width > heightBasedWidth ? area.width : heightBasedWidth);
  final pixels =
      (renderedWidth * MediaQuery.devicePixelRatioOf(context) / 128).ceil() *
      128;
  final floorWidth = math.min(768, safeAssetWidth);
  final ceilingWidth = math.min(1600, safeAssetWidth);
  return pixels.clamp(floorWidth, math.max(floorWidth, ceilingWidth));
}

/// Full-bleed blurred background image behind the Dock content. Keeps a single
/// mounted [WallpaperImage] so stepping between wallpapers swaps providers in
/// place with zero widget unmount/remount churn.
class DockBackgroundBackdrop extends StatelessWidget {
  const DockBackgroundBackdrop({super.key, required this.controller});

  final LibraryWorkspaceController controller;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String?>(
    valueListenable: controller.selectedIdListenable,
    builder: (context, _, _) {
      final asset = controller.view.selected;
      if (asset == null) return const SizedBox.shrink();
      return Stack(
        fit: StackFit.expand,
        children: [
          ClipRect(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: 12,
                sigmaY: 12,
                tileMode: TileMode.clamp,
              ),
              child: WallpaperImage(
                path: asset.thumbnailPath ?? asset.assetPath,
                fallbackPath: asset.assetPath,
                revision: asset.id,
                fit: BoxFit.cover,
                cacheWidth: 160,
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
  );
}

/// Foreground wallpaper stage inside the Dock with static close/hide buttons,
/// instant fit-mode visual framing, and an isolated favorite toggle.
class DockImageStage extends StatelessWidget {
  const DockImageStage({
    super.key,
    required this.controller,
    required this.preview,
    required this.panelListenable,
  });

  final LibraryWorkspaceController controller;
  final ImagePreviewCapability preview;
  final ValueListenable<DockPanel?> panelListenable;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      ColoredBox(
        color: const Color(0xFF20252A).withValues(alpha: .46),
        child: const SizedBox.expand(),
      ),
      LayoutBuilder(
        builder: (context, bounds) => ListenableBuilder(
          listenable: Listenable.merge([
            controller.selectedAssetListenable,
            preview,
            panelListenable,
          ]),
          builder: (context, _) {
            final asset =
                controller.selectedAssetListenable.value ??
                controller.view.selected;
            if (asset == null) return const SizedBox.shrink();
            final previewState = preview.view;
            final showFitFrame =
                previewState.choice != null &&
                (panelListenable.value == DockPanel.imageFit ||
                    previewState.hasOverride);
            final stageChild = showFitFrame
                ? _LiveFitStageFrame(
                    asset: asset,
                    choiceId: previewState.choice!.id,
                    choiceLabel: previewState.choice!.label(
                      Localizations.localeOf(context).toLanguageTag(),
                    ),
                    targetName: previewState.target?.name,
                    displayAspectRatio:
                        (previewState.displayAspectRatio ?? (16 / 9)).clamp(
                          0.5,
                          3.2,
                        ),
                    cacheWidth: dockImagePixelWidth(
                      context,
                      asset,
                      bounds.biggest,
                      BoxFit.cover,
                    ),
                  )
                : WallpaperImage(
                    path: asset.assetPath,
                    revision: asset.id,
                    fit: BoxFit.contain,
                    cacheWidth: dockImagePixelWidth(
                      context,
                      asset,
                      bounds.biggest,
                      BoxFit.contain,
                    ),
                  );
            return Stack(
              fit: StackFit.expand,
              children: [
                stageChild,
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

class _LiveFitStageFrame extends StatelessWidget {
  const _LiveFitStageFrame({
    required this.asset,
    required this.choiceId,
    required this.choiceLabel,
    required this.targetName,
    required this.displayAspectRatio,
    required this.cacheWidth,
  });

  final WallpaperAsset asset;
  final String choiceId;
  final String choiceLabel;
  final String? targetName;
  final double displayAspectRatio;
  final int cacheWidth;

  @override
  Widget build(BuildContext context) {
    final fit = switch (choiceId) {
      'fit' || 'blur' => BoxFit.contain,
      'stretch' => BoxFit.fill,
      'original' => BoxFit.none,
      _ => BoxFit.cover,
    };
    final hairline = StillMetrics.hairline(context);
    final badgeText = targetName != null && targetName!.trim().isNotEmpty
        ? '$targetName · $choiceLabel'
        : choiceLabel;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 54, 16, 16),
      child: Center(
        child: AspectRatio(
          aspectRatio: displayAspectRatio,
          child: Container(
            key: ValueKey(('dock-fit-stage-frame', choiceId)),
            clipBehavior: Clip.hardEdge,
            decoration: BoxDecoration(
              color: const Color(0xFF101418),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.28),
                width: hairline,
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (choiceId == 'blur')
                  ClipRect(
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(
                        sigmaX: 10,
                        sigmaY: 10,
                        tileMode: TileMode.clamp,
                      ),
                      child: WallpaperImage(
                        path: asset.thumbnailPath ?? asset.assetPath,
                        fallbackPath: asset.assetPath,
                        revision: asset.id,
                        fit: BoxFit.cover,
                        cacheWidth: 160,
                      ),
                    ),
                  ),
                WallpaperImage(
                  path: asset.assetPath,
                  revision: asset.id,
                  fit: fit,
                  cacheWidth: cacheWidth,
                ),
                PositionedDirectional(
                  start: 8,
                  bottom: 8,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      color: const Color(0xFF101418).withValues(alpha: 0.78),
                      child: Text(
                        badgeText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
