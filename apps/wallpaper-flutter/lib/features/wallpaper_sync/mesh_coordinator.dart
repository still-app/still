import 'dart:async';
import 'dart:convert';

import '../../models/wallpaper_asset.dart';
import '../../services/sync/models.dart';
import 'lan_transport.dart';
import 'models.dart';
import 'nat_traversal.dart';
import 'outbound_outbox.dart';
import 'peer_directory.dart';
import 'peer_store.dart';
import 'runtime.dart';

/// Deterministic, zero-server leader election for coordinated rotation across
/// online paired peers.
///
/// Rules:
/// 1. Standalone (no online paired peers) -> local device leads.
/// 2. Deterministic consensus: lexicographically smallest `deviceId` among
///    `{localDeviceId} ∪ onlinePairedPeers` leads, guaranteeing all peers
///    converge on the same leader without split-brain or server coordination.
///    Manual desktop changes defer rotation timers rather than diverging the
///    leader across devices.
String electRotationLeader({
  required String localDeviceId,
  required List<LanPeer> onlinePeers,
}) {
  final activePeers = onlinePeers
      .where(
        (p) =>
            p.paired &&
            p.online &&
            p.rotationCapable &&
            p.deviceId != localDeviceId,
      )
      .toList(growable: false);
  if (activePeers.isEmpty) return localDeviceId;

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
      if (!isValidSha256Hex(item.sha256)) continue;
      final sentAt = raw['sentAtUtc'] is String
          ? DateTime.tryParse(raw['sentAtUtc']! as String)?.toUtc()
          : null;
      final effectiveSentAt =
          sentAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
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

  final sha = freshest.item.sha256.toLowerCase();
  final shaPrefix = sha.length >= 12 ? sha.substring(0, 12) : sha;
  final event = WallpaperSyncEvent(
    eventId:
        'catchup-${freshest.peer.deviceId}-$shaPrefix-${freshest.sentAtUtc.microsecondsSinceEpoch}',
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

String _pinPrefix(String sha256) =>
    sha256.length >= 16 ? sha256.substring(0, 16) : sha256;

/// Attempts active UDP hole-punching against a peer's advertised reflexive
/// NAT endpoint if direct LAN/Overlay hosts failed.
Future<NatPunchResult?> attemptActiveNatPunch({
  required UdpNatTraversal natTraversal,
  required String localDeviceId,
  required String localCertPin,
  required String peerDeviceId,
  required String expectedPeerCertPin,
  required NatEndpoint peerNatEndpoint,
}) {
  return natTraversal.punchPeer(
    remote: peerNatEndpoint,
    localDeviceId: localDeviceId,
    expectedPeerDeviceId: peerDeviceId,
    certPinPrefix: _pinPrefix(localCertPin),
    expectedPeerCertPinPrefix: _pinPrefix(expectedPeerCertPin),
  );
}

/// Coordinates active LAN/Overlay probing, Cloud-gated STUN/NAT hole-punching,
/// cold-start P2P catch-up, local P2P metadata assembly, and automatic leader
/// resolution so [WallpaperSyncController] stays focused and modular.
class WallpaperSyncMeshCoordinator {
  WallpaperSyncMeshCoordinator({
    required this.deviceId,
    required this.isActive,
    required this.isDisposed,
    required this.isRotationCapable,
    required this.state,
    required this.runtime,
    required this.directory,
    required this.outbox,
    required this.currentDesktopAsset,
    required this.cloudDevices,
    required this.onChanged,
    required this.onP2pMetadataChanged,
    required this.clock,
  });

  final String Function() deviceId;
  final bool Function() isActive;
  final bool Function() isDisposed;
  final bool Function() isRotationCapable;
  final WallpaperSyncPersistedState Function() state;
  final WallpaperSyncRuntime runtime;
  final WallpaperSyncPeerDirectory directory;
  final WallpaperSyncOutboundOutbox outbox;
  final WallpaperAsset? Function() currentDesktopAsset;
  final List<SyncDevice> Function() cloudDevices;
  final void Function() onChanged;
  final void Function() onP2pMetadataChanged;
  final DateTime Function() clock;

  bool _probingPeers = false;
  bool _catchingUpFromPeers = false;
  final Map<String, NatEndpoint> _peerNatEndpoints = {};

  List<LanPeer> get onlinePairedLanPeers {
    final localId = deviceId();
    return List.unmodifiable(
      directory.lanPeers.where(
        (p) => p.paired && p.online && p.deviceId != localId,
      ),
    );
  }

  String get activeRotationLeaderId {
    final s = state();
    final localId = deviceId();
    if (!isActive() ||
        !s.receiveEnabled ||
        !s.autoApplyLive ||
        !s.syncAutomaticRotation) {
      return localId;
    }
    return electRotationLeader(
      localDeviceId: localId,
      onlinePeers: onlinePairedLanPeers,
    );
  }

  String? get activeRotationLeaderName {
    final leaderId = activeRotationLeaderId;
    if (leaderId == deviceId()) return null;
    for (final peer in onlinePairedLanPeers) {
      if (peer.deviceId == leaderId) return peer.name;
    }
    return null;
  }

  bool isLanMeshCoveringCloud() => isCloudCoveredByLanMesh(
    lanEnabled: state().lanEnabled,
    lanRunning: runtime.lanTransport.running,
    localDeviceId: deviceId(),
    authorizedRemoteCloudDeviceIds: cloudDevices().map((d) => d.id),
    onlinePairedLanPeers: onlinePairedLanPeers,
  );

  Future<void> probePairedPeers() async {
    final s = state();
    if (isDisposed() ||
        !isActive() ||
        !s.lanEnabled ||
        !runtime.lanTransport.running ||
        _probingPeers) {
      return;
    }
    final peers = directory.lanPeers
        .where((p) => p.paired && p.candidateHosts.isNotEmpty)
        .toList(growable: false);
    if (peers.isEmpty) {
      runtime.discovery.solicitNow();
      return;
    }
    runtime.discovery.solicitNow(
      unicastHosts: peers.expand((p) => p.candidateHosts),
    );
    _probingPeers = true;
    var anyBecameOnline = false;
    final wentOffline = <String>{};
    try {
      await Future.wait(
        peers.map((peer) async {
          final reachable = await runtime.lanTransport.probePeer(peer);
          if (isDisposed() || !isActive()) return;
          if (reachable) {
            if (!peer.online) anyBecameOnline = true;
            directory.mergeDiscoveredPeer(
              peer.copyWith(online: true, lastSeenUtc: clock().toUtc()),
            );
            return;
          }
          if (await _tryNatPunchAndProbe(peer)) {
            if (!peer.online) anyBecameOnline = true;
            return;
          }
          if (peer.online) {
            wentOffline.add(peer.deviceId);
          }
        }),
      );
      if (wentOffline.isNotEmpty && !isDisposed()) {
        directory.markPeersOffline(wentOffline);
        runtime.wakeCloudPollLoop();
      }
      if (anyBecameOnline && !isDisposed() && isActive()) {
        unawaited(catchUpFromOnlinePeers());
      }
    } finally {
      _probingPeers = false;
    }
  }

  Future<bool> _tryNatPunchAndProbe(LanPeer peer) async {
    final s = state();
    if (!s.cloudEnabled || runtime.cloudTransport?.available != true) {
      return false;
    }
    final peerNat = _peerNatEndpoints[peer.deviceId];
    final localPin = runtime.lanTransport.localCertificateSha256;
    final peerPin = peer.certificateSha256;
    if (peerNat == null ||
        localPin == null ||
        peerPin == null ||
        peerPin.isEmpty) {
      return false;
    }
    final punch = await attemptActiveNatPunch(
      natTraversal: runtime.natTraversal,
      localDeviceId: deviceId(),
      localCertPin: localPin,
      peerDeviceId: peer.deviceId,
      expectedPeerCertPin: peerPin,
      peerNatEndpoint: peerNat,
    );
    if (punch == null || !punch.succeeded || isDisposed() || !isActive()) {
      return false;
    }
    final punchedHosts = <String>[
      punch.remoteHost,
      ...peer.candidateHosts.where((h) => h != punch.remoteHost),
    ];
    final candidatePeer = peer.copyWith(
      host: punch.remoteHost,
      hosts: List.unmodifiable(punchedHosts),
    );
    final tcpReachable = await runtime.lanTransport.probePeer(candidatePeer);
    if (!tcpReachable || isDisposed() || !isActive()) return false;
    directory.mergeDiscoveredPeer(
      candidatePeer.copyWith(online: true, lastSeenUtc: clock().toUtc()),
    );
    return true;
  }

  /// Strictly gated on both `lanEnabled` and `cloudEnabled` (with Cloud
  /// transport available) so LAN-only users never contact external STUN servers.
  Future<NatEndpoint?> discoverNatEndpoint() async {
    final s = state();
    if (isDisposed() ||
        !isActive() ||
        !s.lanEnabled ||
        !s.cloudEnabled ||
        runtime.cloudTransport?.available != true) {
      return null;
    }
    final previous = runtime.natTraversal.reflexiveEndpoint;
    final ep = await runtime.natTraversal.discoverReflexiveEndpoint();
    if (ep != null && !isDisposed()) {
      final changed =
          previous == null ||
          previous.host != ep.host ||
          previous.port != ep.port;
      onChanged();
      if (changed) onP2pMetadataChanged();
    }
    return ep;
  }

  Future<bool> catchUpFromOnlinePeers() async {
    final s = state();
    if (isDisposed() ||
        !isActive() ||
        !s.lanEnabled ||
        !s.receiveEnabled ||
        !s.autoApplyLive ||
        !runtime.lanTransport.running ||
        _catchingUpFromPeers) {
      return false;
    }
    final peers = onlinePairedLanPeers;
    if (peers.isEmpty) return false;
    _catchingUpFromPeers = true;
    try {
      return await catchUpLiveDesktopFromOnlinePeers(
        localDeviceId: deviceId(),
        onlinePeers: peers,
        lanTransport: runtime.lanTransport,
        currentDesktopAsset: currentDesktopAsset,
        receiveEvent: runtime.receiveLanEvent,
        clock: clock,
      );
    } finally {
      _catchingUpFromPeers = false;
    }
  }

  Map<String, Object?>? buildLocalP2pMetadata() {
    if (!runtime.lanTransport.running) return null;
    final port = runtime.lanTransport.boundPort;
    final pem = runtime.lanTransport.localCertificatePem;
    final pin = runtime.lanTransport.localCertificateSha256;
    if (port == null || port <= 0 || pem == null || pin == null) return null;
    final hosts = List<String>.of(runtime.advertisedLanHosts);
    final natEp = state().cloudEnabled
        ? runtime.natTraversal.reflexiveEndpoint
        : null;
    Map<String, Object?> payload(List<String> hostSlice) => {
      'protocolVersion': 2,
      'lanPort': port,
      'hosts': hostSlice,
      'certificatePem': pem,
      'certificateSha256': pin,
      'receiveEnabled': state().receiveEnabled,
      'rotationCapable': isRotationCapable(),
      if (natEp != null) 'natEndpoint': natEp.toJson(),
    };
    while (hosts.length > 1 &&
        utf8.encode(jsonEncode(payload(hosts))).length > 4000) {
      hosts.removeLast();
    }
    final candidate = payload(hosts);
    if (utf8.encode(jsonEncode(candidate)).length > 4096) return null;
    return candidate;
  }

  Future<void> ingestCloudDevices(List<SyncDevice> devices) async {
    if (isDisposed() || devices.isEmpty) return;
    final localId = deviceId();
    for (final d in devices) {
      if (d.revoked || d.id == localId) {
        _peerNatEndpoints.remove(d.id);
        continue;
      }
      final ep = NatEndpoint.tryFromJson(d.p2pMetadata?['natEndpoint']);
      if (ep != null) _peerNatEndpoints[d.id] = ep;
    }
    final trustChanged = await directory.upsertCloudP2pPeers(
      localDeviceId: localId,
      devices: devices,
      nowUtc: clock().toUtc(),
    );
    if (isDisposed()) return;
    if (!isLanMeshCoveringCloud()) {
      runtime.wakeCloudPollLoop();
    }
    if (trustChanged && isActive() && state().lanEnabled) {
      await runtime.lanTransport.refreshTrustedPeers();
      unawaited(probePairedPeers());
    }
  }

  void _requireLan() {
    if (!isActive() || !state().lanEnabled) {
      throw const LanTransportException('lan_sync_disabled');
    }
  }

  Future<String> createLanPairingRequest() {
    _requireLan();
    return runtime.tasks.run((token) async {
      final request = await runtime.lanTransport.createPairingRequest();
      token.throwIfCancelled();
      return request;
    });
  }

  Future<String> acceptLanPairingRequest(String text) {
    _requireLan();
    return runtime.tasks.run((token) async {
      final invitation = await runtime.lanTransport.acceptPairingRequest(text);
      token.throwIfCancelled();
      return invitation;
    });
  }

  Future<LanPeer> completeLanPairing(String text) {
    _requireLan();
    return runtime.tasks.run((token) async {
      final peer = await runtime.lanTransport.completePairing(text);
      token.throwIfCancelled();
      onChanged();
      return peer;
    });
  }

  Future<void> unpairLanPeer(String peerDeviceId) async {
    final peer = directory.lookupPeer(peerDeviceId);
    if (peer == null) return;
    if (!runtime.lanTransport.running || !peer.paired) {
      await directory.unpairPeer(peerDeviceId);
      runtime.wakeCloudPollLoop();
      return;
    }
    await runtime.tasks.run((_) => runtime.lanTransport.revokePeer(peer));
    runtime.wakeCloudPollLoop();
  }

  Future<void> cancelLanPairing(String requestId) async {
    if (!runtime.lanTransport.running) return;
    await runtime.tasks.run(
      (_) => runtime.lanTransport.cancelPairing(requestId),
    );
  }

  /// Dispatches [assets] over LAN peers first and falls back to Cloud only for
  /// authorized remote targets not already acknowledged over LAN.
  Future<List<SyncTransferRecord>> sendAssets({
    required List<WallpaperAsset> assets,
    required WallpaperSyncIntent intent,
    required WallpaperSyncTargetMode targetMode,
    required List<String> targetDeviceIds,
    required List<String> targetGroupIds,
    SyncCancelToken? cancelToken,
    bool persistFailureToOutbox = false,
    int existingOutboxAttempts = 0,
  }) async {
    if (!isActive()) {
      throw StateError('Wallpaper sync is disabled');
    }
    final event = await runtime.dispatcher.buildEvent(
      assets: assets,
      intent: intent,
      targetMode: targetMode,
      targetDeviceIds: targetDeviceIds,
      targetGroupIds: targetGroupIds,
    );
    if (intent == WallpaperSyncIntent.liveDesktop) {
      runtime.noteLiveDesktopEffectiveAt(event.sentAtUtc);
    }
    cancelToken?.throwIfCancelled();

    final s = state();
    final localId = deviceId();
    final results = <SyncTransferRecord>[];
    final lanPeers = s.lanEnabled
        ? directory
              .resolveLanTargets(
                localDeviceId: localId,
                mode: targetMode,
                selectedDeviceIds: targetDeviceIds,
                selectedGroupIds: targetGroupIds,
              )
              .toList(growable: false)
        : const <LanPeer>[];
    if (lanPeers.isNotEmpty) {
      results.addAll(
        await Future.wait(
          lanPeers.map(
            (peer) => runtime.dispatcher.dispatchLan(
              peer,
              event,
              cancelToken: cancelToken,
            ),
          ),
        ),
      );
    }

    final lanAckedIds = <String>{
      for (final r in results)
        if (r.transport == SyncTransportKind.lan &&
            (r.transferPhase == SyncTransferPhase.receivedVerified ||
                r.transferPhase == SyncTransferPhase.reusedLocal))
          r.targetDeviceId,
    };
    final activeCloudDevices = cloudDevices();
    final targetCloudIds = directory.resolveAuthorizedTargetIds(
      localDeviceId: localId,
      mode: targetMode,
      selectedDeviceIds: targetDeviceIds,
      selectedGroupIds: targetGroupIds,
      authorizedIds: activeCloudDevices.map((d) => d.id),
    );
    final allTargetsAckedOverLan =
        lanAckedIds.isNotEmpty &&
        targetCloudIds.isNotEmpty &&
        targetCloudIds.every(lanAckedIds.contains);
    final hasEmptyExplicitSelection =
        (targetMode == WallpaperSyncTargetMode.selectedDevices &&
            targetDeviceIds.isEmpty) ||
        (targetMode == WallpaperSyncTargetMode.deviceGroups &&
            targetGroupIds.isEmpty);
    final hasNoAuthorizedCloudTargets =
        activeCloudDevices.isNotEmpty && targetCloudIds.isEmpty;

    if (s.cloudEnabled &&
        runtime.cloudTransport?.available == true &&
        !allTargetsAckedOverLan &&
        !hasEmptyExplicitSelection &&
        !hasNoAuthorizedCloudTargets) {
      cancelToken?.throwIfCancelled();
      results.add(
        await runtime.dispatcher.dispatchCloud(event, cancelToken: cancelToken),
      );
    }

    if (intent == WallpaperSyncIntent.liveDesktop &&
        persistFailureToOutbox &&
        !(cancelToken?.isCancelled ?? false)) {
      await outbox.reconcileAfterDispatch(
        asset: assets.first,
        sha256: event.items.first.sha256,
        targetMode: targetMode,
        targetDeviceIds: targetDeviceIds,
        targetGroupIds: targetGroupIds,
        results: results,
        hasOfflinePairedLan:
            s.lanEnabled &&
            directory.lanPeers.any((p) => p.paired && !p.online),
        existingAttempts: existingOutboxAttempts,
      );
    }
    return results;
  }
}
