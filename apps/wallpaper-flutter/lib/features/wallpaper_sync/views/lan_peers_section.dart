import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/pages/page_components.dart';
import '../controller.dart';
import 'lan_pairing_dialog.dart';

class LanPeersSection extends StatelessWidget {
  const LanPeersSection({super.key, required this.controller});

  final WallpaperSyncController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final peers = controller.lanPeers;
    final colorScheme = Theme.of(context).colorScheme;
    return TonalSection(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.devices_other_outlined),
                  const SizedBox(width: 12),
                  Text(
                    l10n.wallpaperSyncLanPeersTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ],
              ),
              OutlinedButton.icon(
                key: const ValueKey('lan-manual-connect'),
                onPressed: controller.lanEnabled
                    ? () => showLanPairingDialog(context, controller)
                    : null,
                icon: const Icon(Icons.add_link),
                label: Text(l10n.wallpaperSyncV2Connect),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (peers.isEmpty)
            Text(
              l10n.wallpaperSyncNoLanPeers,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: colorScheme.onSurfaceVariant),
            )
          else
            for (final peer in peers)
              ListTile(
                key: ValueKey('lan-peer-${peer.deviceId}'),
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  peer.online ? Icons.computer : Icons.desktop_access_disabled,
                ),
                title: Text(peer.name),
                subtitle: Text(
                  '${peer.host}:${peer.httpPort} • '
                  '${peer.paired
                      ? l10n.wallpaperSyncV2Secure
                      : peer.needsRepair
                      ? l10n.wallpaperSyncV2Repair
                      : l10n.wallpaperSyncPeerDiscovered} • '
                  '${peer.online ? l10n.wallpaperSyncPeerOnline : l10n.wallpaperSyncPeerOffline}',
                ),
                trailing: peer.paired
                    ? TextButton(
                        onPressed: () =>
                            controller.unpairLanPeer(peer.deviceId),
                        child: Text(l10n.wallpaperSyncUnpair),
                      )
                    : FilledButton.tonal(
                        onPressed: controller.lanEnabled
                            ? () => showLanPairingDialog(
                                context,
                                controller,
                                initialPeer: peer,
                              )
                            : null,
                        child: Text(l10n.wallpaperSyncPair),
                      ),
              ),
        ],
      ),
    );
  }
}
