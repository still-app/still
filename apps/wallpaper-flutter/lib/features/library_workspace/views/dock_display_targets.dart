import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../capabilities/image_preview.dart';
import '../../../capabilities/wallpaper_actions.dart';
import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';

/// Display target selector and lock-screen action list rendered inside the
/// Dock's expandable controls pane. Listens only to [actions].
class DockDisplayTargets extends StatelessWidget {
  const DockDisplayTargets({
    super.key,
    required this.actions,
    required this.preview,
    required this.asset,
    required this.onClose,
  });

  final WallpaperActions actions;
  final ImagePreviewCapability preview;
  final WallpaperAsset asset;
  final VoidCallback onClose;

  void _run(BuildContext context, Future<void> Function() action) {
    unawaited(
      action().catchError((Object error) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: actions,
    builder: (context, _) {
      final state = actions.view;
      final colors = Theme.of(context).colorScheme;
      final choice = preview.view.hasOverride ? preview.view.choice : null;
      return ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        children: [
          if (state.canTargetDisplays)
            for (var index = 0; index <= state.targets.length; index++)
              ListTile(
                key: ValueKey(
                  index == 0 ? 'display-target-all' : 'display-target-$index',
                ),
                selected:
                    state.target.id ==
                    (index == 0 ? null : state.targets[index - 1].id),
                selectedTileColor: colors.primaryContainer.withValues(
                  alpha: .55,
                ),
                leading: Icon(
                  index == 0 ? Icons.devices_outlined : Icons.monitor_outlined,
                  size: 20,
                ),
                title: Text(
                  index == 0
                      ? context.l10n.allDisplays
                      : state.targets[index - 1].name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing:
                    state.target.id ==
                        (index == 0 ? null : state.targets[index - 1].id)
                    ? const Icon(Icons.check, size: 20)
                    : null,
                onTap: () {
                  actions.selectTarget(
                    index == 0
                        ? const WallpaperTarget(id: null, name: '')
                        : state.targets[index - 1],
                  );
                  onClose();
                },
              ),
          if (state.canSetLockScreen)
            ListTile(
              key: const ValueKey('set-lock-screen-button'),
              leading: const Icon(Icons.lock_outline, size: 20),
              title: Text(
                state.lockScreenUndo != null
                    ? context.l10n.undoSeconds(state.lockScreenUndo!.seconds)
                    : context.l10n.setLockScreen,
              ),
              onTap: state.applyingLockScreen
                  ? null
                  : () => _run(
                      context,
                      () => state.lockScreenUndo != null
                          ? actions.undoLockScreen()
                          : actions.applyLockScreen(asset, choice: choice),
                    ),
            ),
        ],
      );
    },
  );
}
