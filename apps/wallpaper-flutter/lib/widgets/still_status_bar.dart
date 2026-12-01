import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../models/wallpaper_asset.dart';
import '../state/still_app_state.dart';
import '../theme/still_design_system.dart';

const double stillStatusBarHeight = 26.0;

/// Slim architectural bottom status bar reflecting live playback, active
/// desktop wallpaper, local library count, and cloud/LAN sync health without
/// crowding the gallery or Dock.
class StillStatusBar extends StatelessWidget {
  const StillStatusBar({super.key, required this.state});

  final StillAppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final textScale = MediaQuery.textScalerOf(context).scale(11) / 11;
    final barHeight = (stillStatusBarHeight * textScale.clamp(1.0, 1.45))
        .roundToDouble();
    return RepaintBoundary(
      child: Material(
        key: const ValueKey('still-status-bar'),
        color: (isDark ? StillPalette.dockCharcoal : scheme.surface).withValues(
          alpha: isDark ? 0.94 : 0.96,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.34),
                width: StillMetrics.hairline(context),
              ),
            ),
          ),
          child: SizedBox(
            height: barHeight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: ListenableBuilder(
                listenable: Listenable.merge([
                  state.library.statusSummaryListenable,
                  state.wallpaperSession,
                  state.automationWorkspace,
                  state.accountWorkspace,
                  state.wallpaperSync,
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
                  final style = Theme.of(context).textTheme.labelSmall
                      ?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontSize: 11,
                        letterSpacing: 0.1,
                      );
                  final playbackLabel = rotationOn
                      ? l10n.rotationPlayback
                      : l10n.rotationDisabled;
                  final account = state.accountWorkspace;
                  final ws = state.wallpaperSync;
                  final syncHealthy =
                      account.signedIn &&
                      account.syncEnabled &&
                      account.syncError == null;
                  final syncHasError =
                      account.signedIn && account.syncError != null;
                  final lanActive =
                      ws.pluginEnabled && ws.lanEnabled && ws.lanServerRunning;
                  final onlineLanPeers = lanActive
                      ? ws.lanPeers.where((p) => p.paired && p.online).length
                      : 0;
                  final wallpaperSyncing = ws.pluginEnabled && ws.syncing;
                  final wifiPaused = ws.pluginEnabled && ws.pausedForWifi;
                  return Row(
                    children: [
                      Flexible(
                        flex: 0,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 168),
                          child: _StatusChip(
                            icon: rotationOn
                                ? Icons.play_circle_outline
                                : Icons.pause_circle_outline,
                            label: playbackLabel,
                            active: rotationOn,
                            style: style,
                            onTap: () =>
                                state.selectSection(AppSection.rotation),
                          ),
                        ),
                      ),
                      if (desktopAsset != null) ...[
                        _divider(scheme),
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: _StatusChip(
                              icon: Icons.wallpaper_outlined,
                              label: desktopAsset.title,
                              style: style,
                              onTap: () =>
                                  state.selectSection(AppSection.displays),
                            ),
                          ),
                        ),
                      ] else
                        const Spacer(),
                      if (lib.feed.busy || lib.busy) ...[
                        SizedBox.square(
                          dimension: 11,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      _StatusChip(
                        icon: Icons.photo_library_outlined,
                        label: '${lib.visible.length}',
                        style: style,
                        onTap: () => state.selectSection(AppSection.library),
                      ),
                      if (lanActive) ...[
                        _divider(scheme),
                        Flexible(
                          flex: 0,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 96),
                            child: _StatusChip(
                              icon: Icons.lan_outlined,
                              label: onlineLanPeers > 0
                                  ? '${l10n.wallpaperSyncTransportLan} · $onlineLanPeers'
                                  : l10n.wallpaperSyncTransportLan,
                              active: onlineLanPeers > 0,
                              style: style,
                              onTap: () =>
                                  state.selectSection(AppSection.accountSync),
                            ),
                          ),
                        ),
                      ],
                      _divider(scheme),
                      if (wifiPaused)
                        Tooltip(
                          message: l10n.downloadWaitingForWifi,
                          child: InkWell(
                            key: const ValueKey('status-bar-wifi-paused'),
                            onTap: () =>
                                state.selectSection(AppSection.accountSync),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              child: Icon(
                                Icons.wifi_off_outlined,
                                size: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      else if (wallpaperSyncing)
                        Tooltip(
                          message: l10n.wallpaperSyncCloudTitle,
                          child: InkWell(
                            key: const ValueKey('status-bar-wallpaper-syncing'),
                            onTap: () =>
                                state.selectSection(AppSection.accountSync),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              child: SizedBox.square(
                                dimension: 11,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.5,
                                  color: scheme.primary,
                                ),
                              ),
                            ),
                          ),
                        )
                      else if (syncHealthy)
                        Flexible(
                          flex: 0,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 120),
                            child: _StatusChip(
                              icon: Icons.cloud_done_outlined,
                              label: l10n.syncHealthy,
                              active: true,
                              style: style,
                              onTap: () =>
                                  state.selectSection(AppSection.accountSync),
                            ),
                          ),
                        )
                      else
                        Tooltip(
                          message: syncHasError
                              ? l10n.syncErrorGeneric
                              : account.signedIn
                              ? l10n.localDataOnlyHint
                              : l10n.notSignedIn,
                          child: InkWell(
                            onTap: () =>
                                state.selectSection(AppSection.accountSync),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              child: Icon(
                                syncHasError
                                    ? Icons.cloud_sync_outlined
                                    : Icons.cloud_off_outlined,
                                size: 13,
                                color: syncHasError
                                    ? scheme.error
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _divider(ColorScheme scheme) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Container(
      width: 1,
      height: 11,
      color: scheme.outlineVariant.withValues(alpha: 0.45),
    ),
  );
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({
    required this.icon,
    required this.label,
    required this.style,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final TextStyle? style;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tint = active ? scheme.onSurface : scheme.onSurfaceVariant;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: tint),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style?.copyWith(
                  color: tint,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
