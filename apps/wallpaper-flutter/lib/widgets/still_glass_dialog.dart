import 'package:material_ui/material_ui.dart';

import '../theme/still_design_system.dart';
import 'glass_surface.dart';

/// Architectural sharp-edged frosted-glass dialog aligned with Still's
/// Gallery & Dock design language.
///
/// Wraps Material's [Dialog] so standard dialog semantics, focus traversal,
/// keyboard view-insets, and `find.byType(Dialog)` work natively.
class StillGlassDialog extends StatelessWidget {
  const StillGlassDialog({
    super.key,
    this.title,
    this.subtitle,
    required this.content,
    this.actions = const [],
    this.maxWidth = 480,
    this.scrollable = true,
    this.contentPadding = const EdgeInsets.all(StillSpace.xl),
  });

  final String? title;
  final String? subtitle;
  final Widget content;
  final List<Widget> actions;
  final double maxWidth;
  final bool scrollable;
  final EdgeInsetsGeometry contentPadding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final isDark = scheme.brightness == Brightness.dark;
    final hairline = StillMetrics.hairline(context);
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.10)
        : scheme.outlineVariant.withValues(alpha: 0.65);
    final hasHeader =
        (title != null && title!.isNotEmpty) ||
        (subtitle != null && subtitle!.isNotEmpty);

    final body = Padding(padding: contentPadding, child: content);

    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: StillTheme.squareShape,
      clipBehavior: Clip.none,
      insetPadding: const EdgeInsets.symmetric(
        horizontal: StillSpace.xl,
        vertical: StillSpace.xl,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: DecoratedBox(
          decoration: BoxDecoration(
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.16),
                blurRadius: 32,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: StillGlassSurface(
            blurSigma: 44,
            surfaceColor: isDark ? StillPalette.dockCharcoal : scheme.surface,
            surfaceOpacity: isDark ? 0.88 : 0.94,
            border: Border.all(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.14)
                  : scheme.outlineVariant.withValues(alpha: 0.72),
              width: hairline,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (hasHeader)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: dividerColor,
                          width: hairline,
                        ),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        StillSpace.xl,
                        StillSpace.lg,
                        StillSpace.xl,
                        StillSpace.md,
                      ),
                      child: Row(
                        children: [
                          Flexible(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (title != null && title!.isNotEmpty)
                                  Text(title!, style: textTheme.titleLarge),
                                if (subtitle != null &&
                                    subtitle!.isNotEmpty) ...[
                                  if (title != null && title!.isNotEmpty)
                                    const SizedBox(height: StillSpace.xxs),
                                  Text(
                                    subtitle!,
                                    style: textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Flexible(
                  child: scrollable ? SingleChildScrollView(child: body) : body,
                ),
                if (actions.isNotEmpty)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(
                        alpha: isDark ? 0.035 : 0.025,
                      ),
                      border: Border(
                        top: BorderSide(color: dividerColor, width: hairline),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: StillSpace.xl,
                        vertical: StillSpace.sm,
                      ),
                      child: Wrap(
                        spacing: StillSpace.xs,
                        runSpacing: StillSpace.xs,
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: actions,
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

/// Presents a [StillGlassDialog] with a crisp 180ms fade + subtle 0.98->1.0
/// scale transition over a dark scrim, honoring reduced-motion preferences.
Future<T?> showStillDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final disableAnimations = MediaQuery.disableAnimationsOf(context);
  final barrierLabel =
      Localizations.of<MaterialLocalizations>(
        context,
        MaterialLocalizations,
      )?.modalBarrierDismissLabel ??
      'Dismiss';
  final themes = InheritedTheme.capture(
    from: context,
    to: Navigator.of(context, rootNavigator: useRootNavigator).context,
  );

  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: barrierLabel,
    barrierColor: Colors.black.withValues(alpha: isDark ? 0.56 : 0.34),
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    transitionDuration: disableAnimations
        ? Duration.zero
        : const Duration(milliseconds: 180),
    pageBuilder: (dialogContext, _, _) => themes.wrap(builder(dialogContext)),
    transitionBuilder: (dialogContext, animation, _, child) {
      if (disableAnimations) return child;
      final fade = animation.drive(CurveTween(curve: StillMotion.curve));
      final scale = animation.drive(
        Tween<double>(
          begin: 0.98,
          end: 1.0,
        ).chain(CurveTween(curve: StillMotion.curve)),
      );
      return FadeTransition(
        opacity: fade,
        child: ScaleTransition(scale: scale, child: child),
      );
    },
  );
}

/// Presents a standard two-action confirmation dialog built on [StillGlassDialog].
Future<bool> showStillConfirmDialog({
  required BuildContext context,
  required String title,
  required Widget content,
  required String cancelLabel,
  required String confirmLabel,
  bool destructive = false,
  double maxWidth = 440,
  Key? confirmKey,
}) async {
  final result = await showStillDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final scheme = Theme.of(dialogContext).colorScheme;
      return StillGlassDialog(
        title: title,
        maxWidth: maxWidth,
        content: content,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel),
          ),
          FilledButton(
            key: confirmKey,
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: scheme.error,
                    foregroundColor: scheme.onError,
                  )
                : null,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );
  return result == true;
}
