import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/app_state_models.dart';
import '../../../models/image_processor.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../platform/wallpaper_platform.dart';
import '../../../services/image_processing_service.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/pages/page_labels.dart';
import '../../../widgets/still_brand.dart';
import '../../../widgets/wallpaper_image.dart';
import '../displays.dart';
import '../drivers.dart';
import 'display_image_defaults.dart';
import 'platform_drivers_panel.dart';

class WallpaperDisplaysPage extends StatelessWidget {
  const WallpaperDisplaysPage({
    super.key,
    required this.displays,
    required this.drivers,
    required this.processing,
    required this.processingChanges,
    required this.onSetDefaultProcessing,
    required this.wallpaperForDisplay,
    required this.onChooseWallpaper,
    required this.fallbackAsset,
    this.extensions = const [],
    this.enabled = true,
  });
  final WallpaperDisplays displays;
  final WallpaperDrivers drivers;
  final ImageProcessingService processing;
  final Listenable processingChanges;
  final Future<void> Function(ImageProcessingChoice choice, String displayId)
  onSetDefaultProcessing;
  final WallpaperAsset? Function(String displayId) wallpaperForDisplay;
  final ValueChanged<String> onChooseWallpaper;
  final WallpaperAsset? Function() fallbackAsset;
  final List<WidgetBuilder> extensions;
  final bool enabled;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([displays, drivers, processingChanges]),
    builder: (context, _) {
      final view = displays.view;
      final ready =
          enabled &&
          !drivers.view.busy &&
          (view.capabilities?.desktop ?? false);
      return PageFrame(
        pageKey: 'page-displays',
        title: context.l10n.navDisplays,
        description: context.l10n.displaysDescription,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (view.displays.isEmpty) ...[
              EmptyPageState(
                icon: Icons.monitor_outlined,
                title: context.l10n.navDisplays,
                message: context.l10n.displaysDescription,
              ),
              const SizedBox(height: 24),
            ],
            if (view.displays.isNotEmpty) ...[
              LayoutBuilder(
                builder: (context, bounds) {
                  final columns = bounds.maxWidth < 760 ? 1 : 2;
                  final width =
                      (bounds.maxWidth - (columns - 1) * 20) / columns;
                  return Wrap(
                    spacing: 20,
                    runSpacing: 20,
                    children: [
                      for (final descriptor in view.displays)
                        SizedBox(
                          width: width,
                          child: _DisplayCard(
                            descriptor: descriptor,
                            asset: wallpaperForDisplay(descriptor.id),
                            enabled: ready,
                            fit: displays.fitForIndex(
                              displays.indexForId(descriptor.id),
                            ),
                            processingChoiceId: processing
                                .choiceFor(descriptor.id)
                                ?.id,
                            availableFits: view.availableFits,
                            processingControl: processing.options.isEmpty
                                ? null
                                : DisplayImageDefaultField(
                                    key: ValueKey((
                                      'display-image-default',
                                      descriptor.id,
                                      processing.choiceFor(descriptor.id)?.key,
                                    )),
                                    processing: processing,
                                    displayId: descriptor.id,
                                    enabled: ready,
                                    onSave: onSetDefaultProcessing,
                                  ),
                            onFitChanged: (fit) => displays.setFit(
                              displays.indexForId(descriptor.id),
                              fit,
                            ),
                            onChoose: () {
                              displays.selectTargetId(descriptor.id);
                              onChooseWallpaper(descriptor.id);
                            },
                          ),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 32),
            ],
            PlatformDriversPanel(
              displays: displays,
              drivers: drivers,
              fallbackAsset: fallbackAsset,
              enabled: enabled,
            ),
            for (final extension in extensions) extension(context),
          ],
        ),
      );
    },
  );
}

class _DisplayCard extends StatelessWidget {
  const _DisplayCard({
    required this.descriptor,
    required this.asset,
    required this.enabled,
    required this.fit,
    required this.availableFits,
    required this.onFitChanged,
    required this.onChoose,
    this.processingChoiceId,
    this.processingControl,
  });
  final DisplayDescriptor descriptor;
  final WallpaperAsset? asset;
  final bool enabled;
  final WallpaperFit fit;
  final List<WallpaperFit> availableFits;
  final ValueChanged<WallpaperFit> onFitChanged;
  final VoidCallback onChoose;
  final String? processingChoiceId;
  final Widget? processingControl;

  BoxFit get _previewBoxFit {
    if (processingChoiceId != null) {
      return switch (processingChoiceId) {
        'fit' || 'blur' => BoxFit.contain,
        'stretch' => BoxFit.fill,
        'original' => BoxFit.none,
        _ => BoxFit.cover,
      };
    }
    return switch (fit) {
      WallpaperFit.contain => BoxFit.contain,
      WallpaperFit.center => BoxFit.none,
      WallpaperFit.cover => BoxFit.cover,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final width = descriptor.width, height = descriptor.height;
    final knownSize =
        width != null && height != null && width > 0 && height > 0;
    final resolution = !knownSize
        ? l10n.displaySizeManaged
        : '$width × $height'
              '${descriptor.isPrimary ? ' · ${l10n.primaryDisplay}' : ''}'
              '${descriptor.scale == 1 ? '' : ' · ${l10n.displayScale(descriptor.scale.toString())}'}';
    return TonalSection(
      key: ValueKey('display-card-${descriptor.id}'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: knownSize ? (width / height).clamp(0.85, 2.4) : 16 / 9,
            child: asset == null
                ? ColoredBox(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                    child: const Center(
                      child: StillWordmark(width: 100, height: 58),
                    ),
                  )
                : ColoredBox(
                    color: const Color(0xFF101418),
                    child: WallpaperImage(
                      path: asset!.thumbnailPath ?? asset!.assetPath,
                      fallbackPath: asset!.assetPath,
                      cacheWidth: 640,
                      revision: asset!.id,
                      fit: _previewBoxFit,
                    ),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  descriptor.name,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 2),
                Text(resolution),
                const SizedBox(height: 16),
                processingControl ??
                    DropdownButtonFormField<WallpaperFit>(
                      key: ValueKey(('display-fit', descriptor.id, fit)),
                      initialValue: availableFits.contains(fit) ? fit : null,
                      decoration: InputDecoration(labelText: l10n.fitMode),
                      isExpanded: true,
                      borderRadius: BorderRadius.zero,
                      elevation: 0,
                      items: [
                        for (final option in availableFits)
                          DropdownMenuItem(
                            value: option,
                            child: Text(wallpaperFitLabel(l10n, option)),
                          ),
                      ],
                      onChanged: enabled && availableFits.isNotEmpty
                          ? (value) {
                              if (value != null) onFitChanged(value);
                            }
                          : null,
                    ),
                const SizedBox(height: 12),
                TextButton.icon(
                  key: ValueKey('choose-wallpaper-${descriptor.id}'),
                  onPressed: enabled ? onChoose : null,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: Text(
                    asset == null ? l10n.selectWallpaper : l10n.changeWallpaper,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
