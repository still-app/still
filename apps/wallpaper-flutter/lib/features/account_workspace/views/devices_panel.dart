import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/sync_service.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/pages/page_labels.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../controller.dart';

class SyncDevicesPanel extends StatelessWidget {
  const SyncDevicesPanel({super.key, required this.controller});

  final AccountWorkspaceController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colorScheme = Theme.of(context).colorScheme;
    return TonalSection(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.devices_outlined),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.syncDevicesTitle,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.syncDevicesHint,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey('refresh-sync-devices'),
                tooltip: l10n.refreshSyncDevices,
                onPressed: controller.syncDevicesBusy
                    ? null
                    : controller.refreshSyncDevices,
                icon: controller.syncDevicesBusy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
              ),
            ],
          ),
          if (controller.syncDevicesError != null) ...[
            const SizedBox(height: 12),
            Text(
              controller.syncDevicesError == 'reauthorization_required'
                  ? l10n.syncErrorReauthorization
                  : l10n.syncDevicesError,
              key: const ValueKey('sync-devices-error'),
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colorScheme.error),
            ),
          ],
          const SizedBox(height: 12),
          if (controller.syncDevices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                l10n.noSyncDevices,
                key: const ValueKey('sync-devices-empty'),
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            )
          else
            for (
              var index = 0;
              index < controller.syncDevices.length;
              index++
            ) ...[
              _SyncDeviceRow(
                controller: controller,
                device: controller.syncDevices[index],
              ),
              if (index != controller.syncDevices.length - 1)
                const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }
}

class _SyncDeviceRow extends StatelessWidget {
  const _SyncDeviceRow({required this.controller, required this.device});

  final AccountWorkspaceController controller;
  final SyncDevice device;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current = controller.isCurrentSyncDevice(device.id);
    final revoking = controller.isRevokingSyncDevice(device.id);
    final platform = _syncDevicePlatformLabel(device.platform);
    return ListTile(
      key: ValueKey('sync-device-${device.id}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(_syncDevicePlatformIcon(device.platform)),
      title: Text(device.name),
      subtitle: Text(
        '${l10n.devicePlatformVersion(platform, device.clientVersion)}\n'
        '${l10n.deviceLastSeen(_deviceLastSeenLabel(context, device.lastSeenAt))}',
      ),
      isThreeLine: true,
      trailing: current
          ? Text(
              l10n.currentDevice,
              style: Theme.of(context).textTheme.labelLarge
                  ?.copyWith(color: Theme.of(context).colorScheme.primary),
            )
          : TextButton(
              key: ValueKey('revoke-sync-device-${device.id}'),
              onPressed: revoking ? null : () => _confirmDeviceRevoke(context),
              child: revoking
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l10n.revokeDevice),
            ),
    );
  }

  Future<void> _confirmDeviceRevoke(BuildContext context) async {
    final l10n = context.l10n;
    final confirmed = await showStillConfirmDialog(
      context: context,
      title: l10n.revokeDeviceTitle(device.name),
      content: Text(l10n.revokeDeviceBody),
      cancelLabel: l10n.cancel,
      confirmLabel: l10n.revokeDevice,
      destructive: true,
      confirmKey: ValueKey('confirm-revoke-sync-device-${device.id}'),
    );
    if (confirmed) await controller.revokeSyncDevice(device.id);
  }
}

String _deviceLastSeenLabel(BuildContext context, DateTime value) {
  final local = value.toLocal();
  final elapsed = DateTime.now().difference(local);
  if (!elapsed.isNegative && elapsed < const Duration(hours: 24)) {
    return relativeTimeLabel(context.l10n, local);
  }
  final materialL10n = MaterialLocalizations.of(context);
  return '${materialL10n.formatShortDate(local)} '
      '${materialL10n.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
}

String _syncDevicePlatformLabel(String platform) =>
    switch (platform.toLowerCase()) {
      'windows' => 'Windows',
      'macos' || 'darwin' => 'macOS',
      'linux' => 'Linux',
      _ => platform,
    };

IconData _syncDevicePlatformIcon(String platform) =>
    switch (platform.toLowerCase()) {
      'windows' => Icons.window,
      'macos' || 'darwin' => Icons.laptop_mac_outlined,
      'linux' => Icons.computer_outlined,
      _ => Icons.devices_other_outlined,
    };
