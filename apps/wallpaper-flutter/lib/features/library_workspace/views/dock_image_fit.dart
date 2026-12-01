import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../capabilities/image_preview.dart';
import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../widgets/wallpaper_image.dart';

class DockImageFitPanel extends StatelessWidget {
  const DockImageFitPanel({
    super.key,
    required this.preview,
    required this.asset,
  });
  final ImagePreviewCapability preview;
  final WallpaperAsset asset;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: preview,
    builder: (context, _) {
      final state = preview.view;
      final language = Localizations.localeOf(context).toLanguageTag();
      final isEnhancedChoice = state.choice?.usesEnhancement == true;
      final controls = ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  context.l10n.imageFitCurrentHint,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (isEnhancedChoice)
                  Container(
                    key: const ValueKey('dock-image-fit-backend-pill'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest,
                      border: Border.all(
                        color: Theme.of(context).colorScheme.outlineVariant,
                      ),
                    ),
                    child: Text(
                      state.choice!.label(language),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
              ],
            ),
          ),
          if (state.hasOverride)
            TextButton(
              key: const ValueKey('reset-image-fit-preview'),
              onPressed: state.canSelect ? preview.resetChoice : null,
              child: Text(context.l10n.useDisplayDefaults),
            ),
          for (final option in state.options)
            ListTile(
              key: ValueKey('image-fit-${option.key}'),
              selected: option.key == state.choice?.key,
              leading: Icon(
                option.key == state.choice?.key ? Icons.check : Icons.crop_free,
                size: 20,
              ),
              title: Text(option.label(language), maxLines: 2, softWrap: true),
              subtitle: Text(
                option.description(language),
                maxLines: 3,
                softWrap: true,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: state.canSelect
                  ? () => preview.selectChoice(option)
                  : null,
            ),
        ],
      );
      final image = _ImageFitPreview(
        key: ValueKey((
          asset.id,
          state.choice?.key,
          state.target?.id,
          state.configurationRevision,
        )),
        preview: preview,
        asset: asset,
      );
      return LayoutBuilder(
        builder: (context, bounds) {
          if (bounds.maxWidth < 480) {
            return Column(
              children: [
                if (bounds.maxHeight >= 180)
                  SizedBox(
                    height: 100,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: image,
                    ),
                  ),
                Expanded(child: controls),
              ],
            );
          }
          return Row(
            children: [
              Expanded(
                flex: 5,
                child: Padding(padding: const EdgeInsets.all(20), child: image),
              ),
              Expanded(flex: 6, child: controls),
            ],
          );
        },
      );
    },
  );
}

class _ImageFitPreview extends StatefulWidget {
  const _ImageFitPreview({
    super.key,
    required this.preview,
    required this.asset,
  });
  final ImagePreviewCapability preview;
  final WallpaperAsset asset;
  @override
  State<_ImageFitPreview> createState() => _ImageFitPreviewState();
}

class _ImageFitPreviewState extends State<_ImageFitPreview> {
  bool _original = false;
  late Future<String?> _image = _render();
  Future<String?> _render() async {
    final state = widget.preview.view;
    final target = state.target;
    if (target == null) return null;
    return widget.preview.render(
      widget.asset,
      target: target,
      choice: state.hasOverride ? state.choice : null,
    );
  }

  void _retry() {
    setState(() {
      _image = _render();
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _image,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  snapshot.error.toString(),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const ValueKey('retry-image-fit-preview'),
                  onPressed: _retry,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: Text(context.l10n.bootstrapRetry),
                ),
              ],
            ),
          ),
        );
      }
      if (snapshot.connectionState != ConnectionState.done) {
        return ListenableBuilder(
          listenable: widget.preview,
          builder: (context, _) {
            final task = widget.preview.view;
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                    value: task.progress?.clamp(0.0, 1.0),
                  ),
                ),
                const SizedBox(width: 8),
                if (task.taskLabel case final label?)
                  Expanded(
                    child: Text(
                      label,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                if (task.canCancel)
                  TextButton(
                    onPressed: () => unawaited(widget.preview.cancel()),
                    child: Text(context.l10n.cancel),
                  ),
              ],
            );
          },
        );
      }
      final path = snapshot.data;
      if (path == null)
        return Center(child: Text(context.l10n.imageFitUnavailable));
      return LayoutBuilder(
        builder: (context, bounds) {
          final image = WallpaperImage(
            path: _original ? widget.asset.assetPath : path,
            revision: _original ? widget.asset.contentHash : path,
            fit: BoxFit.contain,
          );
          if (bounds.maxHeight < 170) {
            return Stack(
              fit: StackFit.expand,
              children: [
                image,
                Align(
                  alignment: Alignment.topRight,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: .6),
                      foregroundColor: Colors.white,
                      minimumSize: const Size(40, 32),
                    ),
                    onPressed: () => setState(() => _original = !_original),
                    child: Text(
                      _original
                          ? context.l10n.enhanceResult
                          : context.l10n.enhanceOriginal,
                    ),
                  ),
                ),
              ],
            );
          }
          return Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Expanded(child: image),
              const SizedBox(height: 12),
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(
                    value: true,
                    label: Text(context.l10n.enhanceOriginal),
                  ),
                  ButtonSegment(
                    value: false,
                    label: Text(context.l10n.enhanceResult),
                  ),
                ],
                selected: {_original},
                onSelectionChanged: (value) =>
                    setState(() => _original = value.single),
              ),
              const SizedBox(height: 12),
              Text(
                context.l10n.imageFitPreviewDisplay(
                  widget.preview.view.target?.name ?? '',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          );
        },
      );
    },
  );
}
