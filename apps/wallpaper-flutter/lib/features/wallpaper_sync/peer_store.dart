import 'dart:convert';
import 'dart:io';

import '../../platform/portable_paths.dart';
import '../../platform/private_storage.dart';
import 'cloud_inbox.dart';
import 'lan_identity.dart';
import 'models.dart';

const maxProcessedEventIds = 512;

class PendingLiveDesktopOutbox {
  const PendingLiveDesktopOutbox({
    required this.assetId,
    required this.assetPath,
    this.sha256,
    required this.targetMode,
    this.targetDeviceIds = const [],
    this.targetGroupIds = const [],
    required this.enqueuedAtUtc,
    this.attempts = 0,
  });

  factory PendingLiveDesktopOutbox.fromJson(Map<String, Object?> json) {
    final rawMode = optionalSyncString(json['targetMode']);
    var mode = WallpaperSyncTargetMode.allAuthorized;
    if (rawMode != null) {
      try {
        mode = WallpaperSyncTargetMode.fromWire(rawMode);
      } on FormatException {
        mode = WallpaperSyncTargetMode.allAuthorized;
      }
    }
    return PendingLiveDesktopOutbox(
      assetId: requireSyncString(json, 'assetId'),
      assetPath: requireSyncString(json, 'assetPath'),
      sha256: optionalSyncString(json['sha256']),
      targetMode: mode,
      targetDeviceIds: _decodeStrings(json['targetDeviceIds']),
      targetGroupIds: _decodeStrings(json['targetGroupIds']),
      enqueuedAtUtc: DateTime.parse(requireSyncString(json, 'enqueuedAtUtc'))
          .toUtc(),
      attempts: optionalSyncInt(json['attempts']) ?? 0,
    );
  }

  final String assetId;
  final String assetPath;
  final String? sha256;
  final WallpaperSyncTargetMode targetMode;
  final List<String> targetDeviceIds;
  final List<String> targetGroupIds;
  final DateTime enqueuedAtUtc;
  final int attempts;

  PendingLiveDesktopOutbox withAttempts(int nextAttempts) =>
      PendingLiveDesktopOutbox(
        assetId: assetId,
        assetPath: assetPath,
        sha256: sha256,
        targetMode: targetMode,
        targetDeviceIds: targetDeviceIds,
        targetGroupIds: targetGroupIds,
        enqueuedAtUtc: enqueuedAtUtc,
        attempts: nextAttempts,
      );

  Map<String, Object?> toJson() => {
    'assetId': assetId,
    'assetPath': assetPath,
    if (sha256 != null) 'sha256': sha256,
    'targetMode': targetMode.wireName,
    'targetDeviceIds': targetDeviceIds,
    'targetGroupIds': targetGroupIds,
    'enqueuedAtUtc': enqueuedAtUtc.toUtc().toIso8601String(),
    'attempts': attempts,
  };
}

class WallpaperSyncPersistedState {
  const WallpaperSyncPersistedState({
    this.processedEventIds = const [],
    this.cloudEventCursor = 0,
    this.cloudInboxScope,
    this.cloudInbox = const [],
    this.lastAppliedSyncAtUtc,
    this.lastManualApplyAtUtc,
    this.localDeviceAlias,
    this.lanEnabled = false,
    this.lanPort,
    this.cloudEnabled = false,
    this.cloudEnabledExplicitlyDisabled = false,
    this.receiveEnabled = true,
    this.autoApplyLive = true,
    this.autoSendDesktop = true,
    this.syncAutomaticRotation = true,
    this.respectManualOverride = true,
    this.targetMode = WallpaperSyncTargetMode.allAuthorized,
    this.selectedDeviceIds = const [],
    this.selectedGroupIds = const [],
    this.pendingLiveDesktop,
  });

  factory WallpaperSyncPersistedState.fromJson(Map<String, Object?> json) {
    final rawIds = json['processedEventIds'];
    final ids = rawIds is List
        ? rawIds.whereType<String>().where((id) => id.isNotEmpty).toList()
        : <String>[];
    final cappedIds = ids.length > maxProcessedEventIds
        ? ids.sublist(ids.length - maxProcessedEventIds)
        : ids;
    final rawMode = json['targetMode'];
    var mode = WallpaperSyncTargetMode.allAuthorized;
    if (rawMode is String) {
      try {
        mode = WallpaperSyncTargetMode.fromWire(rawMode);
      } on FormatException {
        mode = WallpaperSyncTargetMode.allAuthorized;
      }
    }
    PendingLiveDesktopOutbox? outbox;
    if (json['pendingLiveDesktop'] is Map) {
      try {
        outbox = PendingLiveDesktopOutbox.fromJson(
          (json['pendingLiveDesktop'] as Map).cast<String, Object?>(),
        );
      } on FormatException {
        outbox = null;
      }
    }
    final rawPort = optionalSyncInt(json['lanPort']);
    final validPort =
        rawPort != null &&
            (rawPort == 0 || (rawPort >= 1024 && rawPort <= 65535))
        ? rawPort
        : null;
    return WallpaperSyncPersistedState(
      processedEventIds: List.unmodifiable(cappedIds),
      cloudEventCursor: json['cloudEventCursor'] is num
          ? (json['cloudEventCursor'] as num).toInt()
          : 0,
      cloudInboxScope: optionalSyncString(json['cloudInboxScope']),
      cloudInbox: List.unmodifiable(
        (json['cloudInbox'] as List? ?? const [])
            .take(maxCloudInboxEntries)
            .map(
              (entry) =>
                  CloudInboxEntry.fromJson(requireSyncMap(entry, 'inbox')),
            ),
      ),
      lastAppliedSyncAtUtc: json['lastAppliedSyncAtUtc'] is String
          ? DateTime.tryParse(json['lastAppliedSyncAtUtc'] as String)?.toUtc()
          : null,
      lastManualApplyAtUtc: json['lastManualApplyAtUtc'] is String
          ? DateTime.tryParse(json['lastManualApplyAtUtc'] as String)?.toUtc()
          : null,
      localDeviceAlias: json['localDeviceAlias'] is String
          ? json['localDeviceAlias'] as String
          : null,
      lanEnabled: json['lanEnabled'] == true,
      lanPort: validPort,
      cloudEnabled: json['cloudEnabled'] == true,
      cloudEnabledExplicitlyDisabled:
          json['cloudEnabledExplicitlyDisabled'] == true,
      receiveEnabled: json['receiveEnabled'] != false,
      autoApplyLive: json['autoApplyLive'] != false,
      autoSendDesktop: json['autoSendDesktop'] != false,
      syncAutomaticRotation: json['syncAutomaticRotation'] != false,
      respectManualOverride: json['respectManualOverride'] != false,
      targetMode: mode,
      selectedDeviceIds: _decodeStrings(json['selectedDeviceIds']),
      selectedGroupIds: _decodeStrings(json['selectedGroupIds']),
      pendingLiveDesktop: outbox,
    );
  }

  final List<String> processedEventIds;
  final int cloudEventCursor;
  final String? cloudInboxScope;
  final List<CloudInboxEntry> cloudInbox;
  final DateTime? lastAppliedSyncAtUtc;
  final DateTime? lastManualApplyAtUtc;
  final String? localDeviceAlias;
  final bool lanEnabled;
  final int? lanPort;
  final bool cloudEnabled;
  final bool cloudEnabledExplicitlyDisabled;
  final bool receiveEnabled;
  final bool autoApplyLive;
  final bool autoSendDesktop;
  final bool syncAutomaticRotation;
  final bool respectManualOverride;
  final WallpaperSyncTargetMode targetMode;
  final List<String> selectedDeviceIds;
  final List<String> selectedGroupIds;
  final PendingLiveDesktopOutbox? pendingLiveDesktop;

  bool hasProcessedEvent(String eventId) => processedEventIds.contains(eventId);

  WallpaperSyncPersistedState recordProcessedEvent(
    String eventId, {
    DateTime? appliedSyncAtUtc,
  }) {
    final next = List<String>.of(processedEventIds);
    next.remove(eventId);
    next.add(eventId);
    if (next.length > maxProcessedEventIds) {
      next.removeRange(0, next.length - maxProcessedEventIds);
    }
    final nextApplied =
        appliedSyncAtUtc != null &&
            (lastAppliedSyncAtUtc == null ||
                appliedSyncAtUtc.isAfter(lastAppliedSyncAtUtc!))
        ? appliedSyncAtUtc.toUtc()
        : lastAppliedSyncAtUtc;
    return copyWith(
      processedEventIds: List.unmodifiable(next),
      lastAppliedSyncAtUtc: nextApplied,
    );
  }

  WallpaperSyncPersistedState copyWith({
    List<String>? processedEventIds,
    int? cloudEventCursor,
    String? cloudInboxScope,
    List<CloudInboxEntry>? cloudInbox,
    DateTime? lastAppliedSyncAtUtc,
    DateTime? lastManualApplyAtUtc,
    String? localDeviceAlias,
    bool clearLocalDeviceAlias = false,
    bool? lanEnabled,
    int? lanPort,
    bool? cloudEnabled,
    bool? cloudEnabledExplicitlyDisabled,
    bool? receiveEnabled,
    bool? autoApplyLive,
    bool? autoSendDesktop,
    bool? syncAutomaticRotation,
    bool? respectManualOverride,
    WallpaperSyncTargetMode? targetMode,
    List<String>? selectedDeviceIds,
    List<String>? selectedGroupIds,
    PendingLiveDesktopOutbox? pendingLiveDesktop,
    bool clearPendingLiveDesktop = false,
  }) => WallpaperSyncPersistedState(
    processedEventIds: processedEventIds ?? this.processedEventIds,
    cloudEventCursor: cloudEventCursor ?? this.cloudEventCursor,
    cloudInboxScope: cloudInboxScope ?? this.cloudInboxScope,
    cloudInbox: cloudInbox ?? this.cloudInbox,
    lastAppliedSyncAtUtc: lastAppliedSyncAtUtc ?? this.lastAppliedSyncAtUtc,
    lastManualApplyAtUtc: lastManualApplyAtUtc ?? this.lastManualApplyAtUtc,
    localDeviceAlias: clearLocalDeviceAlias
        ? null
        : localDeviceAlias ?? this.localDeviceAlias,
    lanEnabled: lanEnabled ?? this.lanEnabled,
    lanPort: lanPort ?? this.lanPort,
    cloudEnabled: cloudEnabled ?? this.cloudEnabled,
    cloudEnabledExplicitlyDisabled:
        cloudEnabledExplicitlyDisabled ?? this.cloudEnabledExplicitlyDisabled,
    receiveEnabled: receiveEnabled ?? this.receiveEnabled,
    autoApplyLive: autoApplyLive ?? this.autoApplyLive,
    autoSendDesktop: autoSendDesktop ?? this.autoSendDesktop,
    syncAutomaticRotation: syncAutomaticRotation ?? this.syncAutomaticRotation,
    respectManualOverride: respectManualOverride ?? this.respectManualOverride,
    targetMode: targetMode ?? this.targetMode,
    selectedDeviceIds: selectedDeviceIds ?? this.selectedDeviceIds,
    selectedGroupIds: selectedGroupIds ?? this.selectedGroupIds,
    pendingLiveDesktop: clearPendingLiveDesktop
        ? null
        : pendingLiveDesktop ?? this.pendingLiveDesktop,
  );

  Map<String, Object?> toJson() => {
    'schemaVersion': wallpaperSyncSchemaVersion,
    'processedEventIds': processedEventIds,
    'cloudEventCursor': cloudEventCursor,
    if (cloudInboxScope != null) 'cloudInboxScope': cloudInboxScope,
    'cloudInbox': cloudInbox.map((entry) => entry.toJson()).toList(),
    if (lastAppliedSyncAtUtc != null)
      'lastAppliedSyncAtUtc': lastAppliedSyncAtUtc!.toUtc().toIso8601String(),
    if (lastManualApplyAtUtc != null)
      'lastManualApplyAtUtc': lastManualApplyAtUtc!.toUtc().toIso8601String(),
    if (localDeviceAlias != null) 'localDeviceAlias': localDeviceAlias,
    'lanEnabled': lanEnabled,
    if (lanPort != null) 'lanPort': lanPort,
    'cloudEnabled': cloudEnabled,
    'cloudEnabledExplicitlyDisabled': cloudEnabledExplicitlyDisabled,
    'receiveEnabled': receiveEnabled,
    'autoApplyLive': autoApplyLive,
    'autoSendDesktop': autoSendDesktop,
    'syncAutomaticRotation': syncAutomaticRotation,
    'respectManualOverride': respectManualOverride,
    'targetMode': targetMode.wireName,
    'selectedDeviceIds': selectedDeviceIds,
    'selectedGroupIds': selectedGroupIds,
    if (pendingLiveDesktop != null)
      'pendingLiveDesktop': pendingLiveDesktop!.toJson(),
  };
}

class WallpaperSyncPeerStore {
  WallpaperSyncPeerStore({required this.paths});

  final PortablePaths paths;
  int _writeSeq = 0;
  Future<void> _writes = Future.value();
  String? localCertificateSha256;
  Future<void> drain() => _writes;

  String get peersFilePath =>
      '${paths.permissions}${Platform.pathSeparator}wallpaper-sync-peers.json';

  String get stateFilePath =>
      '${paths.sync}${Platform.pathSeparator}wallpaper-sync-state.json';

  String get groupsFilePath =>
      '${paths.sync}${Platform.pathSeparator}wallpaper-sync-groups.json';

  Future<List<LanPeer>> loadPeers() async {
    final text = await readPrivateText(peersFilePath);
    if (text == null) return const [];
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return const [];
      localCertificateSha256 = optionalSyncString(
        decoded['localCertificateSha256'],
      );
      final rawPeers = decoded['peers'];
      if (rawPeers is! List) return const [];
      final peers = <LanPeer>[];
      for (final entry in rawPeers) {
        if (entry is Map) {
          try {
            peers.add(LanPeer.fromStorageJson(entry.cast<String, Object?>()));
          } on FormatException {
            // Skip malformed peer record rather than breaking all peers.
          }
        }
      }
      return List.unmodifiable(peers);
    } on Object {
      return const [];
    }
  }

  Future<void> savePeers(List<LanPeer> peers) async {
    await ensurePrivateDirectory(paths.permissions);
    final payload = {
      'schemaVersion': wallpaperSyncSchemaVersion,
      if (localCertificateSha256 != null)
        'localCertificateSha256': localCertificateSha256,
      'peers': peers
          .where((peer) => peer.paired || peer.needsRepair)
          .map((peer) => peer.toStorageJson())
          .toList(growable: false),
    };
    await _atomicWritePrivateJson(peersFilePath, payload);
  }

  Future<WallpaperSyncPersistedState> loadState() async {
    final text = await readPrivateText(stateFilePath);
    if (text == null) return const WallpaperSyncPersistedState();
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return const WallpaperSyncPersistedState();
      return WallpaperSyncPersistedState.fromJson(
        decoded.cast<String, Object?>(),
      );
    } on Object {
      return const WallpaperSyncPersistedState();
    }
  }

  Future<void> saveState(WallpaperSyncPersistedState state) async {
    await Directory(paths.sync).create(recursive: true);
    await _atomicWritePrivateJson(stateFilePath, state.toJson());
  }

  Future<List<DeviceGroup>> loadGroups() async {
    final text = await readPrivateText(groupsFilePath);
    if (text == null) return const [];
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return const [];
      final rawGroups = decoded['groups'];
      if (rawGroups is! List) return const [];
      final groups = <DeviceGroup>[];
      for (final entry in rawGroups) {
        if (entry is Map) {
          try {
            groups.add(DeviceGroup.fromJson(entry.cast<String, Object?>()));
          } on FormatException {
            // Skip malformed group record.
          }
        }
      }
      return List.unmodifiable(groups);
    } on Object {
      return const [];
    }
  }

  Future<void> saveGroups(List<DeviceGroup> groups) async {
    await Directory(paths.sync).create(recursive: true);
    final payload = {
      'schemaVersion': wallpaperSyncSchemaVersion,
      'groups': groups.map((g) => g.toJson()).toList(growable: false),
    };
    await _atomicWritePrivateJson(groupsFilePath, payload);
  }

  String get pairingFilePath =>
      '${paths.permissions}${Platform.pathSeparator}wallpaper-sync-pairing-v2.json';

  Future<Map<String, Object?>> loadPairing() async {
    final text = await readPrivateText(pairingFilePath);
    if (text == null) return const {};
    final value = jsonDecode(text);
    if (value is! Map) throw const FormatException('Invalid pairing state');
    return value.cast<String, Object?>();
  }

  Future<String?> existingLocalFingerprint() async {
    final path =
        '${paths.permissions}${Platform.pathSeparator}wallpaper-sync-identity-v2${Platform.pathSeparator}certificate.pem';
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file)
      return null;
    try {
      return certificateFingerprint(await File(path).readAsString());
    } on FormatException {
      return null;
    }
  }

  Future<void> savePairing(Map<String, Object?> value) async {
    await ensurePrivateDirectory(paths.permissions);
    await _atomicWritePrivateJson(pairingFilePath, value);
  }

  Future<String?> readPrivateText(String path) async {
    await _recoverInterruptedWrite(File(path));
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) {
      throw FileSystemException(
        'Private sync file must be a regular file',
        path,
      );
    }
    return File(path).readAsString();
  }

  Future<void> _atomicWritePrivateJson(
    String path,
    Map<String, Object?> payload,
  ) {
    final write = _writes.then((_) => _writePrivateJson(path, payload));
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return write;
  }

  Future<void> _writePrivateJson(
    String path,
    Map<String, Object?> payload,
  ) async {
    final target = File(path);
    final suffix =
        '$pid-${DateTime.now().microsecondsSinceEpoch}-${_writeSeq++}';
    final temp = File('$path.$suffix.tmp');
    final backup = File('$path.bak');
    final content = '${jsonEncode(payload)}\n';
    await writePrivateText(temp.path, content);
    var hadPrevious = false;
    try {
      if (await target.exists()) {
        if (await backup.exists()) await backup.delete();
        await target.rename(backup.path);
        hadPrevious = true;
      }
      await temp.rename(target.path);
      await protectPrivateFile(target.path, missingOk: false);
      if (hadPrevious && await backup.exists()) {
        await backup.delete();
      }
    } on Object {
      if (hadPrevious && await backup.exists() && !await target.exists()) {
        await backup.rename(target.path);
      }
      rethrow;
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> _recoverInterruptedWrite(File target) async {
    final backup = File('${target.path}.bak');
    if (!await target.exists() && await backup.exists()) {
      await backup.rename(target.path);
    }
  }
}

List<String> _decodeStrings(Object? raw) {
  if (raw is! List) return const [];
  return List.unmodifiable(raw.whereType<String>().where((v) => v.isNotEmpty));
}
