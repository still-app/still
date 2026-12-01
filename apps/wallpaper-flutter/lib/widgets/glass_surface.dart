import 'dart:ui';

import 'package:material_ui/material_ui.dart';

class StillGlassSurface extends StatelessWidget {
  const StillGlassSurface({
    required this.child,
    this.border,
    this.blurSigma = 52,
    this.surfaceOpacity = 0.68,
    this.surfaceColor,
    this.foregroundColor,
    this.grouped = false,
    super.key,
  });

  final Widget child;
  final BoxBorder? border;
  final double blurSigma;
  final double surfaceOpacity;
  final Color? surfaceColor;

  /// Use a full-contrast text role when image detail shows through the surface.
  final Color? foregroundColor;

  /// Only non-overlapping surfaces should share a backdrop group.
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final foreground = foregroundColor;
    final theme = Theme.of(context);
    final content = Material(color: Colors.transparent, child: child);
    final filter = ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma);
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        color: (surfaceColor ?? colorScheme.surface).withValues(
          alpha: surfaceOpacity,
        ),
        border: border,
      ),
      child: foreground == null
          ? content
          : Theme(
              data: theme.copyWith(
                colorScheme: colorScheme.copyWith(
                  onSurface: foreground,
                  onSurfaceVariant: foreground.withValues(alpha: 0.78),
                ),
                textTheme: theme.textTheme.apply(
                  bodyColor: foreground,
                  displayColor: foreground,
                ),
              ),
              child: content,
            ),
    );
    return ClipRect(
      child: grouped
          ? BackdropFilter.grouped(filter: filter, child: surface)
          : BackdropFilter(filter: filter, child: surface),
    );
  }
}
