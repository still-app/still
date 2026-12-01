import 'package:flutter/foundation.dart';

import 'cloud_transport.dart';
import 'models.dart';
import 'peer_store.dart';

/// Holds paired/discovered LAN peers and local device groups with persistence.
class WallpaperSyncPeerDirectory {
  WallpaperSyncPeerDirectory({
    required this.store,
    required this.onChanged,
    this.onPairedPeerOnline,
  });

  final WallpaperSyncPeerStore store;
  final void Function() onChanged;
  final void Function(LanPeer peer)? onPairedPeerOnline;

  final Map<String, LanPeer> _peersById = {};
  final List<DeviceGroup> _groups = [];

  List<LanPeer> get lanPeers => List.unmodifiable(_peersById.values);
  List<DeviceGroup> get groups => List.unmodifiable(_groups);
  LanPeer? lookupPeer(String deviceId) => _peersById[deviceId];

  Future<void> load() async {
    _peersById
      ..clear()
      ..addEntries(
        (await store.loadPeers()).map((peer) => MapEntry(peer.deviceId, peer)),
      );
    _groups
      ..clear()
      ..addAll(await store.loadGroups());
    final local = await store.existingLocalFingerprint();
    if (local == null || local != store.localCertificateSha256) {
      _invalidatePairings();
    }
    // Persist v2 migration once loaded: retain user labels/groups, remove v1
    // weak secrets and require explicit re-pairing before any LAN operation.
    if (_peersById.values.any((peer) => peer.needsRepair)) {
      await store.savePeers(_peersById.values.toList());
    }
  }

  void _invalidatePairings() {
    for (final entry in _peersById.entries.toList()) {
      if (entry.value.paired) {
        _peersById[entry.key] = entry.value.copyWith(
          paired: false,
          needsRepair: true,
        );
      }
    }
  }

  Future<void> bindLocalIdentity(String fingerprint) async {
    if (store.localCertificateSha256 != fingerprint) _invalidatePairings();
    store.localCertificateSha256 = fingerprint;
    await store.savePeers(_peersById.values.toList());
    onChanged();
  }

  Future<void> savePairedPeer(LanPeer peer) async {
    _peersById[peer.deviceId] = peer;
    await store.savePeers(_peersById.values.toList(growable: false));
    onChanged();
  }

  Future<void> unpairPeer(String peerDeviceId) async {
    _peersById.remove(peerDeviceId);
    await store.savePeers(_peersById.values.toList(growable: false));
    onChanged();
  }

  void mergeDiscoveredPeer(LanPeer discovered) {
    final existing = _peersById[discovered.deviceId];
    final becameOnlinePaired =
        existing != null &&
        existing.paired &&
        !existing.online &&
        discovered.receiveEnabled;
    final updated = existing == null
        ? discovered
        : existing.copyWith(
            name: discovered.name,
            platform: discovered.platform,
            host: discovered.host,
            httpPort: discovered.httpPort,
            receiveEnabled: discovered.receiveEnabled,
            online: true,
            lastSeenUtc: discovered.lastSeenUtc,
          );
    _peersById[discovered.deviceId] = updated;
    onChanged();
    if (becameOnlinePaired) {
      onPairedPeerOnline?.call(updated);
    }
  }

  void markPeersOffline(Set<String> ids) {
    for (final id in ids) {
      final existing = _peersById[id];
      if (existing != null) _peersById[id] = existing.copyWith(online: false);
    }
    onChanged();
  }

  Future<void> syncGroupsFromCloud(
    WallpaperSyncCloudTransport cloudTransport,
  ) async {
    if (!cloudTransport.available) return;
    try {
      final remote = await cloudTransport.listGroups();
      var changed = false;
      final byId = {for (final group in _groups) group.id: group};
      for (final group in remote) {
        final existing = byId[group.id];
        if (existing == null ||
            existing.name != group.name ||
            !listEquals(existing.deviceIds, group.deviceIds)) {
          byId[group.id] = group;
          changed = true;
        }
      }
      if (changed) {
        _groups
          ..clear()
          ..addAll(byId.values);
        await store.saveGroups(_groups);
        onChanged();
      }
    } on Object {
      // Keep local groups if offline or unsupported.
    }
  }

  Future<void> saveGroup(
    DeviceGroup group, {
    WallpaperSyncCloudTransport? cloudTransport,
    required bool syncCloud,
  }) async {
    _groups
      ..removeWhere((g) => g.id == group.id)
      ..add(group);
    await store.saveGroups(_groups);
    if (syncCloud && cloudTransport?.available == true) {
      try {
        await cloudTransport!.upsertGroup(group);
      } on Object {
        // Keep local group saved if offline.
      }
    }
    onChanged();
  }

  Future<void> deleteGroup(
    String groupId, {
    WallpaperSyncCloudTransport? cloudTransport,
    required bool syncCloud,
  }) async {
    _groups.removeWhere((g) => g.id == groupId);
    await store.saveGroups(_groups);
    if (syncCloud && cloudTransport?.available == true) {
      try {
        await cloudTransport!.deleteGroup(groupId);
      } on Object {
        // Keep local deletion if offline.
      }
    }
    onChanged();
  }

  Iterable<LanPeer> resolveLanTargets({
    required String localDeviceId,
    required WallpaperSyncTargetMode mode,
    required List<String> selectedDeviceIds,
    required List<String> selectedGroupIds,
  }) {
    final targetIds = switch (mode) {
      WallpaperSyncTargetMode.allAuthorized => null,
      WallpaperSyncTargetMode.selectedDevices => selectedDeviceIds.toSet(),
      WallpaperSyncTargetMode.deviceGroups => {
        for (final group in _groups)
          if (selectedGroupIds.contains(group.id)) ...group.deviceIds,
      },
    };
    return _peersById.values.where(
      (peer) =>
          peer.paired &&
          peer.online &&
          peer.receiveEnabled &&
          peer.deviceId != localDeviceId &&
          (targetIds == null || targetIds.contains(peer.deviceId)),
    );
  }

  Set<String> resolveAuthorizedTargetIds({
    required String localDeviceId,
    required WallpaperSyncTargetMode mode,
    required List<String> selectedDeviceIds,
    required List<String> selectedGroupIds,
    required Iterable<String> authorizedIds,
  }) {
    final candidates = authorizedIds.where((id) => id != localDeviceId).toSet();
    return switch (mode) {
      WallpaperSyncTargetMode.allAuthorized => candidates,
      WallpaperSyncTargetMode.selectedDevices => candidates.intersection(
        selectedDeviceIds.toSet(),
      ),
      WallpaperSyncTargetMode.deviceGroups => candidates.intersection({
        for (final group in _groups)
          if (selectedGroupIds.contains(group.id)) ...group.deviceIds,
      }),
    };
  }
}
