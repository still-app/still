import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import '../models.dart';
import 'byos_storage_section.dart';
import 'lan_peers_section.dart';
import 'transfer_status_section.dart';

class WallpaperSyncPanel extends StatelessWidget {
  const WallpaperSyncPanel({super.key, required this.controller});

  final WallpaperSyncController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final l10n = context.l10n;
    final colorScheme = Theme.of(context).colorScheme;
    if (!controller.pluginEnabled) {
      return TonalSection(
        key: const ValueKey('wallpaper-sync-disabled'),
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.sync_disabled_outlined),
          title: Text(l10n.wallpaperSyncDisabledTitle),
          subtitle: Text(
            l10n.wallpaperSyncDisabledSubtitle,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ),
      );
    }

    final favoriteCount = controller.currentAssets
        .where((asset) => asset.favorite)
        .length;
    final currentDesktop = controller.currentDesktop;

    return Column(
      key: const ValueKey('wallpaper-sync-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTransportSwitches(context),
        const SizedBox(height: 12),
        ByosStorageSection(controller: controller),
        const SizedBox(height: 12),
        LanPeersSection(controller: controller),
        const SizedBox(height: 12),
        _buildTargetSelector(context),
        const SizedBox(height: 12),
        _buildActionCards(context, currentDesktop?.title, favoriteCount),
        if (controller.pausedForWifi) ...[
          const SizedBox(height: 8),
          Text(
            l10n.downloadWaitingForWifi,
            key: const ValueKey('wallpaper-sync-wifi-paused'),
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
        if (controller.lastError != null) ...[
          const SizedBox(height: 8),
          Text(
            controller.lastError == 'lan_connection_setup_failed'
                ? l10n.wallpaperSyncV2ConnectionFailed
                : controller.lastError!,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: colorScheme.error),
          ),
        ],
        const SizedBox(height: 12),
        SyncTransferStatusSection(controller: controller),
      ],
    );
  }

  Widget _buildTransportSwitches(BuildContext context) {
    final l10n = context.l10n;
    final lanSubtitle = controller.lanEnabled
        ? controller.lanServerRunning
              ? l10n.wallpaperSyncLanListening(controller.lanPort ?? 0)
              : l10n.wallpaperSyncLanStarting
        : l10n.wallpaperSyncLanHint;
    final cloudSubtitle = controller.cloudSignedIn
        ? l10n.wallpaperSyncCloudSignedInHint
        : l10n.wallpaperSyncCloudSignedOutHint;
    return TonalSection(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.wallpaperSyncTransportsTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 6),
          _DeviceAliasField(
            initialAlias: controller.localDeviceAlias ?? '',
            onSubmitted: controller.setLocalDeviceAlias,
          ),
          const SizedBox(height: 8),
          StillGlassSwitchListTile(
            key: const ValueKey('wallpaper-sync-lan-switch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.lan_outlined),
            title: Text(l10n.wallpaperSyncLanTitle),
            subtitle: Text(lanSubtitle),
            value: controller.lanEnabled,
            onChanged: controller.setLanEnabled,
          ),
          StillGlassSwitchListTile(
            key: const ValueKey('wallpaper-sync-cloud-switch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.cloud_sync_outlined),
            title: Text(l10n.wallpaperSyncCloudTitle),
            subtitle: Text(cloudSubtitle),
            value: controller.cloudEnabled,
            onChanged: controller.cloudSignedIn
                ? controller.setCloudEnabled
                : null,
          ),
          StillGlassSwitchListTile(
            key: const ValueKey('wallpaper-sync-receive-switch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.download_outlined),
            title: Text(l10n.wallpaperSyncReceiveTitle),
            subtitle: Text(l10n.wallpaperSyncReceiveSubtitle),
            value: controller.receiveEnabled,
            onChanged: controller.setReceiveEnabled,
          ),
          StillGlassSwitchListTile(
            key: const ValueKey('wallpaper-sync-auto-send-switch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.publish_outlined),
            title: Text(l10n.wallpaperSyncAutoSendDesktopTitle),
            subtitle: Text(l10n.wallpaperSyncAutoSendDesktopSubtitle),
            value: controller.autoSendDesktop,
            onChanged: controller.setAutoSendDesktop,
          ),
          StillGlassSwitchListTile(
            key: const ValueKey('wallpaper-sync-auto-rotation-switch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.autorenew_outlined),
            title: Text(l10n.wallpaperSyncAutoRotationTitle),
            subtitle: Text(l10n.wallpaperSyncAutoRotationSubtitle),
            value: controller.syncAutomaticRotation,
            onChanged: controller.autoSendDesktop
                ? controller.setSyncAutomaticRotation
                : null,
          ),
          StillGlassSwitchListTile(
            key: const ValueKey('wallpaper-sync-respect-manual-switch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.touch_app_outlined),
            title: Text(l10n.wallpaperSyncRespectManualTitle),
            subtitle: Text(l10n.wallpaperSyncRespectManualSubtitle),
            value: controller.respectManualOverride,
            onChanged: controller.setRespectManualOverride,
          ),
          if (controller.onlinePairedLanPeers.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              key: const ValueKey('wallpaper-sync-leader-status'),
              children: [
                Icon(
                  controller.isRotationLeader
                      ? Icons.star_outline
                      : Icons.sync_alt_outlined,
                  size: 16,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    controller.activeRotationLeaderName == null
                        ? l10n.wallpaperSyncLeaderLocal
                        : l10n.wallpaperSyncLeaderRemote(
                            controller.activeRotationLeaderName!,
                          ),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTargetSelector(BuildContext context) {
    final l10n = context.l10n;
    final lanPeersById = {
      for (final p in controller.lanPeers.where((p) => p.paired)) p.deviceId: p,
    };
    final cloudDevicesById = {
      for (final d in controller.cloudDevices)
        if (d.id != controller.deviceId) d.id: d,
    };
    final orderedIds = <String>[
      ...lanPeersById.keys,
      for (final id in cloudDevicesById.keys)
        if (!lanPeersById.containsKey(id)) id,
    ];
    final authorizedDevices = <({String id, String label})>[
      for (final id in orderedIds)
        (
          id: id,
          label: switch ((lanPeersById[id], cloudDevicesById[id])) {
            (final p?, _?) =>
              '${p.name} (${l10n.wallpaperSyncTransportLan} · ${l10n.wallpaperSyncTransportCloud})',
            (final p?, null) => '${p.name} (${l10n.wallpaperSyncTransportLan})',
            (null, final d?) =>
              '${d.name} (${l10n.wallpaperSyncTransportCloud})',
            (null, null) => id,
          },
        ),
    ];
    return TonalSection(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.wallpaperSyncTargetsTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 10),
          SegmentedButton<WallpaperSyncTargetMode>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: WallpaperSyncTargetMode.allAuthorized,
                label: Text(
                  l10n.wallpaperSyncTargetAll,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ButtonSegment(
                value: WallpaperSyncTargetMode.selectedDevices,
                label: Text(
                  l10n.wallpaperSyncTargetSelected,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ButtonSegment(
                value: WallpaperSyncTargetMode.deviceGroups,
                label: Text(
                  l10n.wallpaperSyncTargetGroups,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            selected: {controller.targetMode},
            onSelectionChanged: (values) =>
                controller.setTargetMode(values.first),
          ),
          if (controller.targetMode ==
              WallpaperSyncTargetMode.selectedDevices) ...[
            const SizedBox(height: 10),
            if (authorizedDevices.isEmpty)
              Text(
                l10n.noSyncDevices,
                key: const ValueKey('wallpaper-sync-empty-targets'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final device in authorizedDevices)
                    FilterChip(
                      avatar: const SizedBox.square(dimension: 20),
                      avatarBorder: const StillSelectionMarkBorder(),
                      label: Text(device.label),
                      selected: controller.selectedDeviceIds.contains(
                        device.id,
                      ),
                      onSelected: (selected) {
                        final next = Set<String>.of(
                          controller.selectedDeviceIds,
                        );
                        selected ? next.add(device.id) : next.remove(device.id);
                        controller.setSelectedDeviceIds(next);
                      },
                    ),
                ],
              ),
          ],
          if (controller.targetMode ==
              WallpaperSyncTargetMode.deviceGroups) ...[
            const SizedBox(height: 10),
            if (controller.groups.isEmpty)
              Text(
                l10n.noSyncDevices,
                key: const ValueKey('wallpaper-sync-empty-groups'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final group in controller.groups)
                    FilterChip(
                      avatar: const SizedBox.square(dimension: 20),
                      avatarBorder: const StillSelectionMarkBorder(),
                      label: Text('${group.name} (${group.deviceIds.length})'),
                      selected: controller.selectedGroupIds.contains(group.id),
                      onSelected: (selected) {
                        final next = Set<String>.of(
                          controller.selectedGroupIds,
                        );
                        selected ? next.add(group.id) : next.remove(group.id);
                        controller.setSelectedGroupIds(next);
                      },
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildActionCards(
    BuildContext context,
    String? currentTitle,
    int favoriteCount,
  ) {
    final l10n = context.l10n;
    final canSend =
        controller.lanEnabled ||
        (controller.cloudEnabled && controller.cloudSignedIn);
    final liveCard = TonalSection(
      key: const ValueKey('sync-live-wallpaper-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.wallpaperSyncLiveCardTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            currentTitle ?? l10n.wallpaperSyncNoDesktopWallpaper,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const ValueKey('send-live-wallpaper-button'),
            onPressed: canSend && currentTitle != null
                ? controller.sendCurrentWallpaper
                : null,
            icon: const Icon(Icons.wallpaper),
            label: Text(l10n.wallpaperSyncSendCurrent),
          ),
        ],
      ),
    );
    final favoritesCard = TonalSection(
      key: const ValueKey('sync-copy-favorites-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.wallpaperSyncCopyFavoritesTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(l10n.wallpaperSyncCopyFavoritesSummary(favoriteCount)),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('copy-favorites-button'),
            onPressed: canSend && favoriteCount > 0
                ? () => controller.copyFavoritesToTargets(
                    controller.currentAssets
                        .where((a) => a.favorite)
                        .toList(growable: false),
                  )
                : null,
            icon: const Icon(Icons.favorite_outline),
            label: Text(l10n.wallpaperSyncCopyFavoritesTitle),
          ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 520) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [liveCard, const SizedBox(height: 12), favoritesCard],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: liveCard),
            const SizedBox(width: 12),
            Expanded(child: favoritesCard),
          ],
        );
      },
    );
  }
}

class _DeviceAliasField extends StatefulWidget {
  const _DeviceAliasField({
    required this.initialAlias,
    required this.onSubmitted,
  });

  final String initialAlias;
  final Future<void> Function(String?) onSubmitted;

  @override
  State<_DeviceAliasField> createState() => _DeviceAliasFieldState();
}

class _DeviceAliasFieldState extends State<_DeviceAliasField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialAlias,
  );
  bool _dirty = false;

  @override
  void didUpdateWidget(covariant _DeviceAliasField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dirty && widget.initialAlias != _controller.text) {
      _controller.text = widget.initialAlias;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final trimmed = _controller.text.trim();
    setState(() => _dirty = false);
    await widget.onSubmitted(trimmed.isEmpty ? null : trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: const ValueKey('wallpaper-sync-device-alias-field'),
            controller: _controller,
            decoration: InputDecoration(
              isDense: true,
              labelText: l10n.wallpaperSyncDeviceAliasLabel,
              hintText: l10n.wallpaperSyncDeviceAliasHint,
            ),
            onChanged: (_) => setState(
              () => _dirty = _controller.text.trim() != widget.initialAlias,
            ),
            onSubmitted: (_) => unawaited(_save()),
          ),
        ),
        if (_dirty) ...[
          const SizedBox(width: 8),
          FilledButton.tonal(
            key: const ValueKey('wallpaper-sync-device-alias-save'),
            onPressed: () => unawaited(_save()),
            child: Text(l10n.saveAction),
          ),
        ],
      ],
    );
  }
}
