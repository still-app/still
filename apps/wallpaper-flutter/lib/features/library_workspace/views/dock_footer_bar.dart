import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../capabilities/image_preview.dart';
import '../../../capabilities/wallpaper_actions.dart';
import '../../../l10n/l10n.dart';
import '../../../models/image_processor.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../theme/still_design_system.dart';
import '../controller.dart';
import 'dock_action_error.dart';
import 'dock_playback_strip.dart';
import 'dock_reading_pane.dart';

/// Dock footer combining sequential transport controls, resolution metadata,
/// and desktop/fit/undo actions with minimal slice listeners.
class DockFooterBar extends StatelessWidget {
  const DockFooterBar({
    super.key,
    required this.controller,
    required this.actions,
    required this.preview,
    required this.panelListenable,
    required this.wide,
    required this.onTogglePanel,
    required this.onClosePanel,
  });

  final LibraryWorkspaceController controller;
  final WallpaperActions actions;
  final ImagePreviewCapability preview;
  final ValueListenable<DockPanel?> panelListenable;
  final bool wide;
  final ValueChanged<DockPanel> onTogglePanel;
  final VoidCallback onClosePanel;

  @override
  Widget build(BuildContext context) {
    final summary = _DockSummary(controller: controller);
    final actionBar = _DockActionBar(
      controller: controller,
      actions: actions,
      preview: preview,
      panelListenable: panelListenable,
      onTogglePanel: onTogglePanel,
      onClosePanel: onClosePanel,
    );
    return Material(
      color: const Color(0xFF20252A).withValues(alpha: .72),
      child: Padding(
        padding: EdgeInsets.all(wide ? 12 : 8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
            // Keep both groups above their normal-width breakpoint as text
            // grows; a wide image/story layout need not force a one-row footer.
            final sideBySide = wide && constraints.maxWidth >= 626 * textScale;
            return sideBySide
                ? Row(
                    children: [
                      Expanded(flex: 2, child: summary),
                      const SizedBox(width: 12),
                      Expanded(flex: 3, child: actionBar),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [summary, const SizedBox(height: 6), actionBar],
                  );
          },
        ),
      ),
    );
  }
}

class _DockSummary extends StatelessWidget {
  const _DockSummary({required this.controller});
  final LibraryWorkspaceController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.4,
    );
    return Wrap(
      spacing: 10,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        DockPlaybackStrip(controller: controller),
        ValueListenableBuilder<WallpaperAsset?>(
          valueListenable: controller.selectedAssetListenable,
          builder: (context, selected, _) {
            final asset = selected ?? controller.view.selected;
            if (asset == null) return const SizedBox.shrink();
            return Wrap(
              spacing: 10,
              runSpacing: 2,
              children: [
                Text(asset.resolution, style: style),
                if (asset.fileSize.isNotEmpty)
                  Text(asset.fileSize, style: style),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _DockActionBar extends StatelessWidget {
  const _DockActionBar({
    required this.controller,
    required this.actions,
    required this.preview,
    required this.panelListenable,
    required this.onTogglePanel,
    required this.onClosePanel,
  });

  final LibraryWorkspaceController controller;
  final WallpaperActions actions;
  final ImagePreviewCapability preview;
  final ValueListenable<DockPanel?> panelListenable;
  final ValueChanged<DockPanel> onTogglePanel;
  final VoidCallback onClosePanel;

  ImageProcessingChoice? get _choice =>
      preview.view.hasOverride ? preview.view.choice : null;

  void _run(BuildContext context, Future<void> Function() action) {
    unawaited(
      action().catchError((Object error) {
        if (!context.mounted) return;
        showWallpaperActionError(context, error);
      }),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      actions,
      preview,
      panelListenable,
      controller.selectedIdListenable,
    ]),
    builder: (context, _) {
      final asset = controller.view.selected;
      if (asset == null) return const SizedBox.shrink();
      final state = actions.view;
      final panel = panelListenable.value;
      final l10n = context.l10n;
      final language = Localizations.localeOf(context).toLanguageTag();
      final fitChoice = preview.view.choice;
      final fitActive = panel == DockPanel.imageFit || preview.view.hasOverride;
      final target = state.target.id == null
          ? l10n.allDisplays
          : state.target.name;
      return Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          if (preview.view.options.isNotEmpty)
            Tooltip(
              message: fitChoice == null
                  ? l10n.imageFit
                  : '${l10n.imageFit}: ${fitChoice.label(language)}',
              child: _DockAction(
                buttonKey: const ValueKey('image-fit-button'),
                label: l10n.imageFit,
                active: fitActive,
                onPressed: () => onTogglePanel(DockPanel.imageFit),
                icon: panel == DockPanel.imageFit
                    ? Icons.expand_more
                    : Icons.fit_screen_outlined,
              ),
            ),
          Tooltip(
            message: state.desktopUndo == null
                ? l10n.undoAction
                : state.desktopUndo!.restoresAppearance
                ? l10n.undoDesktopAppearance
                : l10n.undoDesktopImageOnly,
            child: _DockAction(
              buttonKey: const ValueKey('undo-desktop-button'),
              active: state.desktopUndo != null,
              label: state.desktopUndo != null
                  ? l10n.undoSeconds(state.desktopUndo!.seconds)
                  : l10n.undoAction,
              labelAlternatives: [l10n.undoAction, l10n.undoSeconds(6)],
              icon: Icons.undo,
              onPressed: state.desktopUndo != null && !state.applyingDesktop
                  ? () => _run(context, actions.undoDesktop)
                  : null,
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Tooltip(
                  message: l10n.desktopTargetHint(target),
                  child: _DockAction(
                    buttonKey: const ValueKey('set-desktop-button'),
                    primary: true,
                    label: state.applyingDesktop
                        ? l10n.applying
                        : l10n.setDesktop,
                    labelAlternatives: [l10n.setDesktop, l10n.applying],
                    icon: state.applyingDesktop
                        ? Icons.hourglass_top
                        : actions.isDesktop(asset, state.target) &&
                              !preview.view.hasOverride
                        ? Icons.check
                        : Icons.wallpaper_outlined,
                    onPressed: state.canSetDesktop && !state.applyingDesktop
                        ? () {
                            final selectedChoice = _choice;
                            if (panel == DockPanel.displays ||
                                panel == DockPanel.imageFit) {
                              onClosePanel();
                            }
                            _run(
                              context,
                              () => actions.applyDesktop(
                                asset,
                                target: state.target,
                                choice: selectedChoice,
                              ),
                            );
                          }
                        : null,
                  ),
                ),
              ),
              if (state.canTargetDisplays || state.canSetLockScreen) ...[
                const SizedBox(width: 2),
                Tooltip(
                  message: l10n.desktopTargetHint(target),
                  child: SizedBox(
                    height: _DockAction.height(context),
                    width: 40,
                    child: FilledButton(
                      key: const ValueKey('display-target-button'),
                      style: _DockAction.style(context, primary: true).copyWith(
                        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                      ),
                      onPressed: state.applyingDesktop
                          ? null
                          : () => onTogglePanel(DockPanel.displays),
                      child: Icon(
                        panel == DockPanel.displays
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      );
    },
  );
}

class _DockAction extends StatelessWidget {
  const _DockAction({
    required this.buttonKey,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.primary = false,
    this.active = false,
    this.labelAlternatives = const [],
  });
  final Key buttonKey;
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool primary;
  final bool active;
  final List<String> labelAlternatives;

  static double height(BuildContext context) =>
      (MediaQuery.textScalerOf(context).scale(14) * 1.4 + 16).clamp(
        40,
        double.infinity,
      );

  static ButtonStyle style(
    BuildContext context, {
    bool primary = false,
    bool active = false,
  }) => FilledButton.styleFrom(
    shape: const RoundedRectangleBorder(),
    minimumSize: Size(0, height(context)),
    padding: const EdgeInsets.symmetric(horizontal: 12),
    backgroundColor: Colors.white.withValues(
      alpha: primary ? 0.94 : (active ? 0.20 : 0.10),
    ),
    disabledBackgroundColor: Colors.white.withValues(
      alpha: primary ? 0.22 : 0.035,
    ),
    overlayColor: (primary ? Colors.black : Colors.white).withValues(
      alpha: primary ? 0.08 : 0.14,
    ),
    foregroundColor: primary
        ? const Color(0xFF20252A)
        : Theme.of(context).colorScheme.onSurface,
    disabledForegroundColor: Colors.white.withValues(alpha: 0.36),
    side: !primary && active
        ? BorderSide(color: Colors.white.withValues(alpha: 0.32))
        : BorderSide.none,
    textStyle: const TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w500,
      fontFamilyFallback: StillTypography.sansFallback,
      fontFeatures: [FontFeature.tabularFigures()],
    ),
  );

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height(context),
    child: FilledButton.icon(
      key: buttonKey,
      style: style(context, primary: primary, active: active),
      onPressed: onPressed,
      icon: SizedBox.square(
        dimension: 20,
        child: AnimatedSwitcher(
          duration: Duration(
            milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 220,
          ),
          transitionBuilder: (child, animation) =>
              FadeTransition(opacity: animation, child: child),
          child: Icon(icon, key: ValueKey(icon), size: 20),
        ),
      ),
      // Size each action for all of its states. Countdown ticks and progress
      // labels must not change wrapping or move the adjacent click targets.
      label: Stack(
        alignment: AlignmentDirectional.center,
        children: [
          for (final alternative in labelAlternatives.where(
            (value) => value != label,
          ))
            ExcludeSemantics(
              child: Opacity(
                opacity: 0,
                child: Builder(
                  builder: (context) => RichText(
                    text: TextSpan(
                      text: alternative,
                      style: DefaultTextStyle.of(context).style,
                    ),
                    textScaler: MediaQuery.textScalerOf(context),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
    ),
  );
}
