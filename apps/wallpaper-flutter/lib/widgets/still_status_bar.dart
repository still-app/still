import 'package:material_ui/material_ui.dart';

import '../features/widgets_workspace/plugin.dart';
import '../l10n/l10n.dart';
import '../models/wallpaper_asset.dart';
import '../state/still_app_state.dart';
import '../theme/still_design_system.dart';
import 'glass_surface.dart';
import 'wallpaper_image.dart';

const double stillStatusBarHeight = 34.0;

/// Architectural monochrome frosted-glass status bar paired with
/// `_GlassWindowChrome` and the floating Gallery Dock.
class StillStatusBar extends StatelessWidget {
  const StillStatusBar({super.key, required this.state});

  final StillAppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final hairline = StillMetrics.hairline(context);
    final textScale = MediaQuery.textScalerOf(context).scale(11.5) / 11.5;
    final barHeight = (stillStatusBarHeight * textScale.clamp(1.0, 1.35))
        .roundToDouble();
    return ValueListenableBuilder(
      valueListenable: state.settingsWorkspace.preferencesListenable,
      builder: (context, prefs, _) {
        final menuPrefs = prefs.trayMenu;
        if (!menuPrefs.showStatusBar) {
          return const SizedBox.shrink();
        }
        return RepaintBoundary(
          key: const ValueKey('still-status-bar'),
          child: SizedBox(
            height: barHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                IgnorePointer(
                  child: ValueListenableBuilder(
                    valueListenable: state.library.ambientAssetListenable,
                    builder: (context, ambient, _) {
                      if (ambient == null) {
                        return ColoredBox(color: scheme.surfaceContainerLowest);
                      }
                      return Opacity(
                        opacity: isDark ? 0.28 : 0.14,
                        child: WallpaperImage(
                          path: ambient.path,
                          revision: ambient.id,
                          cacheWidth: 640,
                          fit: BoxFit.cover,
                        ),
                      );
                    },
                  ),
                ),
                StillGlassSurface(
                  blurSigma: 20,
                  surfaceColor: isDark
                      ? StillPalette.dockCharcoal
                      : const Color(0xFFF6F8FA),
                  surfaceOpacity: isDark ? 0.78 : 0.86,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: isDark
                        ? [
                            Colors.white.withValues(alpha: 0.06),
                            Colors.white.withValues(alpha: 0.015),
                            Colors.transparent,
                          ]
                        : [
                            Colors.white.withValues(alpha: 0.56),
                            Colors.white.withValues(alpha: 0.14),
                            Colors.transparent,
                          ],
                  ),
                  border: Border(
                    top: BorderSide(
                      color: scheme.onSurface.withValues(
                        alpha: isDark ? 0.14 : 0.10,
                      ),
                      width: hairline,
                    ),
                  ),
                  child: ListenableBuilder(
                    listenable: Listenable.merge([
                      state.library.statusSummaryListenable,
                      state.wallpaperSession,
                      state.automationWorkspace,
                      state.accountWorkspace,
                      state.wallpaperSync,
                      state.widgetsWorkspace,
                    ]),
                    builder: (context, _) {
                      final l10n = context.l10n;
                      final lib = state.library.view;
                      final rotationOn = state.automationWorkspace.view.enabled;
                      final bindings =
                          state.wallpaperSession.displays.data.stableBindings;
                      final primaryId = state
                          .wallpaperSession
                          .displays
                          .view
                          .displays
                          .firstOrNull
                          ?.id;
                      final desktopAssetId = primaryId != null
                          ? bindings[primaryId]
                          : bindings.values.firstOrNull;
                      final desktopAsset = desktopAssetId != null
                          ? state.library.asset(desktopAssetId)
                          : null;
                      final playbackLabel = rotationOn
                          ? l10n.statusBarRotating
                          : l10n.statusBarPaused;
                      final account = state.accountWorkspace;
                      final ws = state.wallpaperSync;
                      final syncHealthy =
                          account.signedIn &&
                          account.syncEnabled &&
                          account.syncError == null;
                      final syncHasError =
                          account.signedIn && account.syncError != null;
                      final lanActive =
                          ws.pluginEnabled &&
                          ws.lanEnabled &&
                          ws.lanServerRunning;
                      final onlineLanPeers = lanActive
                          ? ws.lanPeers
                                .where((p) => p.paired && p.online)
                                .length
                          : 0;
                      final wallpaperSyncing = ws.pluginEnabled && ws.syncing;
                      final wifiPaused = ws.pluginEnabled && ws.pausedForWifi;
                      final widgetInstances = state.widgetsWorkspace.instances;
                      final enabledWidgetsCount = widgetInstances
                          .where(
                            (item) =>
                                item.enabled &&
                                state.widgetsWorkspace.isPluginEnabled(
                                  item.pluginId,
                                ),
                          )
                          .length;
                      final widgetsRoute = state.pluginNavigationEntries
                          .where((r) => r.pluginId == WidgetsWorkspacePlugin.id)
                          .firstOrNull;

                      final labelStyle = Theme.of(context).textTheme.labelMedium
                          ?.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            letterSpacing: 0.2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          );
                      final titleStyle = Theme.of(context).textTheme.bodySmall
                          ?.copyWith(
                            fontSize: 12,
                            color: scheme.onSurface.withValues(alpha: 0.84),
                            height: 1.2,
                          );

                      final divider = _StatusDivider(
                        color: scheme.onSurface.withValues(
                          alpha: isDark ? 0.14 : 0.12,
                        ),
                        width: hairline,
                      );

                      final children = <Widget>[const SizedBox(width: 4)];
                      var hasLeftSegment = false;

                      if (menuPrefs.showStatusBarPlayback) {
                        hasLeftSegment = true;
                        final squareColor = rotationOn
                            ? scheme.onSurface
                            : scheme.onSurfaceVariant.withValues(alpha: 0.72);
                        children.add(
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 168),
                            child: _StatusSegment(
                              key: const ValueKey('status-bar-playback-chip'),
                              highlighted: rotationOn,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              leading: SizedBox.square(
                                dimension: 8,
                                child: Center(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.zero,
                                      color: rotationOn
                                          ? squareColor
                                          : Colors.transparent,
                                      border: rotationOn
                                          ? null
                                          : Border.all(
                                              color: squareColor,
                                              width: 1.2,
                                            ),
                                    ),
                                    child: const SizedBox.square(dimension: 6),
                                  ),
                                ),
                              ),
                              label: playbackLabel,
                              active: rotationOn,
                              style: labelStyle,
                              tooltip: l10n.rotationPlayback,
                              onTap: () =>
                                  state.selectSection(AppSection.rotation),
                            ),
                          ),
                        );
                      }

                      if (menuPrefs.showStatusBarWallpaper &&
                          desktopAsset != null) {
                        if (hasLeftSegment) children.add(divider);
                        children.add(
                          Expanded(
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: _StatusSegment(
                                icon: Icons.crop_original_outlined,
                                label: desktopAsset.title,
                                style: titleStyle,
                                active: true,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                onTap: () =>
                                    state.selectSection(AppSection.displays),
                              ),
                            ),
                          ),
                        );
                      } else {
                        children.add(const Spacer());
                      }

                      var hasRightSegment = false;
                      if (lib.feed.busy || lib.busy) {
                        children.addAll([
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: SizedBox.square(
                              dimension: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ]);
                        hasRightSegment = true;
                      }

                      if (menuPrefs.showStatusBarLibrary) {
                        if (hasRightSegment) children.add(divider);
                        hasRightSegment = true;
                        children.add(
                          _StatusSegment(
                            icon: Icons.grid_view_outlined,
                            label: '${lib.visible.length}',
                            style: labelStyle,
                            onTap: () =>
                                state.selectSection(AppSection.library),
                          ),
                        );
                      }

                      if (menuPrefs.showStatusBarWidgets &&
                          widgetInstances.isNotEmpty &&
                          widgetsRoute != null) {
                        if (hasRightSegment) children.add(divider);
                        hasRightSegment = true;
                        children.add(
                          _StatusSegment(
                            key: const ValueKey('status-bar-widgets-chip'),
                            icon: Icons.widgets_outlined,
                            label: '$enabledWidgetsCount',
                            active: enabledWidgetsCount > 0,
                            style: labelStyle,
                            onTap: () => state.selectPluginPage(widgetsRoute),
                          ),
                        );
                      }

                      if (menuPrefs.showStatusBarSync) {
                        if (lanActive) {
                          if (hasRightSegment) children.add(divider);
                          hasRightSegment = true;
                          children.add(
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 104),
                              child: _StatusSegment(
                                icon: Icons.lan_outlined,
                                label: onlineLanPeers > 0
                                    ? '${l10n.wallpaperSyncTransportLan} · $onlineLanPeers'
                                    : l10n.wallpaperSyncTransportLan,
                                active: onlineLanPeers > 0,
                                style: labelStyle,
                                onTap: () =>
                                    state.selectSection(AppSection.accountSync),
                              ),
                            ),
                          );
                        }
                        if (hasRightSegment) children.add(divider);
                        if (wifiPaused) {
                          children.add(
                            _StatusSegment(
                              key: const ValueKey('status-bar-wifi-paused'),
                              icon: Icons.wifi_off_outlined,
                              tooltip: l10n.downloadWaitingForWifi,
                              style: labelStyle,
                              onTap: () =>
                                  state.selectSection(AppSection.accountSync),
                            ),
                          );
                        } else if (wallpaperSyncing) {
                          children.add(
                            _StatusSegment(
                              key: const ValueKey(
                                'status-bar-wallpaper-syncing',
                              ),
                              tooltip: l10n.wallpaperSyncCloudTitle,
                              leading: SizedBox.square(
                                dimension: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.5,
                                  color: scheme.onSurface,
                                ),
                              ),
                              style: labelStyle,
                              onTap: () =>
                                  state.selectSection(AppSection.accountSync),
                            ),
                          );
                        } else if (syncHealthy) {
                          children.add(
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 120),
                              child: _StatusSegment(
                                icon: Icons.cloud_done_outlined,
                                label: l10n.syncHealthy,
                                active: true,
                                style: labelStyle,
                                onTap: () =>
                                    state.selectSection(AppSection.accountSync),
                              ),
                            ),
                          );
                        } else {
                          children.add(
                            _StatusSegment(
                              icon: syncHasError
                                  ? Icons.cloud_sync_outlined
                                  : Icons.cloud_off_outlined,
                              iconColor: syncHasError
                                  ? scheme.error
                                  : scheme.onSurfaceVariant,
                              tooltip: syncHasError
                                  ? l10n.syncErrorGeneric
                                  : account.signedIn
                                  ? l10n.localDataOnlyHint
                                  : l10n.notSignedIn,
                              style: labelStyle,
                              onTap: () =>
                                  state.selectSection(AppSection.accountSync),
                            ),
                          );
                        }
                      }

                      children.add(const SizedBox(width: 4));
                      return Row(children: children);
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _StatusDivider extends StatelessWidget {
  const _StatusDivider({required this.color, required this.width});

  final Color color;
  final double width;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 2),
    child: Center(
      child: SizedBox(
        width: width,
        height: 14,
        child: ColoredBox(color: color),
      ),
    ),
  );
}

class _StatusSegment extends StatelessWidget {
  const _StatusSegment({
    super.key,
    required this.onTap,
    this.icon,
    this.iconColor,
    this.leading,
    this.label,
    this.style,
    this.tooltip,
    this.active = false,
    this.highlighted = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 8),
  });

  final VoidCallback onTap;
  final IconData? icon;
  final Color? iconColor;
  final Widget? leading;
  final String? label;
  final TextStyle? style;
  final String? tooltip;
  final bool active;
  final bool highlighted;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final tint = active ? scheme.onSurface : scheme.onSurfaceVariant;
    final hoverFill = scheme.onSurface.withValues(alpha: isDark ? 0.09 : 0.06);
    final splashFill = scheme.onSurface.withValues(alpha: isDark ? 0.14 : 0.10);
    final fillColor = highlighted
        ? scheme.onSurface.withValues(alpha: isDark ? 0.08 : 0.055)
        : Colors.transparent;

    Widget content = AnimatedContainer(
      duration: StillMotion.duration(context, StillMotion.fast),
      curve: StillMotion.curve,
      color: fillColor,
      padding: padding,
      child: Center(
        widthFactor: 1,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null)
              leading!
            else if (icon != null)
              Icon(icon, size: 14, color: iconColor ?? tint),
            if (label != null && (leading != null || icon != null))
              const SizedBox(width: 6),
            if (label != null)
              Flexible(
                child: Text(
                  label!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style?.copyWith(color: tint),
                ),
              ),
          ],
        ),
      ),
    );

    content = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.zero,
        hoverColor: hoverFill,
        splashColor: splashFill,
        highlightColor: hoverFill,
        child: content,
      ),
    );

    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip!, child: content);
    }
    return content;
  }
}
