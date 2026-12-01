import 'package:material_ui/material_ui.dart';

import 'still_design_system.dart';

/// Shared architectural square surface aligned with the Gallery & Dock language.
class StillSurfaceCard extends StatelessWidget {
  const StillSurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(StillSpace.lg),
    this.highlighted = false,
    this.backgroundColor,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool highlighted;
  final Color? backgroundColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final fill =
        backgroundColor ??
        scheme.surface.withValues(
          alpha: highlighted ? (isDark ? 0.68 : 0.82) : (isDark ? 0.56 : 0.72),
        );
    final border = Border.all(
      color: scheme.outlineVariant.withValues(alpha: isDark ? 0.34 : 0.45),
      width: StillMetrics.hairline(context),
    );
    final padded = Padding(padding: padding, child: child);
    final material = onTap == null
        ? Material(color: fill, child: padded)
        : Material(
            color: fill,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.zero,
              hoverColor: scheme.onSurface.withValues(
                alpha: isDark ? 0.06 : 0.04,
              ),
              splashColor: scheme.onSurface.withValues(alpha: 0.08),
              child: padded,
            ),
          );
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(border: border),
      child: material,
    );
  }
}

/// Unified section heading with optional subtitle and trailing action.
class StillSectionHeader extends StatelessWidget {
  const StillSectionHeader({
    super.key,
    required this.title,
    this.eyebrow,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? eyebrow;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (eyebrow != null && eyebrow!.isNotEmpty) ...[
                Text(
                  eyebrow!,
                  style: textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: StillSpace.xxs),
              ],
              Text(title, style: textTheme.titleMedium),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: StillSpace.xxs),
                Text(subtitle!, style: textTheme.bodySmall),
              ],
            ],
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: StillSpace.sm),
          trailing!,
        ],
      ],
    );
  }
}

/// Quiet monochrome status indicator aligned with Still's restraint.
class StillStatusBadge extends StatelessWidget {
  const StillStatusBadge({
    super.key,
    required this.label,
    this.tone = StillBadgeTone.neutral,
    this.icon,
  });

  final String label;
  final StillBadgeTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final (bg, fg) = switch (tone) {
      StillBadgeTone.accent => (
        scheme.onSurface.withValues(alpha: isDark ? 0.14 : 0.09),
        scheme.onSurface,
      ),
      StillBadgeTone.positive => (
        scheme.onSurface.withValues(alpha: isDark ? 0.10 : 0.065),
        scheme.onSurface,
      ),
      StillBadgeTone.warning => (
        scheme.errorContainer.withValues(alpha: isDark ? 0.45 : 0.62),
        scheme.error,
      ),
      StillBadgeTone.neutral => (
        scheme.onSurface.withValues(alpha: isDark ? 0.07 : 0.045),
        scheme.onSurfaceVariant,
      ),
    };
    return DecoratedBox(
      decoration: BoxDecoration(color: bg),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: StillSpace.xs,
          vertical: 3,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 12, color: fg),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall
                    ?.copyWith(color: fg, letterSpacing: 0.15),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum StillBadgeTone { neutral, accent, positive, warning }

/// Architectural sharp-edged monochrome tab bar.
class StillSegmentedTabs<T> extends StatelessWidget {
  const StillSegmentedTabs({
    super.key,
    required this.value,
    required this.tabs,
    required this.onChanged,
  });

  final T value;
  final List<StillTabItem<T>> tabs;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hairline = StillMetrics.hairline(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.65),
            width: hairline,
          ),
        ),
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final tab in tabs)
                _StillTabButton<T>(
                  item: tab,
                  selected: tab.value == value,
                  onTap: () => onChanged(tab.value),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class StillTabItem<T> {
  const StillTabItem({
    required this.value,
    required this.label,
    this.icon,
    this.count,
    this.itemKey,
  });

  final T value;
  final String label;
  final IconData? icon;
  final int? count;
  final Key? itemKey;
}

class _StillTabButton<T> extends StatelessWidget {
  const _StillTabButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final StillTabItem<T> item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final color = selected ? scheme.onSurface : scheme.onSurfaceVariant;
    return InkWell(
      key: item.itemKey,
      onTap: onTap,
      borderRadius: BorderRadius.zero,
      child: AnimatedContainer(
        duration: StillMotion.duration(context, StillMotion.fast),
        curve: StillMotion.curve,
        padding: const EdgeInsets.symmetric(
          horizontal: StillSpace.md,
          vertical: StillSpace.sm,
        ),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? scheme.onSurface : Colors.transparent,
              width: 1.5,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (item.icon != null) ...[
              Icon(item.icon, size: 17, color: color),
              const SizedBox(width: StillSpace.xs),
            ],
            Text(
              item.label,
              style: textTheme.labelLarge?.copyWith(
                color: color,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
            if (item.count != null) ...[
              const SizedBox(width: StillSpace.xs),
              Text(
                '${item.count}',
                style: textTheme.labelSmall?.copyWith(
                  color: selected
                      ? scheme.onSurface.withValues(alpha: 0.72)
                      : scheme.onSurfaceVariant.withValues(alpha: 0.72),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Quiet architectural callout strip with subtle left hairline rule.
class StillInfoBanner extends StatelessWidget {
  const StillInfoBanner({
    super.key,
    required this.icon,
    required this.message,
    this.isError = false,
    this.trailing,
  });

  final IconData icon;
  final String message;
  final bool isError;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final fg = isError ? scheme.error : scheme.onSurfaceVariant;
    final bg = isError
        ? scheme.errorContainer.withValues(alpha: isDark ? 0.38 : 0.54)
        : scheme.onSurface.withValues(alpha: isDark ? 0.06 : 0.045);
    final accent = isError
        ? scheme.error
        : scheme.onSurface.withValues(alpha: isDark ? 0.38 : 0.32);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        border: BorderDirectional(start: BorderSide(color: accent, width: 2)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: StillSpace.md,
          vertical: StillSpace.sm,
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: fg),
            const SizedBox(width: StillSpace.sm),
            Expanded(
              child: SelectableText(
                message,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: isError ? scheme.error : scheme.onSurface,
                ),
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: StillSpace.sm),
              trailing!,
            ],
          ],
        ),
      ),
    );
  }
}
