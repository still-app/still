import 'package:material_ui/material_ui.dart';

import '../../theme/still_components.dart';
import '../../theme/still_design_system.dart';
import '../glass_surface.dart';
import '../wallpaper_image.dart';

/// Carries the active wallpaper path so management pages share the Gallery's
/// quiet ambient frosted-glass atmosphere instead of flat opaque slabs.
class StillAmbientBackdropScope extends InheritedWidget {
  const StillAmbientBackdropScope({
    super.key,
    required this.imagePath,
    required this.imageRevision,
    required super.child,
  });

  final String? imagePath;
  final String? imageRevision;

  static StillAmbientBackdropScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<StillAmbientBackdropScope>();

  @override
  bool updateShouldNotify(StillAmbientBackdropScope oldWidget) =>
      imagePath != oldWidget.imagePath ||
      imageRevision != oldWidget.imageRevision;
}

class PageFrame extends StatelessWidget {
  const PageFrame({
    super.key,
    required this.title,
    required this.description,
    required this.child,
    required this.pageKey,
    this.leading,
    this.actions = const [],
  });

  final String title;
  final String description;
  final Widget child;
  final String pageKey;
  final Widget? leading;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = colorScheme.brightness == Brightness.dark;
    final hairline = StillMetrics.hairline(context);
    final ambient = StillAmbientBackdropScope.maybeOf(context);
    final hasAmbient = ambient?.imagePath != null;

    return Stack(
      key: ValueKey(pageKey),
      fit: StackFit.expand,
      children: [
        ColoredBox(color: colorScheme.surfaceContainerLowest),
        if (hasAmbient)
          IgnorePointer(
            child: WallpaperImage(
              key: const ValueKey('page-ambient-backdrop'),
              path: ambient!.imagePath!,
              revision: ambient.imageRevision ?? ambient.imagePath!,
              cacheWidth: 960,
              fit: BoxFit.cover,
            ),
          ),
        // Full-bleed frosted glass using the exact StillGlassSurface blur over
        // the live wallpaper, following system light/dark cleanly.
        StillGlassSurface(
          key: ValueKey('$pageKey-content-glass'),
          blurSigma: 18,
          surfaceColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          surfaceOpacity: hasAmbient
              ? (isDark ? 0.78 : 0.76)
              : (isDark ? 0.94 : 0.96),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              StillSpace.pageX,
              StillSpace.pageY,
              StillSpace.pageX,
              StillSpace.pageY + 24,
            ),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: StillMetrics.contentMaxWidth,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final titleRow = Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              if (leading != null) ...[
                                IconTheme.merge(
                                  data: IconThemeData(
                                    size: StillMetrics.iconLg,
                                    color: colorScheme.onSurface,
                                  ),
                                  child: leading!,
                                ),
                                const SizedBox(width: StillSpace.sm),
                              ],
                              Expanded(
                                child: Text(
                                  title,
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineLarge,
                                ),
                              ),
                            ],
                          );
                          final descriptionWidget = ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxWidth: StillMetrics.readingMaxWidth,
                            ),
                            child: Text(
                              description,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(color: colorScheme.onSurface),
                            ),
                          );
                          final stackActions =
                              constraints.maxWidth < 680 ||
                              MediaQuery.textScalerOf(context).scale(1) > 1.15;
                          if (actions.isEmpty || stackActions) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                titleRow,
                                const SizedBox(height: 6),
                                descriptionWidget,
                                if (actions.isNotEmpty) ...[
                                  const SizedBox(height: StillSpace.sm),
                                  Wrap(
                                    spacing: StillSpace.xs,
                                    runSpacing: StillSpace.xs,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: actions,
                                  ),
                                ],
                              ],
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(child: titleRow),
                                  const SizedBox(width: StillSpace.md),
                                  ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: constraints.maxWidth * 0.6,
                                    ),
                                    child: Wrap(
                                      alignment: WrapAlignment.end,
                                      spacing: StillSpace.xs,
                                      runSpacing: StillSpace.xs,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: actions,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              descriptionWidget,
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: StillSpace.lg),
                      Divider(
                        height: 1,
                        thickness: hairline,
                        color: colorScheme.onSurface.withValues(
                          alpha: isDark ? 0.10 : 0.08,
                        ),
                      ),
                      const SizedBox(height: StillSpace.xl),
                      child,
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class TonalSection extends StatelessWidget {
  const TonalSection({
    required this.child,
    this.padding = const EdgeInsets.all(StillSpace.lg),
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return StillSurfaceCard(padding: padding, child: child);
  }
}

class EmptyPageState extends StatelessWidget {
  const EmptyPageState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        vertical: 56,
        horizontal: StillSpace.lg,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 32,
                color: scheme.onSurface.withValues(alpha: 0.78),
              ),
              const SizedBox(height: StillSpace.md),
              Text(
                title,
                style: textTheme.titleLarge?.copyWith(color: scheme.onSurface),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: StillSpace.xs),
              Text(
                message,
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurface.withValues(alpha: 0.80),
                ),
              ),
              if (action != null) ...[
                const SizedBox(height: StillSpace.md),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
