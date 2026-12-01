import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/portable_data_service.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../controller.dart';
import 'view_labels.dart';

class PortableBackupRow extends StatelessWidget {
  const PortableBackupRow({
    super.key,
    required this.controller,
    required this.backup,
  });

  final SettingsWorkspaceController controller;
  final PortableBackupInfo backup;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final localTime = backup.createdAt.toLocal();
    final materialL10n = MaterialLocalizations.of(context);
    final date =
        '${materialL10n.formatShortDate(localTime)} '
        '${materialL10n.formatTimeOfDay(TimeOfDay.fromDateTime(localTime))}';
    return ListTile(
      key: ValueKey('portable-backup-${backup.fileName}'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        backup.encrypted ? Icons.lock_outline : Icons.folder_zip_outlined,
      ),
      title: Text(backup.fileName),
      subtitle: Text(
        backup.encrypted
            ? l10n.backupEncryptedSummary(date, formatByteCount(backup.bytes))
            : l10n.backupSummary(
                date,
                backup.fileCount,
                formatByteCount(backup.bytes),
              ),
      ),
      trailing: Wrap(
        spacing: 8,
        children: [
          TextButton(
            key: ValueKey('restore-${backup.fileName}'),
            onPressed:
                !controller.accepting ||
                    controller.portableDataBusy ||
                    controller.portableDataRestartRequired
                ? null
                : () => _confirmRestore(context),
            child: Text(l10n.restoreBackup),
          ),
          IconButton(
            key: ValueKey('delete-${backup.fileName}'),
            tooltip: l10n.deleteBackup,
            onPressed:
                !controller.accepting ||
                    controller.portableDataBusy ||
                    controller.portableDataRestartRequired
                ? null
                : () => _confirmDelete(context),
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmRestore(BuildContext context) async {
    final l10n = context.l10n;
    var password = '';
    final confirmed =
        await showStillDialog<bool>(
          context: context,
          builder: (dialogContext) => StatefulBuilder(
            builder: (context, setLocal) {
              final canSubmit = !backup.encrypted || password.isNotEmpty;
              return StillGlassDialog(
                title: l10n.restoreBackupTitle,
                maxWidth: 440,
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(l10n.restoreBackupBody),
                    if (backup.encrypted) ...[
                      const SizedBox(height: 16),
                      TextField(
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: l10n.backupPassword,
                        ),
                        onChanged: (value) => setLocal(() => password = value),
                      ),
                    ],
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(l10n.cancel),
                  ),
                  FilledButton(
                    key: const ValueKey('confirm-restore-backup'),
                    onPressed: canSubmit
                        ? () => Navigator.pop(context, true)
                        : null,
                    child: Text(l10n.restoreBackup),
                  ),
                ],
              );
            },
          ),
        ) ??
        false;
    if (confirmed) {
      await controller.restorePortableBackup(
        backup.path,
        password: backup.encrypted ? password : null,
      );
    }
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final l10n = context.l10n;
    final confirmed = await showStillConfirmDialog(
      context: context,
      title: l10n.deleteBackupTitle,
      content: Text(l10n.deleteBackupBody),
      cancelLabel: l10n.cancel,
      confirmLabel: l10n.deleteBackup,
      destructive: true,
      confirmKey: const ValueKey('confirm-delete-backup'),
    );
    if (confirmed) {
      await controller.deletePortableBackup(backup.path);
    }
  }
}
