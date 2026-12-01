import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../controller.dart';

class LibraryStatusTile extends StatelessWidget {
  const LibraryStatusTile({required this.controller, super.key});
  final LibraryWorkspaceController controller;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final l10n = context.l10n;
      final view = controller.view;
      final report = view.scanReport;
      final recovering = view.watchHealth == LibraryWatchHealth.recovering;
      final unreadable = report?.unreadable ?? 0;
      final subtitle = view.busy
          ? l10n.localLibraryScanning
          : recovering
          ? l10n.localLibraryRecovering
          : report == null
          ? l10n.localLibraryScanning
          : l10n.localLibraryWatching(
              report.available,
              _scanTime(context, report.completedAt),
            );
      return ListTile(
        key: const ValueKey('local-library-monitor'),
        contentPadding: EdgeInsets.zero,
        leading: view.busy
            ? const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(
                recovering
                    ? Icons.sync_problem_outlined
                    : unreadable > 0
                    ? Icons.image_not_supported_outlined
                    : Icons.folder_copy_outlined,
                color: recovering || unreadable > 0
                    ? Theme.of(context).colorScheme.error
                    : null,
              ),
        title: Text(l10n.localLibraryMonitor),
        subtitle: Text(
          unreadable > 0
              ? '$subtitle\n${l10n.localLibraryUnreadable(unreadable)}'
              : subtitle,
        ),
        trailing: IconButton(
          key: const ValueKey('refresh-local-library'),
          tooltip: l10n.refreshLocalLibrary,
          onPressed: view.busy ? null : controller.refreshLocal,
          icon: const Icon(Icons.refresh),
        ),
      );
    },
  );
}

String _scanTime(BuildContext context, DateTime value) {
  final local = value.toLocal(), now = DateTime.now();
  final format = MaterialLocalizations.of(context);
  final time = format.formatTimeOfDay(TimeOfDay.fromDateTime(local));
  return local.year == now.year &&
          local.month == now.month &&
          local.day == now.day
      ? time
      : '${format.formatShortDate(local)} $time';
}
