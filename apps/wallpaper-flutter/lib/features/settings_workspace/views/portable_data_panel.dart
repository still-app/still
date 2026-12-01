import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/pages/page_labels.dart';
import '../controller.dart';
import 'backup_options_dialog.dart';
import 'backup_row.dart';
import 'view_labels.dart';

class PortableDataPanel extends StatelessWidget {
  const PortableDataPanel({super.key, required this.controller});

  final SettingsWorkspaceController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colorScheme = Theme.of(context).colorScheme;
    return TonalSection(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final headerInfo = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.inventory_2_outlined),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.portableData,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          l10n.portableDataDescription,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 10),
                        SelectableText(
                          '${l10n.portableDataRoot}  ${readableFolderPath(controller.portableDataRoot)}',
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ],
                    ),
                  ),
                ],
              );
              final backupButton = FilledButton.icon(
                key: const ValueKey('create-portable-backup'),
                onPressed:
                    !controller.accepting ||
                        controller.portableDataBusy ||
                        controller.portableDataRestartRequired
                    ? null
                    : () async {
                        final options = await showBackupOptions(context);
                        if (options != null)
                          await controller.createPortableBackup(
                            includeCredentials: options.includeCredentials,
                            password: options.password,
                          );
                      },
                icon:
                    controller.activeDataOperation ==
                        SettingsDataOperation.backup
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.archive_outlined),
                label: Text(
                  controller.activeDataOperation == SettingsDataOperation.backup
                      ? l10n.creatingBackup
                      : l10n.createBackup,
                ),
              );
              final stack =
                  constraints.maxWidth < 600 ||
                  MediaQuery.textScalerOf(context).scale(1) > 1.15;
              if (stack) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    headerInfo,
                    const SizedBox(height: 12),
                    backupButton,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: headerInfo),
                  const SizedBox(width: 16),
                  backupButton,
                ],
              );
            },
          ),
          if (controller.activeDataOperation case final operation?) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
            const SizedBox(height: 6),
            Text(switch (operation) {
              SettingsDataOperation.backup => l10n.creatingBackup,
              SettingsDataOperation.restore => l10n.restoreBackup,
              SettingsDataOperation.delete => l10n.deleteBackup,
              SettingsDataOperation.diagnostics => l10n.diagnostics,
            }),
          ],
          if (controller.portableDataRestartRequired) ...[
            const SizedBox(height: 12),
            Text(
              l10n.restartRequired,
              key: const ValueKey('settings-restart-required'),
            ),
          ],
          const SizedBox(height: 18),
          if (controller.portableBackups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                l10n.noBackups,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            )
          else
            for (final backup in controller.portableBackups)
              PortableBackupRow(controller: controller, backup: backup),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (context, constraints) {
              final diagnosticsInfo = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.monitor_heart_outlined),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.diagnostics,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          l10n.diagnosticsHint,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              );
              final diagnosticsButton = OutlinedButton.icon(
                key: const ValueKey('create-diagnostics'),
                onPressed: !controller.accepting || controller.portableDataBusy
                    ? null
                    : controller.createDiagnosticsReport,
                icon: const Icon(Icons.description_outlined),
                label: Text(l10n.createDiagnostics),
              );
              final stack =
                  constraints.maxWidth < 600 ||
                  MediaQuery.textScalerOf(context).scale(1) > 1.15;
              if (stack) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    diagnosticsInfo,
                    const SizedBox(height: 12),
                    diagnosticsButton,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: diagnosticsInfo),
                  const SizedBox(width: 16),
                  diagnosticsButton,
                ],
              );
            },
          ),
          if (controller.portableDataNotice != null) ...[
            const SizedBox(height: 14),
            SelectableText(
              l10n.savedToPath(
                readableFolderPath(controller.portableDataNotice!),
              ),
              key: const ValueKey('portable-data-notice'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (controller.portableDataError != null) ...[
            const SizedBox(height: 14),
            Text(
              localizedPortableDataError(l10n, controller.portableDataError!),
              key: const ValueKey('portable-data-error'),
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colorScheme.error),
            ),
          ],
        ],
      ),
    );
  }
}
