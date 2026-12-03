import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../capabilities/image_preview.dart';
import '../../../capabilities/wallpaper_actions.dart';
import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/glass_surface.dart';
import '../../../widgets/still_brand.dart';
import '../controller.dart';
import '../presentation/slots.dart';
import 'dock_footer_bar.dart';
import 'dock_image_stage.dart';
import 'dock_playback_strip.dart';
import 'dock_reading_pane.dart';

export 'dock_reading_pane.dart' show DockPanel;

/// A bounded floating dock; gallery geometry stays continuous underneath it.
class ImageIslandLayout {
  ImageIslandLayout(
    Size viewport,
    WallpaperAsset? asset, {
    bool controlsOpen = false,
    double textScale = 1,
  }) : this.fromMetrics(
         viewport,
         hasSelection: asset != null,
         wideProse: (asset?.description?.trim().length ?? 0) > 200,
         controlsOpen: controlsOpen,
         textScale: textScale,
       );

  ImageIslandLayout.fromMetrics(
    Size viewport, {
    required bool hasSelection,
    required bool wideProse,
    bool controlsOpen = false,
    double textScale = 1,
  }) {
    final availableWidth = (viewport.width - 40).clamp(0.0, double.infinity);
    final availableHeight = (viewport.height - 40).clamp(0.0, double.infinity);
    width = (hasSelection ? 740.0 : 280.0).clamp(0.0, availableWidth);
    final readingHeight = width < 650
        ? 440.0
        : wideProse
        ? 400.0
        : 340.0;
    height =
        (!hasSelection
                ? 120.0 * textScale.clamp(1.0, 1.35)
                : controlsOpen
                ? 540.0
                : readingHeight * textScale.clamp(1.0, 2.0))
            .clamp(
              0.0,
              !hasSelection
                  ? availableHeight
                  : availableHeight * (width < 650 ? .84 : .72),
            );
  }
  late final double width;
  late final double height;
}

/// Static frosted-glass Dock shell. Theme, BackdropFilter, and keyboard focus
/// mount once; child subtrees subscribe only to minimal value slices so
/// stepping between wallpapers never tears down the Dock frame or image stage.
class WallpaperDetailCard extends StatefulWidget {
  const WallpaperDetailCard({
    super.key,
    required this.controller,
    required this.actions,
    required this.preview,
    this.slots = const LibraryPresentationSlots(),
    this.onControlsChanged,
  });

  final LibraryWorkspaceController controller;
  final WallpaperActions actions;
  final ImagePreviewCapability preview;
  final LibraryPresentationSlots slots;
  final ValueChanged<bool>? onControlsChanged;

  static final ThemeData _dockDarkTheme = StillTheme.build(Brightness.dark);

  @override
  State<WallpaperDetailCard> createState() => _WallpaperDetailCardState();
}

class _WallpaperDetailCardState extends State<WallpaperDetailCard> {
  final _focus = FocusNode();
  final _panel = ValueNotifier<DockPanel?>(null);
  String? _lastSelectedId;

  @override
  void initState() {
    super.initState();
    _lastSelectedId = widget.controller.selectedIdListenable.value;
    widget.controller.selectedIdListenable.addListener(_handleSelectionChanged);
  }

  @override
  void didUpdateWidget(WallpaperDetailCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.selectedIdListenable.removeListener(
        _handleSelectionChanged,
      );
      _lastSelectedId = widget.controller.selectedIdListenable.value;
      widget.controller.selectedIdListenable.addListener(
        _handleSelectionChanged,
      );
    }
  }

  void _handleSelectionChanged() {
    final nextId = widget.controller.selectedIdListenable.value;
    if (nextId == _lastSelectedId) return;
    _lastSelectedId = nextId;
    if (_panel.value != null) {
      _panel.value = null;
      widget.onControlsChanged?.call(false);
    }
    if (nextId != null) {
      final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
      if (focusedWidget is! EditableText) {
        _focus.requestFocus();
      }
    }
  }

  void _togglePanel(DockPanel panel) {
    _panel.value = _panel.value == panel ? null : panel;
    widget.onControlsChanged?.call(_panel.value != null);
    _focus.requestFocus();
  }

  void _closePanel() {
    if (_panel.value == null) return;
    _panel.value = null;
    widget.onControlsChanged?.call(false);
  }

  @override
  void dispose() {
    widget.controller.selectedIdListenable.removeListener(
      _handleSelectionChanged,
    );
    _panel.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_panel.value != null) {
        _closePanel();
        return KeyEventResult.handled;
      }
      if (widget.controller.view.selected != null) {
        widget.controller.select(null);
        return KeyEventResult.handled;
      }
    }
    final editingText =
        _panel.value == DockPanel.metadata ||
        FocusManager.instance.primaryFocus?.context?.widget is EditableText;
    if (editingText) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.controller.stepSelection(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.controller.stepSelection(1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyF) {
      final id = widget.controller.view.selected?.id;
      if (id != null) {
        unawaited(widget.controller.toggleFavorite(id));
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.space &&
        widget.controller.view.visible.isNotEmpty) {
      widget.controller.setPlaying(!widget.controller.view.playing);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: WallpaperDetailCard._dockDarkTheme,
    child: Focus(
      focusNode: _focus,
      onKeyEvent: _handleKeyEvent,
      child: SizedBox(
        key: const ValueKey('wallpaper-detail-card'),
        width: double.infinity,
        child: ValueListenableBuilder<DockGeometryRecord>(
          valueListenable: widget.controller.dockGeometryListenable,
          builder: (context, geometry, _) => StillGlassSurface(
            key: const ValueKey('wallpaper-detail-glass'),
            // The small idle wordmark is a stable control surface. Blurring
            // the moving grid through it produces conspicuous colour bands.
            blurSigma: geometry.hasSelection ? 36 : 0,
            surfaceOpacity: geometry.hasSelection ? .52 : 1,
            surfaceColor: const Color(0xFF20252A),
            foregroundColor: StillPalette.dockInk,
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.14),
              width: StillMetrics.hairline(context),
            ),
            child: geometry.hasSelection
                ? _DockActiveContent(
                    controller: widget.controller,
                    actions: widget.actions,
                    preview: widget.preview,
                    slots: widget.slots,
                    panelListenable: _panel,
                    onTogglePanel: _togglePanel,
                    onClosePanel: _closePanel,
                  )
                : _DockIdleContent(controller: widget.controller),
          ),
        ),
      ),
    ),
  );
}

class _DockIdleContent extends StatelessWidget {
  const _DockIdleContent({required this.controller});
  final LibraryWorkspaceController controller;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final keySide = constraints.maxHeight / 3;
      return Row(
        key: const ValueKey('wallpaper-detail-idle'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ClipRect(
              child: StillWordmark(
                width: double.infinity,
                height: double.infinity,
                fit: BoxFit.cover,
                onDark: true,
                semanticLabel: context.l10n.detailIdleSemantics,
              ),
            ),
          ),
          SizedBox(
            width: keySide,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: Colors.white.withValues(alpha: .22),
                    width: 1,
                  ),
                ),
              ),
              child: DockPlaybackStrip(controller: controller, segmented: true),
            ),
          ),
        ],
      );
    },
  );
}

class _DockActiveContent extends StatelessWidget {
  const _DockActiveContent({
    required this.controller,
    required this.actions,
    required this.preview,
    required this.slots,
    required this.panelListenable,
    required this.onTogglePanel,
    required this.onClosePanel,
  });

  final LibraryWorkspaceController controller;
  final WallpaperActions actions;
  final ImagePreviewCapability preview;
  final LibraryPresentationSlots slots;
  final ValueNotifier<DockPanel?> panelListenable;
  final ValueChanged<DockPanel> onTogglePanel;
  final VoidCallback onClosePanel;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 650;
      return Stack(
        fit: StackFit.expand,
        children: [
          DockBackgroundBackdrop(controller: controller),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Flex(
                  direction: wide ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: wide ? 5 : 4,
                      child: DockImageStage(
                        controller: controller,
                        preview: preview,
                        panelListenable: panelListenable,
                      ),
                    ),
                    Expanded(
                      flex: wide ? 5 : 6,
                      child: DockReadingPane(
                        controller: controller,
                        actions: actions,
                        preview: preview,
                        slots: slots,
                        panelListenable: panelListenable,
                        onTogglePanel: onTogglePanel,
                        onClosePanel: onClosePanel,
                      ),
                    ),
                  ],
                ),
              ),
              DockFooterBar(
                controller: controller,
                actions: actions,
                preview: preview,
                panelListenable: panelListenable,
                wide: wide,
                onTogglePanel: onTogglePanel,
                onClosePanel: onClosePanel,
              ),
            ],
          ),
        ],
      );
    },
  );
}
