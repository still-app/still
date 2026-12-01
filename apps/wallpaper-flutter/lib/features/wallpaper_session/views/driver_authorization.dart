import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../platform/platform_driver_manager.dart';
import '../../../widgets/pages/page_labels.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../drivers.dart';

Future<void> reviewWallpaperDriver(
  BuildContext context,
  WallpaperDrivers drivers,
  PlatformDriverRecord driver,
) async {
  final manifest = driver.manifest;
  if (manifest == null) return;
  final fingerprint = await drivers.fingerprint(manifest.id);
  if (!context.mounted) return;
  final l10n = context.l10n;
  final approved = await showStillConfirmDialog(
    context: context,
    title: l10n.authorizeDriver(manifest.name),
    maxWidth: 560,
    content: SelectionArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.authorizationMemoryHint),
          if (manifest.sessionEnvironment) ...[
            const SizedBox(height: 10),
            Text(l10n.driverSessionPermission),
          ],
          const SizedBox(height: 16),
          Text('${l10n.identifier}\n${manifest.id}'),
          const SizedBox(height: 10),
          Text('${l10n.location}\n${readableFolderPath(driver.packagePath)}'),
          const SizedBox(height: 10),
          Text('${l10n.fingerprint}\n$fingerprint'),
          const SizedBox(height: 10),
          Text(
            '${l10n.capabilities}\n'
            '${manifest.desktop ? '${l10n.desktopWallpaperCapability} ' : ''}'
            '${manifest.lockScreen ? '${l10n.lockScreenWallpaperCapability} ' : ''}'
            '${manifest.perDisplay ? l10n.perDisplayCapability : ''}',
          ),
        ],
      ),
    ),
    cancelLabel: l10n.cancel,
    confirmLabel: l10n.authorizeEnable,
    confirmKey: const ValueKey('authorize-platform-driver'),
  );
  if (approved) {
    await drivers.authorize(manifest.id, expectedFingerprint: fingerprint);
  }
}
