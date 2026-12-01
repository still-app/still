import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../controller.dart';

/// Gallery navigation and the shared automatic wallpaper switch in the Dock.
/// Subscribes only to [LibraryWorkspaceController.playbackStripListenable].
class DockPlaybackStrip extends StatelessWidget {
  const DockPlaybackStrip({
    super.key,
    required this.controller,
    this.compact = false,
    this.segmented = false,
  });

  final LibraryWorkspaceController controller;
  final bool compact;
  final bool segmented;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<PlaybackStripRecord>(
        valueListenable: controller.playbackStripListenable,
        builder: (context, strip, _) {
          if (segmented) {
            final enabled = strip.total > 0;
            final keys =
                <
                  ({
                    String key,
                    String tooltip,
                    IconData icon,
                    VoidCallback? action,
                    bool active,
                  })
                >[
                  (
                    key: 'dock-prev-wallpaper',
                    tooltip: context.l10n.dockPreviousWallpaper,
                    icon: Icons.chevron_left,
                    action: enabled ? () => controller.stepSelection(-1) : null,
                    active: false,
                  ),
                  (
                    key: 'dock-play-toggle',
                    tooltip: strip.playing
                        ? context.l10n.dockPausePlayback
                        : context.l10n.playRotation,
                    icon: strip.playing ? Icons.pause : Icons.play_arrow,
                    action: enabled
                        ? () => controller.setPlaying(!strip.playing)
                        : null,
                    active: strip.playing,
                  ),
                  (
                    key: 'dock-next-wallpaper',
                    tooltip: context.l10n.dockNextWallpaper,
                    icon: Icons.chevron_right,
                    action: enabled ? () => controller.stepSelection(1) : null,
                    active: false,
                  ),
                ];
            return Column(
              children: [
                for (var i = 0; i < keys.length; i++)
                  Expanded(
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        border: i < keys.length - 1
                            ? Border(
                                bottom: BorderSide(
                                  color: Colors.white.withValues(alpha: .22),
                                  width: 1,
                                ),
                              )
                            : null,
                      ),
                      child: SizedBox.expand(
                        child: IconButton(
                          key: ValueKey(keys[i].key),
                          tooltip: keys[i].tooltip,
                          onPressed: keys[i].action,
                          icon: Icon(keys[i].icon, size: 20),
                          style: IconButton.styleFrom(
                            minimumSize: Size.zero,
                            maximumSize: Size.infinite,
                            padding: EdgeInsets.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: const RoundedRectangleBorder(),
                            foregroundColor: keys[i].active
                                ? const Color(0xFF20252A)
                                : Colors.white,
                            disabledForegroundColor: Colors.white.withValues(
                              alpha: .28,
                            ),
                            backgroundColor: keys[i].active
                                ? const Color(0xFFECEEE9)
                                : Colors.transparent,
                            overlayColor: Colors.white.withValues(alpha: .18),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          }
          if (strip.total == 0) return const SizedBox.shrink();
          final idx = strip.index;
          final total = strip.total;
          final playing = strip.playing;
          final btnSize = compact ? 36.0 : 32.0;
          const iconSize = 18.0;
          final style = IconButton.styleFrom(
            minimumSize: Size.square(btnSize),
            maximumSize: Size.square(btnSize),
            padding: EdgeInsets.zero,
            foregroundColor: Colors.white.withValues(alpha: 0.90),
            backgroundColor: Colors.transparent,
            overlayColor: Colors.white.withValues(alpha: .12),
            shape: const RoundedRectangleBorder(),
          );
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: const ValueKey('dock-prev-wallpaper'),
                style: style,
                tooltip: context.l10n.dockPreviousWallpaper,
                onPressed: () => controller.stepSelection(-1),
                icon: const Icon(Icons.chevron_left, size: iconSize),
              ),
              const SizedBox(width: 2),
              IconButton(
                key: const ValueKey('dock-play-toggle'),
                style: style.copyWith(
                  backgroundColor: WidgetStatePropertyAll(
                    Colors.white.withValues(alpha: playing ? .14 : 0),
                  ),
                  foregroundColor: const WidgetStatePropertyAll(Colors.white),
                ),
                tooltip: playing
                    ? context.l10n.dockPausePlayback
                    : context.l10n.playRotation,
                onPressed: () => controller.setPlaying(!playing),
                icon: Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: iconSize,
                ),
              ),
              const SizedBox(width: 2),
              IconButton(
                key: const ValueKey('dock-next-wallpaper'),
                style: style,
                tooltip: context.l10n.dockNextWallpaper,
                onPressed: () => controller.stepSelection(1),
                icon: const Icon(Icons.chevron_right, size: iconSize),
              ),
              if (idx >= 0) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: context.l10n.dockRevealInGallery,
                  child: InkWell(
                    key: const ValueKey('dock-position-indicator'),
                    onTap: controller.locateSelected,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Text(
                        '${idx + 1} / $total',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.88),
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      );
}
