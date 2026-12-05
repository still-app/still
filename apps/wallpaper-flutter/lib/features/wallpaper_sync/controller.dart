import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../models/wallpaper_asset.dart';
import '../../platform/portable_paths.dart';
import '../../services/download_policy.dart';
import '../../services/sync/models.dart';
import 'byos_storage.dart';
import 'cloud_inbox.dart';
import 'cloud_transport.dart';
import 'inbound_coordinator.dart';
import 'lan_identity.dart';
import 'lan_transport.dart';
import 'mesh_coordinator.dart';
import 'models.dart';
import 'nat_traversal.dart';
import 'outbound_outbox.dart';
import 'peer_directory.dart';
import 'peer_store.dart';
import 'receiver.dart';
import 'runtime.dart';

export 'outbound_outbox.dart' show defaultOutboxBackoffSchedule;

class WallpaperSyncController extends ChangeNotifier {
  WallpaperSyncController({
    required this.paths,
    String? deviceId,
    String Function()? deviceIdProvider,
    required List<WallpaperAsset> Function() assets,
    required WallpaperAsset? Function() currentDesktopAsset,
    required ImportSyncedFileCallback importFile,
    required ApplySyncedDesktopCallback applySyncedDesktop,
    required SetSyncedFavoriteCallback setFavorite,
    WallpaperSyncCloudAuth? cloudAuth,
    DownloadPolicy? downloadPolicy,
    Future<LanTlsIdentity> Function()? identityProvider,
    DateTime? Function()? lastManualApplyUtc,
    bool pluginEnabled = true,
    String? deviceName,
    String lanBindHost = '0.0.0.0',
    int lanBindPort = 0,
    bool enableLanDiscovery = true,
    String lanMulticastAddress = defaultLanMulticastAddress,
    int lanDiscoveryPort = defaultLanDiscoveryPort,
    Duration cloudPollInterval = const Duration(seconds: 20),
    Duration cloudLongPollWait = const Duration(seconds: 20),
    bool startCloudPollImmediately = false,
    Duration autoSendDebounce = const Duration(milliseconds: 1500),
    List<Duration> outboxBackoffSchedule = defaultOutboxBackoffSchedule,
    DateTime Function()? clock,
  }) : assert(
         deviceId != null || deviceIdProvider != null || cloudAuth != null,
       ),
       _staticDeviceId = deviceId,
       _deviceIdProvider = deviceIdProvider,
       _assets = assets,
       _currentDesktopAsset = currentDesktopAsset,
       _cloudAuth = cloudAuth,
       _downloadPolicy = downloadPolicy,
       _externalLastManualApplyUtc = lastManualApplyUtc,
       _pluginEnabled = pluginEnabled,
       _fallbackDeviceName =
           deviceName ?? WallpaperSyncRuntime.defaultDeviceName(),
       _defaultLanBindPort = lanBindPort,
       _clock = clock ?? DateTime.now,
       store = WallpaperSyncPeerStore(paths: paths),
       byosStore = ByosStorageStore(paths: paths) {
    _directory = WallpaperSyncPeerDirectory(
      store: store,
      onChanged: _safeNotify,
      onPairedPeerOnline: _handlePairedPeerOnline,
    );
    _outbox = WallpaperSyncOutboundOutbox(
      autoSendDebounce: autoSendDebounce,
      backoffSchedule: outboxBackoffSchedule,
      isActive: () => _pluginEnabled && !_suspended,
      hasAvailableTransport: () =>
          _state.lanEnabled ||
          (_state.cloudEnabled && _runtime.cloudTransport?.available == true),
      listAssets: _assets,
      state: () => _state,
      updateState: _updateState,
      sendLiveAsset:
          ({
            required asset,
            required targetMode,
            required targetDeviceIds,
            required targetGroupIds,
            cancelToken,
            existingOutboxAttempts = 0,
          }) => _sendAssets(
            assets: [asset],
            intent: WallpaperSyncIntent.liveDesktop,
            targetMode: targetMode,
            targetDeviceIds: targetDeviceIds,
            targetGroupIds: targetGroupIds,
            cancelToken: cancelToken,
            persistFailureToOutbox: true,
            existingOutboxAttempts: existingOutboxAttempts,
          ),
      onChanged: _safeNotify,
      clock: _clock,
    );
    _runtime = WallpaperSyncRuntime(
      paths: paths,
      deviceIdProvider: () => this.deviceId,
      lanBindHost: lanBindHost,
      lanBindPortProvider: () => _state.lanPort ?? _defaultLanBindPort,
      enableLanDiscovery: enableLanDiscovery,
      lanMulticastAddress: lanMulticastAddress,
      lanDiscoveryPort: lanDiscoveryPort,
      cloudPollInterval: cloudPollInterval,
      cloudLongPollWait: cloudLongPollWait,
      startCloudPollImmediately: startCloudPollImmediately,
      cloudAuth: cloudAuth,
      directory: _directory,
      listAssets: _assets,
      activeDesktopAsset: _currentDesktopAsset,
      localName: () => _state.localDeviceAlias ?? _fallbackDeviceName,
      isPluginActive: () => _pluginEnabled && !_suspended,
      isReceiveEnabled: () => _state.receiveEnabled,
      isAutoApplyLiveEnabled: () => _state.autoApplyLive,
      isRespectManualOverrideEnabled: () => _state.respectManualOverride,
      lastManualApplyUtc: () => effectiveLastManualApplyUtc,
      lastAppliedSyncUtc: () => _state.lastAppliedSyncAtUtc,
      hasProcessedEvent: (id) => _state.hasProcessedEvent(id),
      markEventProcessed: _recordProcessedEvent,
      importFile: importFile,
      applySyncedDesktop: applySyncedDesktop,
      setFavorite: setFavorite,
      onPollTick: _pollCloudInternal,
      identityProvider:
          identityProvider ??
          () async =>
              throw const LanTransportException('lan_identity_unavailable'),
      persistedState: () => _state,
      persistInbox: _persistCloudInbox,
      onError: (err) => _lastError = err,
      onWifiPaused: _setWifiPaused,
      checkCloudDownloadPolicy: _downloadPolicy?.check,
      onDesktopAppliedSha256: _outbox.noteSyncedSha256,
      isLanMeshCoveringCloud: _isLanMeshCoveringCloud,
      byosConfigProvider: () => _byosConfig,
      onChanged: _safeNotify,
      clock: _clock,
    );
  }

  final PortablePaths paths;
  final String? _staticDeviceId;
  final String Function()? _deviceIdProvider;
  final WallpaperSyncPeerStore store;
  final ByosStorageStore byosStore;
  final List<WallpaperAsset> Function() _assets;
  final WallpaperAsset? Function() _currentDesktopAsset;
  final WallpaperSyncCloudAuth? _cloudAuth;
  final DownloadPolicy? _downloadPolicy;
  final DateTime? Function()? _externalLastManualApplyUtc;
  final String _fallbackDeviceName;
  final int _defaultLanBindPort;
  final DateTime Function() _clock;

  late final WallpaperSyncPeerDirectory _directory;
  late final WallpaperSyncOutboundOutbox _outbox;
  late final WallpaperSyncRuntime _runtime;

  WallpaperSyncPersistedState _state = const WallpaperSyncPersistedState();
  ByosStorageConfig _byosConfig = const ByosStorageConfig();
  Future<void>? _initFuture;
  bool _pluginEnabled;
  bool _initialized = false;
  bool _suspended = false;
  bool _disposed = false;
  bool _pollingCloud = false;
  bool _pausedForWifi = false;
  bool _catchingUpFromPeers = false;
  final Map<String, NatEndpoint> _peerNatEndpoints = {};
  String? _lastError;

  String get deviceId =>
      _deviceIdProvider?.call() ?? _cloudAuth?.deviceId ?? _staticDeviceId!;
  bool get pluginEnabled => _pluginEnabled;
  bool get suspended => _suspended;
  bool get lanEnabled => _state.lanEnabled;
  bool get lanServerRunning => _runtime.lanTransport.running;
  int? get lanPort => _runtime.lanTransport.boundPort;
  bool get cloudEnabled => _state.cloudEnabled;
  bool get cloudEnabledExplicitlyDisabled =>
      _state.cloudEnabledExplicitlyDisabled;
  bool get cloudSignedIn => _cloudAuth?.signedIn == true;
  ByosStorageConfig get byosConfig => _byosConfig;
  String get cloudBlobRelayMode =>
      _runtime.cloudTransport?.blobRelayMode ?? 'disabled';
  int? get cloudBlobTtlHours => _runtime.cloudTransport?.blobTtlHours;
  bool get receiveEnabled => _state.receiveEnabled;
  bool get autoApplyLive => _state.autoApplyLive;
  bool get autoSendDesktop => _state.autoSendDesktop;
  bool get syncAutomaticRotation => _state.syncAutomaticRotation;
  bool get respectManualOverride => _state.respectManualOverride;
  bool get pausedForWifi => _pausedForWifi;
  bool get hasPendingOutbox => _state.pendingLiveDesktop != null;
  bool get syncing =>
      _pollingCloud ||
      _outbox.flushing ||
      _runtime.transfers.any((t) => t.canCancel);
  Duration get serverClockOffset => _runtime.serverClockOffset;
  WallpaperSyncTargetMode get targetMode => _state.targetMode;
  Set<String> get selectedDeviceIds =>
      Set.unmodifiable(_state.selectedDeviceIds);
  Set<String> get selectedGroupIds => Set.unmodifiable(_state.selectedGroupIds);
  List<LanPeer> get lanPeers => _directory.lanPeers;
  List<SyncDevice> get cloudDevices => List.unmodifiable(
    (_cloudAuth?.devices ?? const []).where((d) => !d.revoked),
  );
  List<DeviceGroup> get groups => _directory.groups;
  List<SyncTransferRecord> get transfers =>
      List.unmodifiable(_runtime.transfers);
  String? get lastError => _lastError;
  List<WallpaperAsset> get currentAssets => _assets();
  WallpaperAsset? get currentDesktop => _currentDesktopAsset();
  NatEndpoint? get localNatEndpoint => _runtime.natTraversal.reflexiveEndpoint;

  /// Deterministic automatic leader ID among online paired peers.
  String get activeRotationLeaderId {
    if (!_pluginEnabled ||
        _suspended ||
        !_state.receiveEnabled ||
        !_state.autoApplyLive ||
        !_state.syncAutomaticRotation) {
      return deviceId;
    }
    return electRotationLeader(
      localDeviceId: deviceId,
      onlinePeers: onlinePairedLanPeers,
      lastManualApplyUtc: effectiveLastManualApplyUtc,
      lastAppliedSyncUtc: _state.lastAppliedSyncAtUtc,
    );
  }

  bool get isRotationLeader => activeRotationLeaderId == deviceId;

  String? get activeRotationLeaderName {
    final leaderId = activeRotationLeaderId;
    if (leaderId == deviceId) return null;
    for (final peer in onlinePairedLanPeers) {
      if (peer.deviceId == leaderId) return peer.name;
    }
    return null;
  }

  void clearFinishedTransfers() => _runtime.clearFinishedTransfers();

  bool _isLanMeshCoveringCloud() => isCloudCoveredByLanMesh(
    lanEnabled: _state.lanEnabled,
    lanRunning: _runtime.lanTransport.running,
    localDeviceId: deviceId,
    authorizedRemoteCloudDeviceIds: cloudDevices.map((d) => d.id),
    onlinePairedLanPeers: onlinePairedLanPeers,
  );

  DateTime? get effectiveLastManualApplyUtc {
    final persisted = _state.lastManualApplyAtUtc;
    final rawExternal = _externalLastManualApplyUtc?.call()?.toUtc();
    final external = rawExternal?.add(_runtime.serverClockOffset);
    if (persisted == null) return external;
    if (external == null) return persisted;
    return persisted.isAfter(external) ? persisted : external;
  }

  Future<void> initialize() {
    final existing = _initFuture;
    if (existing != null) return existing;
    final future = _initializeInternal();
    _initFuture = future;
    return future;
  }

  Future<void> _initializeInternal() async {
    try {
      _state = await store.loadState();
      _byosConfig = await byosStore.load();
      await _directory.load();
      await _reconcile();
      _initialized = true;
      _safeNotify();
      if (_pluginEnabled && !_suspended && _state.pendingLiveDesktop != null) {
        _outbox.scheduleFlush(Duration.zero);
      }
      if (_pluginEnabled && !_suspended && _state.lanEnabled) {
        unawaited(probePairedPeers());
        if (_runtime.enableLanDiscovery) {
          unawaited(discoverNatEndpoint());
        }
      }
    } catch (_) {
      _initFuture = null;
      rethrow;
    }
  }

  Future<void> setPluginEnabled(bool enabled) async {
    if (_pluginEnabled == enabled) return;
    _pluginEnabled = enabled;
    if (!enabled) _outbox.cancelPending();
    if (enabled && !_initialized) {
      await initialize();
      return;
    }
    await _reconcile();
    _safeNotify();
  }

  void abortNetworkForQuit() {
    _outbox.cancelPending();
    _runtime.abortNetwork();
  }

  Future<void> suspend() async {
    if (_suspended) return;
    _suspended = true;
    _outbox.cancelPending();
    await _runtime.stopAll();
    await store.drain();
    _safeNotify();
  }

  Future<void> resume() async {
    if (!_suspended) return;
    await _runtime.resetAfterMaintenance();
    _suspended = false;
    _initialized = false;
    _initFuture = null;
    await initialize();
  }

  Future<void> syncAccountState({
    required bool signedIn,
    required bool accountSyncEnabled,
  }) async {
    if (_disposed || !_pluginEnabled || _suspended) return;
    await initialize();
    if (_disposed || !_pluginEnabled || _suspended) return;

    if (signedIn && accountSyncEnabled) {
      if (!_state.cloudEnabled && !_state.cloudEnabledExplicitlyDisabled) {
        await _updateState(
          _state.copyWith(cloudEnabled: true),
          reconcile: true,
        );
      } else {
        await _reconcile();
        _safeNotify();
      }
      if (_state.cloudEnabled && _runtime.cloudTransport?.available == true) {
        _runtime.wakeCloudPollLoop();
        unawaited(_directory.syncGroupsFromCloud(_runtime.cloudTransport!));
        unawaited(pollCloudNow());
        if (_state.pendingLiveDesktop != null) unawaited(flushPendingOutbox());
      }
    } else if (!signedIn) {
      await _reconcile();
      _safeNotify();
    }
  }

  Future<void> migrateLegacyPluginConfigIfUnset(
    Map<String, Object?> config,
  ) async {
    if (_disposed || config.isEmpty) return;
    if (await File(store.stateFilePath).exists()) return;
    await initialize();
    if (_disposed) return;
    final merged = mergePluginConfigIntoSyncState(_state, config);
    if (merged.cancelInbound) _runtime.inboundTasks.cancelCurrent();
    await _updateState(merged.state, reconcile: merged.shouldReconcile);
    if (_state.lanEnabled) _runtime.discovery.announceNow();
  }

  Future<void> recordManualDesktopApply(DateTime localAppliedAtUtc) async {
    if (_disposed) return;
    final adjusted = localAppliedAtUtc.toUtc().add(_runtime.serverClockOffset);
    final current = _state.lastManualApplyAtUtc;
    if (current != null && !adjusted.isAfter(current)) return;
    _state = _state.copyWith(lastManualApplyAtUtc: adjusted);
    if (!_pluginEnabled || _suspended) return;
    await store.saveState(_state);
    _safeNotify();
  }

  Future<void> handleSystemResume() async {
    if (_disposed || !_pluginEnabled || _suspended) return;
    if (!_initialized) await initialize();
    if (_disposed || !_pluginEnabled || _suspended) return;
    if (_state.lanEnabled) {
      await _runtime.refreshLanHosts();
      _runtime.discovery.announceNow();
      unawaited(probePairedPeers());
    }
    if (_state.cloudEnabled && _runtime.cloudTransport?.available == true) {
      _runtime.wakeCloudPollLoop();
      unawaited(pollCloudNow());
    }
    if (_state.pendingLiveDesktop != null) unawaited(flushPendingOutbox());
  }

  bool _probingPeers = false;

  Future<void> probePairedPeers() async {
    if (_disposed ||
        !_pluginEnabled ||
        _suspended ||
        !_state.lanEnabled ||
        !_runtime.lanTransport.running ||
        _probingPeers) {
      return;
    }
    final peers = _directory.lanPeers
        .where((p) => p.paired && p.candidateHosts.isNotEmpty)
        .toList(growable: false);
    if (peers.isEmpty) {
      _runtime.discovery.solicitNow();
      return;
    }
    _runtime.discovery.solicitNow(
      unicastHosts: peers.expand((p) => p.candidateHosts),
    );
    _probingPeers = true;
    var anyBecameOnline = false;
    try {
      await Future.wait(
        peers.map((peer) async {
          final reachable = await _runtime.lanTransport.probePeer(peer);
          if (_disposed || !_pluginEnabled || _suspended) return;
          if (reachable) {
            if (!peer.online) anyBecameOnline = true;
            _directory.mergeDiscoveredPeer(
              peer.copyWith(online: true, lastSeenUtc: _clock().toUtc()),
            );
          } else {
            final peerNat = _peerNatEndpoints[peer.deviceId];
            final pin = _runtime.lanTransport.localCertificateSha256;
            if (peerNat != null && pin != null) {
              unawaited(
                attemptActiveNatPunch(
                  natTraversal: _runtime.natTraversal,
                  localDeviceId: deviceId,
                  localCertPin: pin,
                  peerDeviceId: peer.deviceId,
                  peerNatEndpoint: peerNat,
                ),
              );
            }
          }
        }),
      );
      if (anyBecameOnline && !_disposed && _pluginEnabled && !_suspended) {
        unawaited(catchUpFromOnlinePeers());
      }
    } finally {
      _probingPeers = false;
    }
  }

  Future<NatEndpoint?> discoverNatEndpoint() async {
    if (_disposed || !_pluginEnabled || _suspended || !_state.lanEnabled) {
      return null;
    }
    final ep = await _runtime.natTraversal.discoverReflexiveEndpoint();
    if (ep != null && !_disposed) _safeNotify();
    return ep;
  }

  Future<bool> catchUpFromOnlinePeers() async {
    if (_disposed ||
        !_pluginEnabled ||
        _suspended ||
        !_state.lanEnabled ||
        !_state.receiveEnabled ||
        !_state.autoApplyLive ||
        !_runtime.lanTransport.running ||
        _catchingUpFromPeers) {
      return false;
    }
    final peers = onlinePairedLanPeers;
    if (peers.isEmpty) return false;
    _catchingUpFromPeers = true;
    try {
      return await catchUpLiveDesktopFromOnlinePeers(
        localDeviceId: deviceId,
        onlinePeers: peers,
        lanTransport: _runtime.lanTransport,
        currentDesktopAsset: _currentDesktopAsset,
        receiveEvent: _runtime.receiveLanEvent,
        clock: _clock,
      );
    } finally {
      _catchingUpFromPeers = false;
    }
  }

  Map<String, Object?>? buildLocalP2pMetadata() {
    if (!_runtime.lanTransport.running) return null;
    final port = _runtime.lanTransport.boundPort;
    final pem = _runtime.lanTransport.localCertificatePem;
    final pin = _runtime.lanTransport.localCertificateSha256;
    if (port == null || port <= 0 || pem == null || pin == null) return null;
    final hosts = List<String>.of(_runtime.advertisedLanHosts);
    final natEp = _runtime.natTraversal.reflexiveEndpoint;
    Map<String, Object?> payload(List<String> hostSlice) => {
      'protocolVersion': 2,
      'lanPort': port,
      'hosts': hostSlice,
      'certificatePem': pem,
      'certificateSha256': pin,
      'receiveEnabled': _state.receiveEnabled,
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
    if (_disposed || devices.isEmpty) return;
    for (final d in devices) {
      if (d.revoked || d.id == deviceId) continue;
      final ep = NatEndpoint.tryFromJson(d.p2pMetadata?['natEndpoint']);
      if (ep != null) _peerNatEndpoints[d.id] = ep;
    }
    final trustChanged = await _directory.upsertCloudP2pPeers(
      localDeviceId: deviceId,
      devices: devices,
      nowUtc: _clock().toUtc(),
    );
    if (_disposed) return;
    if (trustChanged && _pluginEnabled && !_suspended && _state.lanEnabled) {
      await _runtime.lanTransport.refreshTrustedPeers();
      unawaited(probePairedPeers());
    }
  }

  List<LanPeer> get onlinePairedLanPeers => List.unmodifiable(
    _directory.lanPeers.where(
      (p) => p.paired && p.online && p.deviceId != deviceId,
    ),
  );

  Future<List<Map<String, Object?>>> requestPeerFeedManifest({
    required LanPeer peer,
    required List<String> sourcePluginIds,
    required List<String> excludeHashes,
    int limit = 24,
    SyncCancelToken? cancelToken,
  }) => _runtime.lanTransport.requestFeedManifest(
    peer: peer,
    sourcePluginIds: sourcePluginIds,
    excludeHashes: excludeHashes,
    limit: limit,
    cancelToken: cancelToken,
  );

  Future<int> downloadPeerBlob({
    required LanPeer peer,
    required String sha256,
    required IOSink sink,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) => _runtime.lanTransport.downloadBlob(
    peer: peer,
    sha256: sha256,
    sink: sink,
    onProgress: onProgress,
    cancelToken: cancelToken,
  );

  void handleNetworkPolicyChanged() {
    if (_disposed || !_pluginEnabled || _suspended) return;
    if (_pausedForWifi) {
      _pausedForWifi = false;
      _safeNotify();
    }
    if (_state.cloudEnabled && _runtime.cloudTransport?.available == true) {
      _runtime.wakeCloudPollLoop();
      unawaited(pollCloudNow());
    }
    if (_state.pendingLiveDesktop != null) unawaited(flushPendingOutbox());
  }

  Future<void> setLanEnabled(bool enabled) =>
      _updateState(_state.copyWith(lanEnabled: enabled), reconcile: true);

  Future<void> setCloudEnabled(bool enabled) async {
    if (!enabled) _runtime.inboundTasks.cancelCurrent();
    await _updateState(
      _state.copyWith(
        cloudEnabled: enabled,
        cloudEnabledExplicitlyDisabled: !enabled,
      ),
      reconcile: true,
    );
  }

  Future<void> setReceiveEnabled(bool enabled) async {
    if (!enabled) _runtime.inboundTasks.cancelCurrent();
    await _updateState(_state.copyWith(receiveEnabled: enabled));
    _runtime.discovery.announceNow();
  }

  String? get localDeviceAlias => _state.localDeviceAlias;

  Future<void> setLocalDeviceAlias(String? alias) async {
    final trimmed = alias?.trim();
    final next = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    if (next == _state.localDeviceAlias) return;
    await _updateState(
      next == null
          ? _state.copyWith(clearLocalDeviceAlias: true)
          : _state.copyWith(localDeviceAlias: next),
    );
    _runtime.discovery.announceNow();
  }

  Future<void> setAutoSendDesktop(bool enabled) =>
      _updateState(_state.copyWith(autoSendDesktop: enabled));

  Future<void> setRespectManualOverride(bool enabled) =>
      _updateState(_state.copyWith(respectManualOverride: enabled));

  Future<void> setAutoApplyLive(bool enabled) =>
      _updateState(_state.copyWith(autoApplyLive: enabled));

  Future<void> setSyncAutomaticRotation(bool enabled) =>
      _updateState(_state.copyWith(syncAutomaticRotation: enabled));

  Future<void> setTargetMode(WallpaperSyncTargetMode mode) =>
      _updateState(_state.copyWith(targetMode: mode));

  Future<void> setSelectedDeviceIds(Set<String> ids) =>
      _updateState(_state.copyWith(selectedDeviceIds: List.unmodifiable(ids)));

  Future<void> setSelectedGroupIds(Set<String> ids) =>
      _updateState(_state.copyWith(selectedGroupIds: List.unmodifiable(ids)));

  Future<void> saveGroup(DeviceGroup group) => _directory.saveGroup(
    group,
    cloudTransport: _runtime.cloudTransport,
    syncCloud: _pluginEnabled && _state.cloudEnabled,
  );

  Future<void> deleteGroup(String groupId) => _directory.deleteGroup(
    groupId,
    cloudTransport: _runtime.cloudTransport,
    syncCloud: _pluginEnabled && _state.cloudEnabled,
  );

  void _requireLan() {
    if (!_pluginEnabled || _suspended || !_state.lanEnabled) {
      throw const LanTransportException('lan_sync_disabled');
    }
  }

  Future<String> createLanPairingRequest() {
    _requireLan();
    return _runtime.tasks.run((token) async {
      final request = await _runtime.lanTransport.createPairingRequest();
      token.throwIfCancelled();
      return request;
    });
  }

  Future<String> acceptLanPairingRequest(String text) {
    _requireLan();
    return _runtime.tasks.run((token) async {
      final invitation = await _runtime.lanTransport.acceptPairingRequest(text);
      token.throwIfCancelled();
      return invitation;
    });
  }

  Future<LanPeer> completeLanPairing(String text) {
    _requireLan();
    return _runtime.tasks.run((token) async {
      final peer = await _runtime.lanTransport.completePairing(text);
      token.throwIfCancelled();
      _safeNotify();
      return peer;
    });
  }

  Future<void> unpairLanPeer(String peerDeviceId) async {
    final peer = _directory.lookupPeer(peerDeviceId);
    if (peer == null) return;
    if (!_runtime.lanTransport.running || !peer.paired) {
      await _directory.unpairPeer(peerDeviceId);
      return;
    }
    await _runtime.tasks.run((_) => _runtime.lanTransport.revokePeer(peer));
  }

  Future<void> cancelLanPairing(String requestId) async {
    if (!_runtime.lanTransport.running) return;
    await _runtime.tasks.run(
      (_) => _runtime.lanTransport.cancelPairing(requestId),
    );
  }

  void scheduleAutoLiveDesktopSync(
    WallpaperAsset asset, {
    bool fromAutomaticRotation = false,
    void Function(Object error)? onError,
  }) => _outbox.scheduleAutoSend(
    asset,
    fromAutomaticRotation: fromAutomaticRotation,
    onError: onError,
  );

  Future<List<SyncTransferRecord>> sendCurrentWallpaper({
    WallpaperAsset? asset,
    WallpaperSyncTargetMode? targetMode,
    List<String>? targetDeviceIds,
    List<String>? targetGroupIds,
  }) async {
    final resolved = asset ?? _currentDesktopAsset();
    if (resolved == null) {
      throw StateError('No active desktop wallpaper to sync');
    }
    _outbox.cancelAutoDebounce();
    return _sendAssets(
      assets: [resolved],
      intent: WallpaperSyncIntent.liveDesktop,
      targetMode: targetMode ?? _state.targetMode,
      targetDeviceIds: targetDeviceIds ?? _state.selectedDeviceIds,
      targetGroupIds: targetGroupIds ?? _state.selectedGroupIds,
      persistFailureToOutbox: true,
    );
  }

  Future<List<SyncTransferRecord>> copyFavoritesToTargets(
    List<WallpaperAsset> assets, {
    WallpaperSyncTargetMode? targetMode,
    List<String>? targetDeviceIds,
    List<String>? targetGroupIds,
  }) async {
    if (assets.isEmpty) return const [];
    return _sendAssets(
      assets: assets,
      intent: WallpaperSyncIntent.collectionCopy,
      targetMode: targetMode ?? _state.targetMode,
      targetDeviceIds: targetDeviceIds ?? _state.selectedDeviceIds,
      targetGroupIds: targetGroupIds ?? _state.selectedGroupIds,
    );
  }

  Future<void> flushPendingOutbox() => _outbox.flush();

  Future<void> pollCloudNow({int waitSeconds = 0}) async {
    await _pollCloudInternal(waitSeconds: waitSeconds);
  }

  Future<CloudPollOutcome?> _pollCloudInternal({int waitSeconds = 0}) async {
    if (!_pluginEnabled ||
        _suspended ||
        !_state.cloudEnabled ||
        !_state.receiveEnabled ||
        _pollingCloud) {
      return null;
    }
    _pollingCloud = true;
    _safeNotify();
    try {
      final outcome = await _runtime.inbound.pollCloud(
        waitSeconds: waitSeconds,
      );
      _lastError = null;
      return outcome;
    } on SyncCancelledException {
      return null;
    } on Object catch (error) {
      _lastError = error.toString();
      return null;
    } finally {
      _pollingCloud = false;
      _safeNotify();
    }
  }

  void cancelTransfer(String transferId) => _runtime.cancelTransfer(transferId);

  Future<void> retryTransfer(String transferId) async {
    if (_runtime.transfers.any((t) => t.id == transferId && t.incoming)) {
      await pollCloudNow();
      return;
    }
    final spec = _runtime.retrySpecs[transferId];
    if (spec == null || !_pluginEnabled || _suspended) return;
    if (spec.transport == SyncTransportKind.lan && spec.lanPeer != null) {
      await _runtime.dispatcher.dispatchLan(spec.lanPeer!, spec.event);
    } else if (spec.transport == SyncTransportKind.cloud) {
      await _runtime.dispatcher.dispatchCloud(spec.event);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _outbox.dispose();
    unawaited(_runtime.stopAll());
    super.dispose();
  }

  Future<List<SyncTransferRecord>> _sendAssets({
    required List<WallpaperAsset> assets,
    required WallpaperSyncIntent intent,
    required WallpaperSyncTargetMode targetMode,
    required List<String> targetDeviceIds,
    required List<String> targetGroupIds,
    SyncCancelToken? cancelToken,
    bool persistFailureToOutbox = false,
    int existingOutboxAttempts = 0,
  }) async {
    if (!_pluginEnabled || _suspended) {
      throw StateError('Wallpaper sync is disabled');
    }
    final event = await _runtime.dispatcher.buildEvent(
      assets: assets,
      intent: intent,
      targetMode: targetMode,
      targetDeviceIds: targetDeviceIds,
      targetGroupIds: targetGroupIds,
    );
    cancelToken?.throwIfCancelled();

    final results = <SyncTransferRecord>[];
    final lanPeers = _state.lanEnabled
        ? _directory
              .resolveLanTargets(
                localDeviceId: deviceId,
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
            (peer) => _runtime.dispatcher.dispatchLan(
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
    final targetCloudIds = _directory.resolveAuthorizedTargetIds(
      localDeviceId: deviceId,
      mode: targetMode,
      selectedDeviceIds: targetDeviceIds,
      selectedGroupIds: targetGroupIds,
      authorizedIds: cloudDevices.map((d) => d.id),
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
        cloudDevices.isNotEmpty && targetCloudIds.isEmpty;

    if (_state.cloudEnabled &&
        _runtime.cloudTransport?.available == true &&
        !allTargetsAckedOverLan &&
        !hasEmptyExplicitSelection &&
        !hasNoAuthorizedCloudTargets) {
      cancelToken?.throwIfCancelled();
      results.add(
        await _runtime.dispatcher.dispatchCloud(
          event,
          cancelToken: cancelToken,
        ),
      );
    }

    if (intent == WallpaperSyncIntent.liveDesktop &&
        persistFailureToOutbox &&
        !(cancelToken?.isCancelled ?? false)) {
      await _outbox.reconcileAfterDispatch(
        asset: assets.first,
        sha256: event.items.first.sha256,
        targetMode: targetMode,
        targetDeviceIds: targetDeviceIds,
        targetGroupIds: targetGroupIds,
        results: results,
        hasOfflinePairedLan:
            _state.lanEnabled &&
            _directory.lanPeers.any((p) => p.paired && !p.online),
        existingAttempts: existingOutboxAttempts,
      );
    }
    return results;
  }

  void _handlePairedPeerOnline(LanPeer peer) {
    if (_disposed || !_pluginEnabled || _suspended) return;
    if (hasPendingOutbox) {
      unawaited(flushPendingOutbox());
    }
    if (_state.receiveEnabled && _state.autoApplyLive) {
      unawaited(catchUpFromOnlinePeers());
    }
  }

  void _setWifiPaused(bool paused) {
    if (_pausedForWifi == paused) return;
    _pausedForWifi = paused;
    _safeNotify();
  }

  Future<void> _updateState(
    WallpaperSyncPersistedState next, {
    bool reconcile = false,
  }) async {
    _state = next;
    await store.saveState(_state);
    if (reconcile) await _reconcile();
    _safeNotify();
  }

  Future<void> _reconcile() async {
    final active = _pluginEnabled && !_suspended;
    try {
      await _runtime.reconcile(
        active: active,
        lanEnabled: _state.lanEnabled,
        cloudEnabled: _state.cloudEnabled,
      );
      if (active && _state.lanEnabled && _runtime.lanTransport.running) {
        final bound = _runtime.lanTransport.boundPort;
        if (bound != null &&
            bound > 0 &&
            _defaultLanBindPort == 0 &&
            _runtime.enableLanDiscovery &&
            (_state.lanPort == null || _state.lanPort == 0)) {
          _state = _state.copyWith(lanPort: bound);
          _runtime.syncConfiguredLanPort(bound);
          await store.saveState(_state);
        }
      }
    } catch (_) {
      _state = _state.copyWith(lanEnabled: false);
      await store.saveState(_state);
      _lastError = 'lan_connection_setup_failed';
      // Keep Cloud sync running even when LAN socket/TLS setup fails.
      try {
        await _runtime.reconcile(
          active: active,
          lanEnabled: false,
          cloudEnabled: _state.cloudEnabled,
        );
      } catch (_) {
        await _runtime.stopAll();
      }
    }
  }

  Future<void> _recordProcessedEvent(
    String eventId, {
    DateTime? appliedSyncAtUtc,
  }) => _updateState(
    _state.recordProcessedEvent(eventId, appliedSyncAtUtc: appliedSyncAtUtc),
  );

  Future<void> _persistCloudInbox({
    required String scope,
    required int cursor,
    required List<CloudInboxEntry> entries,
  }) => _updateState(
    _state.copyWith(
      cloudInboxScope: scope,
      cloudEventCursor: cursor,
      cloudInbox: entries,
    ),
  );

  Future<void> updateByosConfig(ByosStorageConfig next) async {
    _byosConfig = next;
    await byosStore.save(next);
    _safeNotify();
  }

  Future<void> testByosConnection([ByosStorageConfig? candidate]) async {
    final target = candidate ?? _byosConfig;
    final client = ByosBlobStorageClient(config: target);
    try {
      await client.testConnection();
    } finally {
      client.close(force: false);
    }
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }
}
