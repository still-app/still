import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../capabilities/image_preview.dart';
import '../../../capabilities/wallpaper_actions.dart';
import '../../../l10n/l10n.dart';
import '../../../models/image_processor.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/wallpaper_image.dart';
import 'dock_action_error.dart';

class DockImageFitPanel extends StatelessWidget {
  const DockImageFitPanel({
    super.key,
    required this.preview,
    required this.asset,
    this.actions,
    this.onClose,
  });
  final ImagePreviewCapability preview;
  final WallpaperAsset asset;
  final WallpaperActions? actions;
  final VoidCallback? onClose;

  static IconData _iconForOption(ImageProcessingChoice option) {
    if (option.usesEnhancement) return Icons.auto_awesome_outlined;
    return switch (option.id) {
      'blur' => Icons.blur_on,
      'fill' => Icons.crop_outlined,
      'fit' => Icons.fit_screen_outlined,
      'stretch' => Icons.aspect_ratio_outlined,
      'original' => Icons.center_focus_strong_outlined,
      _ => Icons.tune,
    };
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: preview,
    builder: (context, _) {
      final state = preview.view;
      final theme = Theme.of(context);
      final language = Localizations.localeOf(context).toLanguageTag();
      final isEnhancedChoice = state.choice?.usesEnhancement == true;
      final hairline = StillMetrics.hairline(context);
      final controls = ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        children: [
          for (final option in state.options)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: ValueKey('image-fit-${option.key}'),
                  onTap: state.canSelect
                      ? () => preview.selectChoice(option)
                      : null,
                  child: Ink(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: option.key == state.choice?.key
                          ? Colors.white.withValues(alpha: 0.14)
                          : Colors.white.withValues(alpha: 0.04),
                      border: Border.all(
                        color: option.key == state.choice?.key
                            ? Colors.white.withValues(alpha: 0.42)
                            : Colors.white.withValues(alpha: 0.10),
                        width: hairline,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _iconForOption(option),
                          size: 18,
                          color: option.key == state.choice?.key
                              ? Colors.white
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                option.label(language),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: option.key == state.choice?.key
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                              ),
                              if (option.description(language).isNotEmpty)
                                Text(
                                  option.description(language),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall,
                                ),
                            ],
                          ),
                        ),
                        if (option.key == state.choice?.key)
                          const Padding(
                            padding: EdgeInsetsDirectional.only(start: 8),
                            child: Icon(Icons.check, size: 16),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
      final image = _ImageFitPreview(
        key: ValueKey(('fit-preview', asset.id, state.target?.id)),
        preview: preview,
        asset: asset,
        choice: state.choice,
        target: state.target,
        hasOverride: state.hasOverride,
        configurationRevision: state.configurationRevision,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
            child: Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        context.l10n.imageFit,
                        style: theme.textTheme.titleMedium,
                      ),
                      if (state.target case final target?
                          when target.name.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.08),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.16),
                              width: hairline,
                            ),
                          ),
                          child: Text(
                            context.l10n.imageFitPreviewDisplay(target.name),
                            style: theme.textTheme.labelSmall,
                          ),
                        ),
                      if (isEnhancedChoice)
                        Container(
                          key: const ValueKey('dock-image-fit-backend-pill'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                            border: Border.all(
                              color: theme.colorScheme.outlineVariant,
                            ),
                          ),
                          child: Text(
                            state.choice!.label(language),
                            style: theme.textTheme.labelSmall,
                          ),
                        ),
                    ],
                  ),
                ),
                if (onClose != null)
                  IconButton(
                    tooltip: context.l10n.cancel,
                    onPressed: onClose,
                    icon: const Icon(Icons.close, size: 18),
                  ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, bounds) {
                if (bounds.maxWidth < 480) {
                  return Column(
                    children: [
                      if (bounds.maxHeight >= 220)
                        SizedBox(
                          height: 112,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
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
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: image,
                      ),
                    ),
                    Expanded(flex: 6, child: controls),
                  ],
                );
              },
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: Colors.white.withValues(alpha: 0.10),
                  width: hairline,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  state.hasOverride
                      ? context.l10n.imageFitPreviewHint
                      : context.l10n.imageFitCurrentHint,
                  style: theme.textTheme.bodySmall,
                ),
                if (state.hasOverride) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (state.canSaveDefault && state.choice != null)
                        OutlinedButton(
                          key: const ValueKey('save-image-fit-default'),
                          onPressed: state.canSelect
                              ? () => unawaited(
                                  _saveDefaultAndReapply(
                                    context,
                                    state.choice!,
                                  ),
                                )
                              : null,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          child: Text(context.l10n.saveAsDefault),
                        ),
                      TextButton(
                        key: const ValueKey('reset-image-fit-preview'),
                        onPressed: state.canSelect
                            ? () => _resetChoiceAndReapply(context)
                            : null,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 34),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: Text(context.l10n.useDisplayDefaults),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      );
    },
  );

  Future<void> _saveDefaultAndReapply(
    BuildContext context,
    ImageProcessingChoice choice,
  ) async {
    try {
      await preview.saveAsDefault(choice);
      final desktopActions = actions;
      if (desktopActions != null &&
          desktopActions.view.canSetDesktop &&
          !desktopActions.view.applyingDesktop &&
          desktopActions.isDesktop(asset, desktopActions.view.target)) {
        await desktopActions.applyDesktop(
          asset,
          target: desktopActions.view.target,
          choice: choice,
        );
      }
    } catch (error) {
      if (!context.mounted) return;
      showWallpaperActionError(context, error);
    }
  }

  void _resetChoiceAndReapply(BuildContext context) {
    preview.resetChoice();
    final desktopActions = actions;
    if (desktopActions != null &&
        desktopActions.view.canSetDesktop &&
        !desktopActions.view.applyingDesktop &&
        desktopActions.isDesktop(asset, desktopActions.view.target)) {
      unawaited(
        desktopActions
            .applyDesktop(
              asset,
              target: desktopActions.view.target,
              choice: null,
            )
            .catchError((Object error) {
              if (!context.mounted) return;
              showWallpaperActionError(context, error);
            }),
      );
    }
  }
}

class _ImageFitPreview extends StatefulWidget {
  const _ImageFitPreview({
    super.key,
    required this.preview,
    required this.asset,
    required this.choice,
    required this.target,
    required this.hasOverride,
    required this.configurationRevision,
  });
  final ImagePreviewCapability preview;
  final WallpaperAsset asset;
  final ImageProcessingChoice? choice;
  final WallpaperTarget? target;
  final bool hasOverride;
  final int configurationRevision;
  @override
  State<_ImageFitPreview> createState() => _ImageFitPreviewState();
}

class _ImageFitPreviewState extends State<_ImageFitPreview> {
  bool _original = false;
  bool _rendering = false;
  String? _renderedPath;
  Object? _error;
  int _generation = 0;

  Timer? _renderTimer;

  @override
  void initState() {
    super.initState();
    _rendering = widget.target != null;
    _scheduleRender(immediate: true);
  }

  @override
  void didUpdateWidget(_ImageFitPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id ||
        oldWidget.choice?.key != widget.choice?.key ||
        oldWidget.target?.id != widget.target?.id ||
        oldWidget.configurationRevision != widget.configurationRevision) {
      _scheduleRender();
    }
  }

  @override
  void dispose() {
    _renderTimer?.cancel();
    _renderTimer = null;
    super.dispose();
  }

  void _scheduleRender({bool immediate = false}) {
    _renderTimer?.cancel();
    if (immediate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startRender();
      });
      return;
    }
    _renderTimer = Timer(const Duration(milliseconds: 80), () {
      _renderTimer = null;
      if (mounted) _startRender();
    });
  }

  void _startRender() {
    final token = ++_generation;
    final target = widget.target;
    if (target == null) {
      setState(() {
        _rendering = false;
        _renderedPath = null;
        _error = null;
      });
      return;
    }
    setState(() {
      _rendering = true;
      _error = null;
    });
    unawaited(
      widget.preview
          .render(
            widget.asset,
            target: target,
            choice: widget.hasOverride ? widget.choice : null,
          )
          .then(
            (path) {
              if (!mounted || token != _generation) return;
              setState(() {
                _rendering = false;
                _renderedPath = path;
                _error = null;
              });
            },
            onError: (Object error) {
              if (!mounted || token != _generation) return;
              setState(() {
                _rendering = false;
                _error = error;
              });
            },
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error.toString(),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('retry-image-fit-preview'),
                onPressed: _startRender,
                icon: const Icon(Icons.refresh, size: 16),
                label: Text(context.l10n.bootstrapRetry),
              ),
            ],
          ),
        ),
      );
    }
    if (_rendering && _renderedPath == null) {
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
    final path = _renderedPath;
    if (path == null) {
      return Center(child: Text(context.l10n.imageFitUnavailable));
    }
    return LayoutBuilder(
      builder: (context, bounds) {
        final image = WallpaperImage(
          path: _original ? widget.asset.assetPath : path,
          revision: _original ? widget.asset.contentHash : path,
          cacheWidth: 720,
          fit: BoxFit.contain,
        );
        if (bounds.maxHeight < 170) {
          return Stack(
            fit: StackFit.expand,
            children: [
              image,
              if (_rendering)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: ListenableBuilder(
                    listenable: widget.preview,
                    builder: (context, _) => LinearProgressIndicator(
                      value: widget.preview.view.progress?.clamp(0.0, 1.0),
                      minHeight: 2,
                    ),
                  ),
                ),
              Align(
                alignment: Alignment.topRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_rendering && widget.preview.view.canCancel)
                      TextButton(
                        style: TextButton.styleFrom(
                          backgroundColor: Colors.black.withValues(alpha: .6),
                          foregroundColor: Colors.white,
                          minimumSize: const Size(40, 32),
                        ),
                        onPressed: () => unawaited(widget.preview.cancel()),
                        child: Text(context.l10n.cancel),
                      ),
                    TextButton(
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
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  image,
                  if (_rendering)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      child: ListenableBuilder(
                        listenable: widget.preview,
                        builder: (context, _) => LinearProgressIndicator(
                          value: widget.preview.view.progress?.clamp(0.0, 1.0),
                          minHeight: 2,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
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
                if (_rendering && widget.preview.view.canCancel) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => unawaited(widget.preview.cancel()),
                    child: Text(context.l10n.cancel),
                  ),
                ],
              ],
            ),
          ],
        );
      },
    );
  }
}
