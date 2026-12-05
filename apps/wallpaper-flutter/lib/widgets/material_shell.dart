import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../features/widgets_workspace/plugin.dart';
import '../features/widgets_workspace/views/in_app_overlay.dart';
import '../l10n/l10n.dart';
import '../plugins/plugin_contributions.dart';
import '../services/window_control.dart';
import '../state/still_app_state.dart';
import '../theme/still_design_system.dart';
import 'glass_surface.dart';
import 'pages/page_components.dart';
import 'plugin_ui_page.dart';
import 'section_pages.dart';
import 'still_brand.dart';
import 'still_status_bar.dart';
import 'wallpaper_image.dart';

const _windowChromeHeight = StillMetrics.chromeHeight;
double _windowChromeExtent(BuildContext context) =>
    (MediaQuery.textScalerOf(context).scale(14) * 1.4 + 16).clamp(
      _windowChromeHeight,
      100.0,
    );

class MaterialStillShell extends StatefulWidget {
  const MaterialStillShell({
    required this.state,
    required this.contributions,
    super.key,
  });

  final StillAppState state;
  final PluginContributions contributions;

  @override
  State<MaterialStillShell> createState() => _MaterialStillShellState();
}

class _MaterialStillShellState extends State<MaterialStillShell> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  StillAppState get state => widget.state;
  PluginContributions get contributions => widget.contributions;

  void _toggleDrawer() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold == null) return;
    if (scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
    } else {
      scaffold.openDrawer();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        state.pluginPageListenable,
        state.sectionListenable,
        contributions,
      ]),
      builder: (context, _) {
        final customBackdrop = contributions
            .page(state.activePluginPage?.key ?? '')
            ?.backdrop
            ?.call(context);
        final shellContent = Stack(
          children: [
            Positioned.fill(
              child: Column(
                children: [
                  SizedBox(
                    height: _windowChromeExtent(context),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        IgnorePointer(
                          child:
                              customBackdrop ??
                              ValueListenableBuilder(
                                valueListenable:
                                    state.library.ambientAssetListenable,
                                builder: (context, ambient, _) {
                                  if (ambient == null) {
                                    return const SizedBox.shrink();
                                  }
                                  return Opacity(
                                    opacity:
                                        Theme.of(context).brightness ==
                                            Brightness.dark
                                        ? 0.34
                                        : 0.18,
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
                        _GlassWindowChrome(
                          actions: contributions
                              .region('window_actions')
                              .map((entry) => entry.body)
                              .toList(),
                          toolbar: contributions
                              .page(state.activePluginPage?.key ?? '')
                              ?.toolbar,
                          onOpenMenu: _toggleDrawer,
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Scaffold(
                      key: _scaffoldKey,
                      drawerEnableOpenDragGesture: false,
                      drawerScrimColor: Colors.black.withValues(alpha: 0.28),
                      drawer: _MaterialDrawer(
                        state: state,
                        contributions: contributions,
                      ),
                      bottomNavigationBar: StillStatusBar(state: state),
                      body: Stack(
                        children: [
                          Positioned.fill(
                            child: ClipRect(
                              child: StillSectionBody(
                                state: state,
                                contributions: contributions,
                              ),
                            ),
                          ),
                          Positioned.fill(
                            child: InAppWidgetsOverlay(
                              controller: state.widgetsWorkspace,
                              hidden:
                                  state.activePluginPage?.pluginId ==
                                  WidgetsWorkspacePlugin.id,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant
                          .withValues(alpha: 0.32),
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: ListenableBuilder(
                listenable: state,
                builder: (context, _) {
                  if (!state.dataOperationsPaused) {
                    return const SizedBox.shrink();
                  }
                  return Material(
                    color: Theme.of(context).colorScheme.surface,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child:
                            state.settingsWorkspace.portableDataRestartRequired
                            ? Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(context.l10n.backupRestoreComplete),
                                  const SizedBox(height: 12),
                                  Text(context.l10n.restartRequired),
                                  const SizedBox(height: 24),
                                  FilledButton(
                                    key: const ValueKey(
                                      'close-restored-session',
                                    ),
                                    onPressed: WindowControl.quit,
                                    child: Text(context.l10n.closeStill),
                                  ),
                                ],
                              )
                            : const CircularProgressIndicator(),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
        return ValueListenableBuilder(
          valueListenable: state.library.ambientAssetListenable,
          child: shellContent,
          builder: (context, ambient, child) => StillAmbientBackdropScope(
            imagePath: ambient?.path,
            imageRevision: ambient?.id,
            child: child!,
          ),
        );
      },
    );
  }
}

class _GlassWindowChrome extends StatelessWidget {
  const _GlassWindowChrome({
    required this.actions,
    required this.onOpenMenu,
    this.toolbar,
  });

  final List<WidgetBuilder> actions;
  final VoidCallback onOpenMenu;
  final WidgetBuilder? toolbar;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final hairline = StillMetrics.hairline(context);
    final isMacOS = defaultTargetPlatform == TargetPlatform.macOS;
    final controls = _WindowControls(isMacOS: isMacOS);
    final hoverFill = colorScheme.onSurface.withValues(
      alpha: isDark ? 0.09 : 0.06,
    );
    final pressedFill = colorScheme.onSurface.withValues(
      alpha: isDark ? 0.14 : 0.10,
    );

    return RepaintBoundary(
      child: StillGlassSurface(
        key: const ValueKey('window-chrome'),
        blurSigma: 24,
        surfaceColor: isDark
            ? StillPalette.dockCharcoal
            : const Color(0xFFF6F8FA),
        surfaceOpacity: isDark ? 0.78 : 0.84,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? [
                  Colors.white.withValues(alpha: 0.08),
                  Colors.white.withValues(alpha: 0.02),
                  Colors.transparent,
                ]
              : [
                  Colors.white.withValues(alpha: 0.58),
                  Colors.white.withValues(alpha: 0.16),
                  Colors.transparent,
                ],
        ),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.045),
                  blurRadius: 8,
                  offset: const Offset(0, 1),
                ),
              ],
        border: Border(
          bottom: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.10)
                : colorScheme.outlineVariant.withValues(alpha: 0.55),
            width: hairline,
          ),
          top: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.12)
                : Colors.white.withValues(alpha: 0.85),
            width: hairline,
          ),
        ),
        child: Theme(
          data: theme.copyWith(
            textButtonTheme: TextButtonThemeData(
              style: ButtonStyle(
                foregroundColor: WidgetStatePropertyAll(colorScheme.onSurface),
                overlayColor: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.pressed)) return pressedFill;
                  if (states.contains(WidgetState.hovered)) return hoverFill;
                  return null;
                }),
                minimumSize: const WidgetStatePropertyAll(Size(36, 36)),
                maximumSize: const WidgetStatePropertyAll(
                  Size(double.infinity, 36),
                ),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 10),
                ),
                textStyle: const WidgetStatePropertyAll(
                  TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.05,
                    fontFamilyFallback: StillTypography.sansFallback,
                  ),
                ),
                iconSize: const WidgetStatePropertyAll(18),
                shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
              ),
            ),
            iconButtonTheme: IconButtonThemeData(
              style: ButtonStyle(
                foregroundColor: WidgetStatePropertyAll(colorScheme.onSurface),
                overlayColor: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.pressed)) return pressedFill;
                  if (states.contains(WidgetState.hovered)) return hoverFill;
                  return null;
                }),
                minimumSize: const WidgetStatePropertyAll(Size(36, 36)),
                maximumSize: const WidgetStatePropertyAll(Size(36, 36)),
                padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                iconSize: const WidgetStatePropertyAll(18),
                shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
              ),
            ),
          ),
          child: Material(
            color: Colors.transparent,
            child: Row(
              children: [
                if (isMacOS) controls,
                _ChromeButton(
                  key: const ValueKey('open-menu-button'),
                  tooltip: context.l10n.openMenu,
                  onPressed: onOpenMenu,
                  icon: Icons.view_sidebar_outlined,
                ),
                for (final action in actions) action(context),
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      GestureDetector(
                        key: const ValueKey('window-drag-area'),
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (_) => WindowControl.startDrag(),
                        onDoubleTap: WindowControl.toggleMaximize,
                        child: const SizedBox.expand(),
                      ),
                      if (toolbar != null)
                        Align(
                          alignment: Alignment.centerRight,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: toolbar!(context),
                          ),
                        ),
                    ],
                  ),
                ),
                if (!isMacOS) ...[
                  Container(
                    width: hairline,
                    height: 18,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    color: colorScheme.onSurface.withValues(alpha: 0.14),
                  ),
                  controls,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WindowControls extends StatelessWidget {
  const _WindowControls({required this.isMacOS});

  final bool isMacOS;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final buttons = [
      _ChromeButton(
        tooltip: l10n.minimizeWindow,
        onPressed: WindowControl.minimize,
        icon: Icons.remove,
      ),
      _ChromeButton(
        tooltip: l10n.maximizeRestoreWindow,
        onPressed: WindowControl.toggleMaximize,
        icon: Icons.crop_square,
      ),
      _ChromeButton(
        tooltip: l10n.closeWindow,
        onPressed: WindowControl.close,
        icon: Icons.close,
        destructiveHover: true,
      ),
    ];
    final orderedButtons = isMacOS
        ? [buttons[2], buttons[0], buttons[1]]
        : buttons;
    return Row(mainAxisSize: MainAxisSize.min, children: orderedButtons);
  }
}

class _ChromeButton extends StatelessWidget {
  const _ChromeButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
    required this.icon,
    this.destructiveHover = false,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final IconData icon;
  final bool destructiveHover;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 17),
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(
          Size(_windowChromeHeight, _windowChromeHeight),
        ),
        maximumSize: const WidgetStatePropertyAll(
          Size(_windowChromeHeight, _windowChromeHeight),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (destructiveHover &&
              (states.contains(WidgetState.hovered) ||
                  states.contains(WidgetState.pressed))) {
            return Colors.white;
          }
          return colorScheme.onSurface;
        }),
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (destructiveHover) {
            if (states.contains(WidgetState.pressed)) {
              return const Color(0xFFB32417);
            }
            if (states.contains(WidgetState.hovered)) {
              return const Color(0xFFC42B1C);
            }
          }
          if (states.contains(WidgetState.pressed)) {
            return colorScheme.onSurface.withValues(
              alpha: isDark ? 0.14 : 0.10,
            );
          }
          if (states.contains(WidgetState.hovered)) {
            return colorScheme.onSurface.withValues(
              alpha: isDark ? 0.09 : 0.06,
            );
          }
          return Colors.transparent;
        }),
      ),
    );
  }
}

class _MaterialDrawer extends StatelessWidget {
  const _MaterialDrawer({required this.state, required this.contributions});
  final StillAppState state;
  final PluginContributions contributions;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return StillGlassSurface(
      key: const ValueKey('glass-navigation'),
      blurSigma: 28,
      surfaceColor: colorScheme.brightness == Brightness.dark
          ? StillPalette.dockCharcoal
          : colorScheme.surface,
      surfaceOpacity: colorScheme.brightness == Brightness.dark ? 0.80 : 0.86,
      border: Border(
        right: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: .42),
        ),
        left: BorderSide(color: colorScheme.onSurface.withValues(alpha: .08)),
      ),
      child: ListenableBuilder(
        listenable: Listenable.merge([state, contributions]),
        builder: (context, _) {
          final destinations = contributions.destinations;
          final route = state.activePluginPage;
          final selected = destinations.indexWhere(
            (page) => page.route.key == route?.key,
          );
          return NavigationDrawer(
            tilePadding: EdgeInsets.zero,
            backgroundColor: Colors.transparent,
            elevation: 0,
            shadowColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            selectedIndex: selected < 0 ? null : selected,
            onDestinationSelected: (index) {
              Navigator.of(context).pop();
              state.selectPluginPage(destinations[index].route);
            },
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 22, vertical: 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: StillWordmark(),
                ),
              ),
              for (final page in destinations)
                NavigationDrawerDestination(
                  key: ValueKey('navigation-${page.route.key}'),
                  icon: Icon(pluginUiIcon(page.route.icon)),
                  selectedIcon: Icon(
                    pluginUiIcon(page.route.icon, selected: true),
                  ),
                  label: _drawerLabel(
                    page.route.label(
                      Localizations.localeOf(context).toLanguageTag(),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

// material_ui wraps the label in DefaultTextStyle, which leaves the flex slot
// available. Constrain every destination label consistently, including labels
// supplied by plugins, instead of assigning arbitrary widths to long names.
Widget _drawerLabel(String label) => Expanded(
  child: Padding(
    padding: const EdgeInsetsDirectional.only(end: 12),
    child: Tooltip(
      message: label,
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
  ),
);
