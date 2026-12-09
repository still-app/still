import 'package:flutter/foundation.dart';

import '../../services/sync/models.dart';
import 'cloud_transport.dart';
import 'lan_identity.dart';
import 'models.dart';
import 'peer_store.dart';

/// Holds paired/discovered LAN peers and local device groups with persistence.
class WallpaperSyncPeerDirectory {
  WallpaperSyncPeerDirectory({
    required this.store,
    required this.onChanged,
    this.onPairedPeerOnline,
    this.onPairedPeerOffline,
  });

  final WallpaperSyncPeerStore store;
  final void Function() onChanged;
  final void Function(LanPeer peer)? onPairedPeerOnline;
  final void Function(Set<String> offlineDeviceIds)? onPairedPeerOffline;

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
    final purged = _purgeSelfPeers(
      localCertificateSha256: local ?? store.localCertificateSha256,
    );
    // Persist v2 migration or self-peer purge once loaded: retain user labels/groups,
    // remove v1 weak secrets and require explicit re-pairing before any LAN operation.
    if (purged.peersChanged || _peersById.values.any((peer) => peer.needsRepair)) {
      await store.savePeers(_peersById.values.toList());
    }
  }

  ({bool peersChanged, bool trustChanged}) _purgeSelfPeers({
    String? localDeviceId,
    String? localCertificateSha256,
  }) {
    final normalizedPin = localCertificateSha256?.trim().toLowerCase();
    var peersChanged = false;
    var trustChanged = false;
    for (final entry in _peersById.entries.toList()) {
      final matchesDeviceId =
          localDeviceId != null && entry.key == localDeviceId;
      final peerPin = entry.value.certificateSha256?.trim().toLowerCase();
      final matchesSelfPin =
          normalizedPin != null &&
          normalizedPin.isNotEmpty &&
          peerPin == normalizedPin;
      if (!matchesDeviceId && !matchesSelfPin) continue;
      final removed = _peersById.remove(entry.key);
      if (removed != null) {
        peersChanged = true;
        if (removed.paired) trustChanged = true;
      }
    }
    return (peersChanged: peersChanged, trustChanged: trustChanged);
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
    _purgeSelfPeers(localCertificateSha256: fingerprint);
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
    final mergedHosts = <String>[];
    void addHost(String value) {
      final trimmed = value.trim();
      if (trimmed.isEmpty ||
          trimmed == '0.0.0.0' ||
          mergedHosts.contains(trimmed) ||
          mergedHosts.length >= 8) {
        return;
      }
      mergedHosts.add(trimmed);
    }

    for (final h in discovered.candidateHosts) {
      addHost(h);
    }
    if (existing != null) {
      for (final h in existing.candidateHosts) {
        addHost(h);
      }
    }
    final updated = existing == null
        ? discovered.copyWith(hosts: List.unmodifiable(mergedHosts))
        : existing.copyWith(
            name: discovered.name,
            platform: discovered.platform,
            host: discovered.host,
            hosts: List.unmodifiable(mergedHosts),
            httpPort: discovered.httpPort,
            receiveEnabled: discovered.receiveEnabled,
            rotationCapable: discovered.rotationCapable,
            online: true,
            lastSeenUtc: discovered.lastSeenUtc,
          );
    final visibleChanged =
        existing == null ||
        existing.name != updated.name ||
        existing.platform != updated.platform ||
        existing.host != updated.host ||
        !listEquals(existing.hosts, updated.hosts) ||
        existing.httpPort != updated.httpPort ||
        existing.receiveEnabled != updated.receiveEnabled ||
        existing.rotationCapable != updated.rotationCapable ||
        existing.online != updated.online;
    _peersById[discovered.deviceId] = updated;
    if (visibleChanged) {
      onChanged();
    }
    if (becameOnlinePaired) {
      onPairedPeerOnline?.call(updated);
    }
  }

  /// Auto-trusts same-account cloud devices advertising valid mTLS P2P
  /// metadata (`protocolVersion == 2`, matching cert fingerprint, LAN port,
  /// and host candidates). Returns `true` when TLS trust anchors changed.
  Future<bool> upsertCloudP2pPeers({
    required String localDeviceId,
    required Iterable<SyncDevice> devices,
    required DateTime nowUtc,
  }) async {
    final localPin = store.localCertificateSha256?.trim().toLowerCase();
    final selfPurged = _purgeSelfPeers(
      localDeviceId: localDeviceId,
      localCertificateSha256: localPin,
    );
    var peersChanged = selfPurged.peersChanged;
    var trustChanged = selfPurged.trustChanged;
    for (final device in devices) {
      if (device.id == localDeviceId) continue;
      if (device.revoked) {
        final removed = _peersById.remove(device.id);
        if (removed != null) {
          peersChanged = true;
          if (removed.paired) trustChanged = true;
        }
        continue;
      }
      final meta = device.p2pMetadata;
      if (meta == null || meta['protocolVersion'] != 2) continue;
      final rawPort = meta['lanPort'];
      if (rawPort is! num) continue;
      final port = rawPort.toInt();
      if (port < 1 || port > 65535) continue;
      final pem = optionalSyncString(meta['certificatePem']);
      final pin = optionalSyncString(meta['certificateSha256'])?.toLowerCase();
      if (pem == null || pin == null) continue;
      if (localPin != null && localPin.isNotEmpty && pin == localPin) {
        final removed = _peersById.remove(device.id);
        if (removed != null) {
          peersChanged = true;
          if (removed.paired) trustChanged = true;
        }
        continue;
      }
      try {
        if (certificateFingerprint(pem) != pin) continue;
      } on FormatException {
        continue;
      }
      final rawHosts = meta['hosts'];
      final hosts = <String>[];
      if (rawHosts is List) {
        for (final entry in rawHosts) {
          if (entry is! String) continue;
          final trimmed = entry.trim();
          if (trimmed.isEmpty ||
              trimmed == '0.0.0.0' ||
              trimmed.startsWith('169.254.') ||
              hosts.contains(trimmed)) {
            continue;
          }
          hosts.add(trimmed);
          if (hosts.length >= 8) break;
        }
      }
      if (hosts.isEmpty) continue;
      for (final other in _peersById.entries.toList()) {
        if (other.key != device.id &&
            other.value.certificateSha256?.trim().toLowerCase() == pin) {
          final removed = _peersById.remove(other.key);
          if (removed != null) {
            peersChanged = true;
            if (removed.paired) trustChanged = true;
          }
        }
      }
      final receiveEnabled = meta['receiveEnabled'] != false;
      final rotationCapable = meta['rotationCapable'] == true;
      final existing = _peersById[device.id];
      final certChanged =
          existing == null ||
          !existing.paired ||
          existing.certificateSha256 != pin ||
          existing.certificatePem != pem;
      final endpointChanged =
          existing == null ||
          existing.host != hosts.first ||
          existing.httpPort != port ||
          existing.name != device.name ||
          !listEquals(existing.hosts, hosts) ||
          existing.receiveEnabled != receiveEnabled ||
          existing.rotationCapable != rotationCapable;
      if (!certChanged && !endpointChanged) continue;
      final next =
          (existing ??
                  LanPeer(
                    deviceId: device.id,
                    name: device.name,
                    platform: device.platform,
                    host: hosts.first,
                    hosts: List.unmodifiable(hosts),
                    httpPort: port,
                    paired: true,
                    receiveEnabled: receiveEnabled,
                    rotationCapable: rotationCapable,
                    online: false,
                    lastSeenUtc: nowUtc.toUtc(),
                    certificatePem: pem,
                    certificateSha256: pin,
                    needsRepair: false,
                  ))
              .copyWith(
                name: device.name,
                platform: device.platform,
                host: hosts.first,
                hosts: List.unmodifiable(hosts),
                httpPort: port,
                paired: true,
                receiveEnabled: receiveEnabled,
                rotationCapable: rotationCapable,
                certificatePem: pem,
                certificateSha256: pin,
                needsRepair: false,
              );
      _peersById[device.id] = next;
      peersChanged = true;
      if (certChanged) trustChanged = true;
    }
    if (peersChanged) {
      await store.savePeers(_peersById.values.toList(growable: false));
      onChanged();
    }
    return trustChanged;
  }

  void markPeersOffline(Set<String> ids) {
    final transitionedPaired = <String>{};
    var changed = false;
    for (final id in ids) {
      final existing = _peersById[id];
      if (existing != null && existing.online) {
        if (existing.paired) {
          transitionedPaired.add(id);
        }
        _peersById[id] = existing.copyWith(online: false);
        changed = true;
      }
    }
    if (changed) {
      onChanged();
    }
    if (transitionedPaired.isNotEmpty) {
      onPairedPeerOffline?.call(transitionedPaired);
    }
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
