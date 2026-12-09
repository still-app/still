import 'dart:async';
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
    bool Function()? isAutoRotationEnabled,
    bool pluginEnabled = true,
    String? deviceName,
    String lanBindHost = '0.0.0.0',
    int lanBindPort = 0,
    bool enableLanDiscovery = true,
    String lanMulticastAddress = defaultLanMulticastAddress,
    int lanDiscoveryPort = defaultLanDiscoveryPort,
    Duration cloudPollInterval = const Duration(seconds: 20),
    Duration cloudLongPollWait = const Duration(seconds: 20),
    Duration cloudStandbyPollInterval = defaultCloudStandbyPollInterval,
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
       _isAutoRotationEnabled = isAutoRotationEnabled,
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
      onPairedPeerOffline: (_) => _runtime.wakeCloudPollLoop(),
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
      mutateState: _mutateState,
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
      cloudStandbyPollInterval: cloudStandbyPollInterval,
      startCloudPollImmediately: startCloudPollImmediately,
      cloudAuth: cloudAuth,
      directory: _directory,
      listAssets: _assets,
      activeDesktopAsset: _currentDesktopAsset,
      localName: () => _state.localDeviceAlias ?? _fallbackDeviceName,
      isPluginActive: () => _pluginEnabled && !_suspended,
      isReceiveEnabled: () => _state.receiveEnabled,
      isRotationCapable: () => isRotationCapable,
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
      isLanMeshCoveringCloud: () => _mesh.isLanMeshCoveringCloud(),
      byosConfigProvider: () => _byosConfig,
      resolveSourceLabel: _resolveInboundSourceLabel,
      onChanged: _safeNotify,
      clock: _clock,
    );
    _mesh = WallpaperSyncMeshCoordinator(
      deviceId: () => this.deviceId,
      isActive: () => _pluginEnabled && !_suspended,
      isDisposed: () => _disposed,
      isRotationCapable: () => isRotationCapable,
      state: () => _state,
      runtime: _runtime,
      directory: _directory,
      outbox: _outbox,
      currentDesktopAsset: _currentDesktopAsset,
      cloudDevices: () => cloudDevices,
      onChanged: _safeNotify,
      onP2pMetadataChanged: () => onP2pMetadataChanged?.call(),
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
  final bool Function()? _isAutoRotationEnabled;
  final String _fallbackDeviceName;
  final int _defaultLanBindPort;
  final DateTime Function() _clock;

  late final WallpaperSyncPeerDirectory _directory;
  late final WallpaperSyncOutboundOutbox _outbox;
  late final WallpaperSyncRuntime _runtime;
  late final WallpaperSyncMeshCoordinator _mesh;
  VoidCallback? onP2pMetadataChanged;

  WallpaperSyncPersistedState _state = const WallpaperSyncPersistedState();
  ByosStorageConfig _byosConfig = const ByosStorageConfig();
  Future<void>? _initFuture;
  Future<void> _stateWrites = Future.value();
  bool _pluginEnabled;
  bool _initialized = false;
  bool _suspended = false;
  bool _disposed = false;
  bool _pollingCloud = false;
  bool _manualSyncing = false;
  bool _pausedForWifi = false;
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
  bool get isRotationCapable =>
      _pluginEnabled &&
      !_suspended &&
      _state.autoSendDesktop &&
      _state.syncAutomaticRotation &&
      (_isAutoRotationEnabled?.call() ?? true);
  bool get respectManualOverride => _state.respectManualOverride;
  bool get pausedForWifi => _pausedForWifi;
  bool get hasPendingOutbox => _state.pendingLiveDesktop != null;
  bool get syncing =>
      _manualSyncing ||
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

  String get activeRotationLeaderId => _mesh.activeRotationLeaderId;
  bool get isRotationLeader => activeRotationLeaderId == deviceId;
  String? get activeRotationLeaderName => _mesh.activeRotationLeaderName;
  void clearFinishedTransfers() => _runtime.clearFinishedTransfers();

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
        if (_runtime.enableLanDiscovery &&
            _state.cloudEnabled &&
            _runtime.cloudTransport?.available == true) {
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
    if (enabled) {
      notifyRotationCapabilityChanged();
    } else {
      _safeNotify();
    }
  }

  void notifyRotationCapabilityChanged() {
    if (_disposed || !_pluginEnabled || _suspended) return;
    if (_state.lanEnabled) _runtime.discovery.announceNow();
    onP2pMetadataChanged?.call();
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
        await _mutateState(
          (s) => s.copyWith(cloudEnabled: true),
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
        if (_state.lanEnabled && _runtime.enableLanDiscovery) {
          unawaited(discoverNatEndpoint());
        }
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
    var shouldReconcile = false;
    var cancelInbound = false;
    await _mutateState((s) {
      final merged = mergePluginConfigIntoSyncState(s, config);
      shouldReconcile = merged.shouldReconcile;
      cancelInbound = merged.cancelInbound;
      return merged.state;
    });
    if (cancelInbound) _runtime.inboundTasks.cancelCurrent();
    if (shouldReconcile) await _reconcile();
    if (_state.lanEnabled) _runtime.discovery.announceNow();
  }

  Future<void> recordManualDesktopApply(DateTime localAppliedAtUtc) async {
    if (_disposed || !_pluginEnabled || _suspended) return;
    final adjusted = localAppliedAtUtc.toUtc().add(_runtime.serverClockOffset);
    _runtime.noteLiveDesktopEffectiveAt(adjusted);
    var changed = false;
    await _mutateState((s) {
      final current = s.lastManualApplyAtUtc;
      if (current != null && !adjusted.isAfter(current)) return s;
      changed = true;
      return s.copyWith(lastManualApplyAtUtc: adjusted);
    });
    if (!changed) return;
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
      if (_state.lanEnabled && _runtime.enableLanDiscovery) {
        unawaited(discoverNatEndpoint());
      }
    }
    if (_state.pendingLiveDesktop != null) unawaited(flushPendingOutbox());
  }

  Future<void> probePairedPeers() => _mesh.probePairedPeers();
  Future<NatEndpoint?> discoverNatEndpoint() => _mesh.discoverNatEndpoint();
  Future<bool> catchUpFromOnlinePeers() => _mesh.catchUpFromOnlinePeers();
  Map<String, Object?>? buildLocalP2pMetadata() =>
      _mesh.buildLocalP2pMetadata();
  Future<void> ingestCloudDevices(List<SyncDevice> devices) async {
    await _mesh.ingestCloudDevices(devices);
    if (_disposed || devices.isEmpty) return;
    final revokedIds = {
      for (final d in devices)
        if (d.revoked) d.id,
    };
    if (revokedIds.isEmpty) return;
    final hasSelected = _state.selectedDeviceIds.any(revokedIds.contains);
    final pending = _state.pendingLiveDesktop;
    final hasPendingTargets =
        pending != null && pending.targetDeviceIds.any(revokedIds.contains);
    if (!hasSelected && !hasPendingTargets) return;
    await _mutateState((s) {
      var next = s;
      if (s.selectedDeviceIds.any(revokedIds.contains)) {
        next = next.copyWith(
          selectedDeviceIds: List.unmodifiable(
            s.selectedDeviceIds.where((id) => !revokedIds.contains(id)),
          ),
        );
      }
      final currentPending = next.pendingLiveDesktop;
      if (currentPending != null &&
          currentPending.targetDeviceIds.any(revokedIds.contains)) {
        final remaining = currentPending.targetDeviceIds
            .where((id) => !revokedIds.contains(id))
            .toList(growable: false);
        if (currentPending.targetMode ==
                WallpaperSyncTargetMode.selectedDevices &&
            remaining.isEmpty) {
          next = next.copyWith(clearPendingLiveDesktop: true);
        } else {
          next = next.copyWith(
            pendingLiveDesktop: PendingLiveDesktopOutbox(
              assetId: currentPending.assetId,
              assetPath: currentPending.assetPath,
              sha256: currentPending.sha256,
              targetMode: currentPending.targetMode,
              targetDeviceIds: List.unmodifiable(remaining),
              targetGroupIds: currentPending.targetGroupIds,
              enqueuedAtUtc: currentPending.enqueuedAtUtc,
              attempts: currentPending.attempts,
            ),
          );
        }
      }
      return next;
    });
  }

  List<LanPeer> get onlinePairedLanPeers => _mesh.onlinePairedLanPeers;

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

  Future<void> setLanEnabled(bool enabled) async {
    await _mutateState((s) => s.copyWith(lanEnabled: enabled), reconcile: true);
    if (enabled &&
        _pluginEnabled &&
        !_suspended &&
        _state.cloudEnabled &&
        _runtime.enableLanDiscovery &&
        _runtime.cloudTransport?.available == true) {
      unawaited(discoverNatEndpoint());
    }
  }

  Future<void> setCloudEnabled(bool enabled) async {
    if (!enabled) _runtime.inboundTasks.cancelCurrent();
    await _mutateState(
      (s) => s.copyWith(
        cloudEnabled: enabled,
        cloudEnabledExplicitlyDisabled: !enabled,
      ),
      reconcile: true,
    );
    if (enabled &&
        _pluginEnabled &&
        !_suspended &&
        _state.lanEnabled &&
        _runtime.enableLanDiscovery &&
        _runtime.cloudTransport?.available == true) {
      unawaited(discoverNatEndpoint());
    }
  }

  Future<void> setReceiveEnabled(bool enabled) async {
    if (!enabled) _runtime.inboundTasks.cancelCurrent();
    await _mutateState((s) => s.copyWith(receiveEnabled: enabled));
    notifyRotationCapabilityChanged();
  }

  String? get localDeviceAlias => _state.localDeviceAlias;

  Future<void> setLocalDeviceAlias(String? alias) async {
    final trimmed = alias?.trim();
    final next = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    if (next == _state.localDeviceAlias) return;
    await _mutateState(
      (s) => next == null
          ? s.copyWith(clearLocalDeviceAlias: true)
          : s.copyWith(localDeviceAlias: next),
    );
    _runtime.discovery.announceNow();
  }

  Future<void> setAutoSendDesktop(bool enabled) async {
    await _mutateState((s) => s.copyWith(autoSendDesktop: enabled));
    notifyRotationCapabilityChanged();
  }

  Future<void> setRespectManualOverride(bool enabled) =>
      _mutateState((s) => s.copyWith(respectManualOverride: enabled));

  Future<void> setAutoApplyLive(bool enabled) =>
      _mutateState((s) => s.copyWith(autoApplyLive: enabled));

  Future<void> setSyncAutomaticRotation(bool enabled) async {
    await _mutateState((s) => s.copyWith(syncAutomaticRotation: enabled));
    notifyRotationCapabilityChanged();
  }

  Future<void> setTargetMode(WallpaperSyncTargetMode mode) =>
      _mutateState((s) => s.copyWith(targetMode: mode));

  Future<void> setSelectedDeviceIds(Set<String> ids) => _mutateState(
    (s) => s.copyWith(selectedDeviceIds: List.unmodifiable(ids)),
  );

  Future<void> setSelectedGroupIds(Set<String> ids) =>
      _mutateState((s) => s.copyWith(selectedGroupIds: List.unmodifiable(ids)));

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

  Future<String> createLanPairingRequest() => _mesh.createLanPairingRequest();
  Future<String> acceptLanPairingRequest(String text) =>
      _mesh.acceptLanPairingRequest(text);
  Future<LanPeer> completeLanPairing(String text) =>
      _mesh.completeLanPairing(text);
  Future<void> unpairLanPeer(String peerDeviceId) =>
      _mesh.unpairLanPeer(peerDeviceId);
  Future<void> cancelLanPairing(String requestId) =>
      _mesh.cancelLanPairing(requestId);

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
    final mode = targetMode ?? _state.targetMode;
    final deviceIds = targetDeviceIds ?? _state.selectedDeviceIds;
    final groupIds = targetGroupIds ?? _state.selectedGroupIds;
    final results = <SyncTransferRecord>[];
    for (var start = 0; start < assets.length; start += maxSyncEventItems) {
      final end = (start + maxSyncEventItems).clamp(0, assets.length);
      results.addAll(
        await _sendAssets(
          assets: assets.sublist(start, end),
          intent: WallpaperSyncIntent.collectionCopy,
          targetMode: mode,
          targetDeviceIds: deviceIds,
          targetGroupIds: groupIds,
        ),
      );
    }
    return results;
  }

  Future<void> flushPendingOutbox() => _outbox.flush();

  Future<void> pollCloudNow({int waitSeconds = 0}) async {
    _runtime.wakeCloudPollLoop();
    final showSpinner =
        waitSeconds == 0 &&
        _pluginEnabled &&
        !_suspended &&
        _state.cloudEnabled &&
        _state.receiveEnabled &&
        !_pollingCloud;
    if (showSpinner) {
      _manualSyncing = true;
      _safeNotify();
    }
    try {
      await _pollCloudInternal(waitSeconds: waitSeconds);
    } finally {
      if (showSpinner) {
        _manualSyncing = false;
        _safeNotify();
      }
    }
  }

  Future<CloudPollOutcome> _pollCloudInternal({int waitSeconds = 0}) async {
    if (!_pluginEnabled ||
        _suspended ||
        !_state.cloudEnabled ||
        !_state.receiveEnabled ||
        _pollingCloud) {
      return const CloudPollOutcome.skipped(Duration.zero);
    }
    _pollingCloud = true;
    final stopwatch = Stopwatch()..start();
    final previousError = _lastError;
    try {
      final outcome = await _runtime.inbound.pollCloud(
        waitSeconds: waitSeconds,
      );
      _lastError = null;
      return outcome;
    } on SyncCancelledException {
      return CloudPollOutcome.skipped(stopwatch.elapsed);
    } on Object catch (error) {
      _lastError = error.toString();
      return CloudPollOutcome.failed(stopwatch.elapsed);
    } finally {
      _pollingCloud = false;
      if (_lastError != previousError) {
        _safeNotify();
      }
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
  }) => _mesh.sendAssets(
    assets: assets,
    intent: intent,
    targetMode: targetMode,
    targetDeviceIds: targetDeviceIds,
    targetGroupIds: targetGroupIds,
    cancelToken: cancelToken,
    persistFailureToOutbox: persistFailureToOutbox,
    existingOutboxAttempts: existingOutboxAttempts,
  );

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

  Future<void> _mutateState(
    WallpaperSyncPersistedState Function(WallpaperSyncPersistedState current)
    transform, {
    bool reconcile = false,
  }) async {
    final write = _stateWrites.then((_) async {
      final next = transform(_state);
      _state = next;
      await store.saveState(next);
    });
    _stateWrites = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    await write;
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
          await _mutateState((s) {
            if (s.lanPort != null && s.lanPort != 0) return s;
            return s.copyWith(lanPort: bound);
          });
          _runtime.syncConfiguredLanPort(bound);
        }
      }
    } catch (_) {
      _lastError = 'lan_connection_setup_failed';
      // Keep user's persisted lanEnabled preference intact while allowing Cloud
      // sync to run when LAN socket/TLS setup fails transiently.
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
  }) {
    if (appliedSyncAtUtc != null) {
      _runtime.noteLiveDesktopEffectiveAt(appliedSyncAtUtc);
    }
    return _mutateState(
      (s) =>
          s.recordProcessedEvent(eventId, appliedSyncAtUtc: appliedSyncAtUtc),
    );
  }

  Future<void> _persistCloudInbox({
    required String scope,
    required int cursor,
    required List<CloudInboxEntry> entries,
  }) => _mutateState(
    (s) => s.copyWith(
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

  String _resolveInboundSourceLabel(String deviceId) {
    for (final device in _cloudAuth?.devices ?? const <SyncDevice>[]) {
      if (device.id == deviceId) {
        final name = device.name.trim();
        if (name.isNotEmpty) return name;
      }
    }
    final peer = _directory.lookupPeer(deviceId);
    if (peer != null) {
      final name = peer.name.trim();
      if (name.isNotEmpty) return name;
    }
    return 'Cloud ($deviceId)';
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }
}
