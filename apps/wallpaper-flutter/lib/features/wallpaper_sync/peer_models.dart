import 'package:flutter/foundation.dart';

import 'lan_identity.dart';
import 'models.dart';

@immutable
class LanPeer {
  const LanPeer({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.host,
    required this.httpPort,
    required this.paired,
    required this.receiveEnabled,
    required this.online,
    required this.lastSeenUtc,
    this.hosts = const [],
    this.certificatePem,
    this.certificateSha256,
    this.needsRepair = false,
    this.rotationLeaderEligible = false,
  });

  factory LanPeer.fromStorageJson(Map<String, Object?> json) {
    final pem = optionalSyncString(json['certificatePem']);
    final pin = optionalSyncString(json['certificateSha256']);
    final secure =
        json['protocolVersion'] == 2 &&
        pem != null &&
        pin != null &&
        certificateFingerprint(pem) == pin;
    final primaryHost = requireSyncString(json, 'host');
    final parsedHosts = parseSyncStringList(json['hosts']);
    return LanPeer(
      deviceId: requireSyncString(json, 'deviceId'),
      name: requireSyncString(json, 'name'),
      platform: optionalSyncString(json['platform']) ?? 'unknown',
      host: primaryHost,
      httpPort: requireSyncInt(json, 'httpPort'),
      paired: secure && json['paired'] == true,
      receiveEnabled: json['receiveEnabled'] != false,
      online: false,
      lastSeenUtc: DateTime.parse(requireSyncString(json, 'lastSeenUtc'))
          .toUtc(),
      hosts: parsedHosts.isEmpty ? [primaryHost] : parsedHosts,
      certificatePem: secure ? pem : null,
      certificateSha256: secure ? pin : null,
      needsRepair: !secure || json['needsRepair'] == true,
      rotationLeaderEligible: json['rotationLeaderEligible'] == true,
    );
  }
  final String deviceId, name, platform, host;
  final List<String> hosts;
  final int httpPort;
  final bool paired,
      receiveEnabled,
      online,
      needsRepair,
      rotationLeaderEligible;
  final DateTime lastSeenUtc;
  final String? certificatePem, certificateSha256;

  List<String> get candidateHosts {
    final out = <String>[];
    void addHost(String value) {
      final trimmed = value.trim();
      if (trimmed.isEmpty || trimmed == '0.0.0.0' || out.contains(trimmed)) {
        return;
      }
      out.add(trimmed);
    }

    addHost(host);
    for (final entry in hosts) {
      addHost(entry);
    }
    return List.unmodifiable(out);
  }

  Map<String, Object?> toPublicSummary() => {
    'deviceId': deviceId,
    'name': name,
    'platform': platform,
    'host': host,
    if (hosts.isNotEmpty) 'hosts': hosts,
    'httpPort': httpPort,
    'paired': paired,
    'receiveEnabled': receiveEnabled,
    'online': online,
    'lastSeenUtc': lastSeenUtc.toUtc().toIso8601String(),
    'needsRepair': needsRepair,
    'rotationLeaderEligible': rotationLeaderEligible,
  };
  Map<String, Object?> toStorageJson() => {
    ...toPublicSummary(),
    'protocolVersion': 2,
    if (certificatePem != null) 'certificatePem': certificatePem,
    if (certificateSha256 != null) 'certificateSha256': certificateSha256,
  };
  LanPeer copyWith({
    String? name,
    String? platform,
    String? host,
    List<String>? hosts,
    int? httpPort,
    bool? paired,
    bool? receiveEnabled,
    bool? online,
    DateTime? lastSeenUtc,
    String? certificatePem,
    String? certificateSha256,
    bool? needsRepair,
    bool? rotationLeaderEligible,
  }) => LanPeer(
    deviceId: deviceId,
    name: name ?? this.name,
    platform: platform ?? this.platform,
    host: host ?? this.host,
    hosts: hosts ?? this.hosts,
    httpPort: httpPort ?? this.httpPort,
    paired: paired ?? this.paired,
    receiveEnabled: receiveEnabled ?? this.receiveEnabled,
    online: online ?? this.online,
    lastSeenUtc: lastSeenUtc ?? this.lastSeenUtc,
    certificatePem: certificatePem ?? this.certificatePem,
    certificateSha256: certificateSha256 ?? this.certificateSha256,
    needsRepair: needsRepair ?? this.needsRepair,
    rotationLeaderEligible:
        rotationLeaderEligible ?? this.rotationLeaderEligible,
  );
}

@immutable
class DeviceGroup {
  const DeviceGroup({
    required this.id,
    required this.name,
    required this.deviceIds,
  });

  factory DeviceGroup.fromJson(Map<String, Object?> json) => DeviceGroup(
    id:
        optionalSyncString(json['id']) ??
        optionalSyncString(json['groupId']) ??
        (throw const FormatException('Missing required string: id')),
    name: requireSyncString(json, 'name'),
    deviceIds: List.unmodifiable(parseSyncStringList(json['deviceIds'])),
  );

  final String id;
  final String name;
  final List<String> deviceIds;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'deviceIds': deviceIds,
  };
}

@immutable
class SyncTransferRecord {
  const SyncTransferRecord({
    required this.id,
    required this.eventId,
    required this.targetDeviceId,
    required this.targetLabel,
    required this.transport,
    required this.intent,
    required this.incoming,
    required this.itemCount,
    required this.bytesTransferred,
    required this.totalBytes,
    required this.transferPhase,
    required this.applyPhase,
    this.reason,
    required this.updatedAtUtc,
  });

  final String id;
  final String eventId;
  final String targetDeviceId;
  final String targetLabel;
  final SyncTransportKind transport;
  final WallpaperSyncIntent intent;
  final bool incoming;
  final int itemCount;
  final int bytesTransferred;
  final int totalBytes;
  final SyncTransferPhase transferPhase;
  final SyncApplyPhase applyPhase;
  final String? reason;
  final DateTime updatedAtUtc;

  double? get progress =>
      totalBytes > 0 ? (bytesTransferred / totalBytes).clamp(0.0, 1.0) : null;

  bool get canCancel =>
      transferPhase == SyncTransferPhase.pending ||
      transferPhase == SyncTransferPhase.uploading ||
      transferPhase == SyncTransferPhase.downloading;

  bool get canRetry =>
      !incoming &&
      (transferPhase == SyncTransferPhase.failed ||
          transferPhase == SyncTransferPhase.cancelled);

  SyncTransferRecord copyWith({
    int? bytesTransferred,
    int? totalBytes,
    SyncTransferPhase? transferPhase,
    SyncApplyPhase? applyPhase,
    String? reason,
    bool clearReason = false,
    DateTime? updatedAtUtc,
  }) => SyncTransferRecord(
    id: id,
    eventId: eventId,
    targetDeviceId: targetDeviceId,
    targetLabel: targetLabel,
    transport: transport,
    intent: intent,
    incoming: incoming,
    itemCount: itemCount,
    bytesTransferred: bytesTransferred ?? this.bytesTransferred,
    totalBytes: totalBytes ?? this.totalBytes,
    transferPhase: transferPhase ?? this.transferPhase,
    applyPhase: applyPhase ?? this.applyPhase,
    reason: clearReason ? null : reason ?? this.reason,
    updatedAtUtc: updatedAtUtc ?? this.updatedAtUtc,
  );
}
