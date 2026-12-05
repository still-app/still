import 'dart:async';

import '../../models/wallpaper_asset.dart';
import 'lan_transport.dart';
import 'models.dart';
import 'nat_traversal.dart';

/// Deterministic, zero-server leader election for coordinated rotation across
/// online paired peers.
///
/// Rules:
/// 1. Standalone (no online paired peers) -> local device leads.
/// 2. Active-User Wins: if the local user manually applied a wallpaper more
///    recently than the latest applied remote sync, local device leads.
/// 3. Deterministic tie-break: lexicographically smallest `deviceId` among
///    online paired participants leads, guaranteeing all peers agree without
///    any central server or extra round-trips.
String electRotationLeader({
  required String localDeviceId,
  required List<LanPeer> onlinePeers,
  DateTime? lastManualApplyUtc,
  DateTime? lastAppliedSyncUtc,
}) {
  final activePeers = onlinePeers
      .where((p) => p.paired && p.online && p.deviceId != localDeviceId)
      .toList(growable: false);
  if (activePeers.isEmpty) return localDeviceId;

  if (lastManualApplyUtc != null &&
      (lastAppliedSyncUtc == null ||
          lastManualApplyUtc.toUtc().isAfter(lastAppliedSyncUtc.toUtc()))) {
    return localDeviceId;
  }

  var leader = localDeviceId;
  for (final peer in activePeers) {
    if (peer.deviceId.compareTo(leader) < 0) {
      leader = peer.deviceId;
    }
  }
  return leader;
}

/// Returns true when every authorized remote cloud device is already reachable
/// directly over the local LAN/Overlay P2P mesh, allowing Cloud polling to drop
/// from aggressive 20s long-polling to ultra-light standby fallback.
bool isCloudCoveredByLanMesh({
  required bool lanEnabled,
  required bool lanRunning,
  required String localDeviceId,
  required Iterable<String> authorizedRemoteCloudDeviceIds,
  required List<LanPeer> onlinePairedLanPeers,
}) {
  if (!lanEnabled || !lanRunning) return false;
  final remoteCloudIds = authorizedRemoteCloudDeviceIds
      .where((id) => id != localDeviceId)
      .toSet();
  if (remoteCloudIds.isEmpty) return false;
  final onlineIds = {
    for (final p in onlinePairedLanPeers)
      if (p.paired && p.online && p.deviceId != localDeviceId) p.deviceId,
  };
  return remoteCloudIds.every(onlineIds.contains);
}

/// Pulls the freshest live desktop wallpaper snapshot from already-online paired
/// peers (cold-start / wake catch-up) over mTLS P2P with zero Cloud traffic.
Future<bool> catchUpLiveDesktopFromOnlinePeers({
  required String localDeviceId,
  required List<LanPeer> onlinePeers,
  required LanTransport lanTransport,
  required WallpaperAsset? Function() currentDesktopAsset,
  required Future<SyncEventReceipt> Function(
    WallpaperSyncEvent event,
    LanPeer sender,
  )
  receiveEvent,
  required DateTime Function() clock,
  SyncCancelToken? cancelToken,
}) async {
  final peers = onlinePeers
      .where((p) => p.paired && p.online && p.deviceId != localDeviceId)
      .toList();
  if (peers.isEmpty) return false;

  // Prefer peers with lowest measured RTT first.
  peers.sort((a, b) {
    final ra = lanTransport.lastRttForPeer(a.deviceId);
    final rb = lanTransport.lastRttForPeer(b.deviceId);
    if (ra == null && rb == null) return a.deviceId.compareTo(b.deviceId);
    if (ra == null) return 1;
    if (rb == null) return -1;
    return ra.compareTo(rb);
  });

  ({LanPeer peer, DateTime sentAtUtc, SyncWallpaperItem item})? freshest;
  for (final peer in peers) {
    if (cancelToken?.isCancelled == true) return false;
    try {
      final raw = await lanTransport.fetchLiveDesktop(
        peer: peer,
        cancelToken: cancelToken,
      );
      if (raw == null || raw['item'] is! Map) continue;
      final item = SyncWallpaperItem.fromJson(
        (raw['item']! as Map).cast<String, Object?>(),
      );
      final sentAt = raw['sentAtUtc'] is String
          ? DateTime.tryParse(raw['sentAtUtc']! as String)?.toUtc()
          : null;
      final effectiveSentAt = sentAt ?? clock().toUtc();
      if (freshest == null || effectiveSentAt.isAfter(freshest.sentAtUtc)) {
        freshest = (peer: peer, sentAtUtc: effectiveSentAt, item: item);
      }
    } on Object {
      // Peer offline or running older protocol without /v2/lan/desktop.
    }
  }
  if (freshest == null) return false;

  final localHash = currentDesktopAsset()?.contentHash?.toLowerCase();
  if (localHash != null &&
      localHash.isNotEmpty &&
      localHash == freshest.item.sha256.toLowerCase()) {
    return false;
  }

  final event = WallpaperSyncEvent(
    eventId:
        'catchup-${freshest.peer.deviceId}-${freshest.item.sha256.substring(0, 12)}-${freshest.sentAtUtc.microsecondsSinceEpoch}',
    originDeviceId: freshest.peer.deviceId,
    sentAtUtc: freshest.sentAtUtc,
    expiresAtUtc: clock().toUtc().add(const Duration(hours: 1)),
    intent: WallpaperSyncIntent.liveDesktop,
    targetMode: WallpaperSyncTargetMode.selectedDevices,
    targetDeviceIds: [localDeviceId],
    targetGroupIds: const [],
    items: [freshest.item],
  );
  final receipt = await receiveEvent(event, freshest.peer);
  return receipt.applyState == SyncApplyPhase.applied;
}

/// Attempts active UDP hole-punching against a peer's advertised reflexive
/// NAT endpoint if direct LAN/Overlay hosts failed.
Future<NatPunchResult?> attemptActiveNatPunch({
  required UdpNatTraversal natTraversal,
  required String localDeviceId,
  required String localCertPin,
  required String peerDeviceId,
  required NatEndpoint peerNatEndpoint,
}) {
  return natTraversal.punchPeer(
    remote: peerNatEndpoint,
    localDeviceId: localDeviceId,
    expectedPeerDeviceId: peerDeviceId,
    certPinPrefix: localCertPin.length >= 16
        ? localCertPin.substring(0, 16)
        : localCertPin,
  );
}
