import 'dart:async';
import 'dart:io';

import '../../models/wallpaper_asset.dart';
import '../../platform/portable_paths.dart';
import 'byos_storage.dart';
import 'cloud_transport.dart';
import 'dispatcher.dart';
import 'inbound_coordinator.dart';
import 'lan_discovery.dart';
import 'lan_identity.dart';
import 'lan_transport.dart';
import 'media_io.dart';
import 'models.dart';
import 'nat_traversal.dart';
import 'peer_directory.dart';
import 'peer_store.dart';
import 'receiver.dart';
import 'task_scope.dart';

const maxTransferHistoryEntries = 20;
const defaultCloudStandbyPollInterval = Duration(minutes: 5);

/// Owns LAN discovery/server, cloud transport, receiver, dispatcher, and transfers.
class WallpaperSyncRuntime {
  WallpaperSyncRuntime({
    required PortablePaths paths,
    required String Function() deviceIdProvider,
    required this.lanBindHost,
    required int Function() lanBindPortProvider,
    required this.enableLanDiscovery,
    required String lanMulticastAddress,
    required int lanDiscoveryPort,
    required this.cloudPollInterval,
    required this.cloudLongPollWait,
    this.cloudStandbyPollInterval = defaultCloudStandbyPollInterval,
    required this.startCloudPollImmediately,
    required WallpaperSyncCloudAuth? cloudAuth,
    required WallpaperSyncPeerDirectory directory,
    required this.listAssets,
    required WallpaperAsset? Function() activeDesktopAsset,
    required this.localName,
    required bool Function() isPluginActive,
    required this.isReceiveEnabled,
    required bool Function() isAutoApplyLiveEnabled,
    required bool Function() isRespectManualOverrideEnabled,
    required DateTime? Function() lastManualApplyUtc,
    required DateTime? Function() lastAppliedSyncUtc,
    required bool Function(String eventId) hasProcessedEvent,
    required Future<void> Function(String eventId, {DateTime? appliedSyncAtUtc})
    markEventProcessed,
    required ImportSyncedFileCallback importFile,
    required ApplySyncedDesktopCallback applySyncedDesktop,
    required SetSyncedFavoriteCallback setFavorite,
    required this.onPollTick,
    required Future<LanTlsIdentity> Function() identityProvider,
    required WallpaperSyncPersistedState Function() persistedState,
    required PersistCloudInbox persistInbox,
    required void Function(String? error) onError,
    required void Function(bool paused) onWifiPaused,
    required Future<void> Function()? checkCloudDownloadPolicy,
    required void Function(String sha256) onDesktopAppliedSha256,
    void Function(String originDeviceId, DateTime sentAtUtc)?
    onSyncedLiveDesktopOrigin,
    this.isRotationLeaderEligible,
    this.activeLeaderOriginDeviceId,
    this.isLanMeshCoveringCloud,
    ByosStorageConfig Function()? byosConfigProvider,
    required this.onChanged,
    required DateTime Function() clock,
  }) : _deviceIdProvider = deviceIdProvider,
       _lanBindPortProvider = lanBindPortProvider,
       _activeDesktopAsset = activeDesktopAsset,
       _lastManualApplyUtc = lastManualApplyUtc,
       _lastAppliedSyncUtc = lastAppliedSyncUtc,
       _tempDirectory = paths.temporary,
       _clock = clock,
       _directory = directory {
    cloudTransport = cloudAuth == null
        ? null
        : WallpaperSyncCloudTransport(auth: cloudAuth, clock: clock);
    discovery = LanDiscoveryService(
      multicastAddress: lanMulticastAddress,
      port: lanDiscoveryPort,
      clock: clock,
    );
    DateTime serverClock() => cloudTransport?.serverNowUtc ?? _clock().toUtc();
    receiver = WallpaperSyncReceiver(
      paths: paths,
      localDeviceIdProvider: deviceIdProvider,
      isPluginEnabled: isPluginActive,
      isReceiveEnabled: isReceiveEnabled,
      isAutoApplyLiveEnabled: isAutoApplyLiveEnabled,
      isRespectManualOverrideEnabled: isRespectManualOverrideEnabled,
      listLocalAssets: listAssets,
      activeDesktopAsset: activeDesktopAsset,
      lastManualApplyUtc: lastManualApplyUtc,
      lastAppliedSyncUtc: lastAppliedSyncUtc,
      hasProcessedEvent: hasProcessedEvent,
      markEventProcessed: markEventProcessed,
      importSyncedFile: importFile,
      applySyncedDesktop: applySyncedDesktop,
      setAssetFavorite: setFavorite,
      onDesktopAppliedSha256: onDesktopAppliedSha256,
      onSyncedLiveDesktopOrigin: onSyncedLiveDesktopOrigin,
      onTransferUpdate: upsertTransfer,
      serverClock: serverClock,
      clock: clock,
    );
    lanTransport = LanTransport(
      localDeviceIdProvider: deviceIdProvider,
      localName: localName,
      localPlatform: Platform.operatingSystem,
      isReceiveEnabled: () => isPluginActive() && isReceiveEnabled(),
      isRotationLeaderEligible: isRotationLeaderEligible,
      pairedPeers: () => directory.lanPeers,
      onPeerPaired: directory.savePairedPeer,
      onPeerUnpaired: (id) async {
        inbound.cancelPeer(id);
        await directory.unpairPeer(id);
        wakeCloudPollLoop();
      },
      identityProvider: identityProvider,
      bindLocalIdentity: directory.bindLocalIdentity,
      store: directory.store,
      onEventReceived: _handleLanEvent,
      resolveBlobFile: resolveOutgoingBlob,
      onAckReceived: (receipt) async => applyReceiptAck(receipt),
      onFeedManifestRequested: _handleFeedManifestRequest,
      onDesktopSnapshotRequested: _handleDesktopSnapshotRequest,
      tempDirectory: paths.temporary,
      clock: clock,
    );
    dispatcher = WallpaperSyncDispatcher(
      localDeviceIdProvider: deviceIdProvider,
      lanTransport: lanTransport,
      cloudTransport: cloudTransport,
      tasks: tasks,
      registerToken: registerToken,
      unregisterToken: unregisterToken,
      onTransferUpdate: upsertTransfer,
      onRetrySpec: rememberRetrySpec,
      onError: onError,
      resolveOutgoingBlob: resolveOutgoingBlob,
      rememberOutgoingBlob: rememberBlobPath,
      checkCloudDownloadPolicy: checkCloudDownloadPolicy,
      onWifiPaused: onWifiPaused,
      byosConfigProvider: byosConfigProvider,
      tempDirectory: paths.temporary,
      serverClock: serverClock,
      clock: clock,
    );
    inbound = WallpaperSyncInboundCoordinator(
      tasks: inboundTasks,
      receiver: receiver,
      cloud: cloudTransport,
      state: persistedState,
      persistInbox: persistInbox,
      canReceive: () => isPluginActive() && isReceiveEnabled(),
      registerToken: registerToken,
      unregisterToken: unregisterToken,
      checkCloudDownloadPolicy: checkCloudDownloadPolicy,
      onWifiPaused: onWifiPaused,
      markEventProcessed: (id) => markEventProcessed(id),
      byosConfigProvider: byosConfigProvider,
      tryDownloadFromPeers: _tryDownloadFromOnlinePeers,
      tempDirectory: paths.temporary,
      clock: clock,
    );
    natTraversal = UdpNatTraversal(clock: clock);
  }

  final String Function() _deviceIdProvider;
  final int Function() _lanBindPortProvider;
  final WallpaperAsset? Function() _activeDesktopAsset;
  final DateTime? Function() _lastManualApplyUtc;
  final DateTime? Function() _lastAppliedSyncUtc;
  final String _tempDirectory;
  String get deviceId => _deviceIdProvider();
  final String lanBindHost;
  final bool enableLanDiscovery;
  final Duration cloudPollInterval;
  final Duration cloudLongPollWait;
  final Duration cloudStandbyPollInterval;
  final bool startCloudPollImmediately;
  final bool Function()? isRotationLeaderEligible;
  final String? Function()? activeLeaderOriginDeviceId;
  final bool Function()? isLanMeshCoveringCloud;
  final List<WallpaperAsset> Function() listAssets;
  final String Function() localName;
  final bool Function() isReceiveEnabled;
  final Future<CloudPollOutcome?> Function({int waitSeconds}) onPollTick;
  final void Function() onChanged;
  final DateTime Function() _clock;
  final WallpaperSyncPeerDirectory _directory;

  late final LanDiscoveryService discovery;
  late final LanTransport lanTransport;
  late final UdpNatTraversal natTraversal;
  late final WallpaperSyncReceiver receiver;
  late final WallpaperSyncDispatcher dispatcher;
  late final WallpaperSyncInboundCoordinator inbound;
  final SyncTaskScope tasks = SyncTaskScope();
  final SyncTaskScope inboundTasks = SyncTaskScope();
  Future<void> _lifecycle = Future.value();
  WallpaperSyncCloudTransport? cloudTransport;

  final List<SyncTransferRecord> transfers = [];
  final Map<String, SyncCancelToken> activeTokens = {};
  final Map<String, SyncRetrySpec> retrySpecs = {};
  final Map<String, String> blobPathsBySha256 = {};

  int _lastConfiguredLanPort = 0;
  int _tempFileSeq = 0;
  DateTime? _lastDesktopEffectiveAtUtc;
  List<String> _cachedLanHosts = const [];
  List<String> get advertisedLanHosts => List.unmodifiable(_cachedLanHosts);
  bool _cloudLoopActive = false;
  int _cloudLoopEpoch = 0;
  Timer? _cloudDelayTimer;
  Completer<void>? _cloudDelayWake;

  void noteLiveDesktopEffectiveAt(DateTime utc) {
    final normalized = utc.toUtc();
    if (_lastDesktopEffectiveAtUtc == null ||
        normalized.isAfter(_lastDesktopEffectiveAtUtc!)) {
      _lastDesktopEffectiveAtUtc = normalized;
    }
  }

  Future<List<String>> refreshLanHosts() async {
    _cachedLanHosts = await listUsableLanHosts();
    return _cachedLanHosts;
  }

  void syncConfiguredLanPort(int port) {
    _lastConfiguredLanPort = port;
  }

  DateTime get serverNowUtc => cloudTransport?.serverNowUtc ?? _clock().toUtc();
  Duration get serverClockOffset =>
      cloudTransport?.serverClockOffset ?? Duration.zero;

  void registerToken(String id, SyncCancelToken token) =>
      activeTokens[id] = token;

  void unregisterToken(String id) => activeTokens.remove(id);

  void rememberRetrySpec(String id, SyncRetrySpec spec) =>
      retrySpecs[id] = spec;

  void rememberBlobPath(String sha256, String filePath) =>
      blobPathsBySha256[sha256.toLowerCase()] = filePath;

  void upsertTransfer(SyncTransferRecord record) {
    final idx = transfers.indexWhere((t) => t.id == record.id);
    if (idx == -1) {
      // Coalesce older terminal liveDesktop records for the same target so
      // rapid automatic rotations never flood the status list with duplicates.
      if (record.intent == WallpaperSyncIntent.liveDesktop) {
        for (var i = transfers.length - 1; i >= 0; i--) {
          final existing = transfers[i];
          if (existing.intent == WallpaperSyncIntent.liveDesktop &&
              existing.targetDeviceId == record.targetDeviceId &&
              existing.transport == record.transport &&
              existing.incoming == record.incoming &&
              !existing.canCancel &&
              existing.transferPhase != SyncTransferPhase.failed) {
            final removed = transfers.removeAt(i);
            retrySpecs.remove(removed.id);
          }
        }
      }
      transfers.insert(0, record);
      while (transfers.length > maxTransferHistoryEntries) {
        final evicted = transfers.removeLast();
        retrySpecs.remove(evicted.id);
      }
    } else {
      transfers[idx] = record;
    }
    onChanged();
  }

  void clearFinishedTransfers() {
    final before = transfers.length;
    transfers.removeWhere((t) {
      if (t.canCancel) return false;
      retrySpecs.remove(t.id);
      return true;
    });
    if (transfers.length != before) onChanged();
  }

  void applyReceiptAck(SyncEventReceipt receipt) {
    final idx = transfers.indexWhere(
      (t) =>
          t.eventId == receipt.eventId && t.targetDeviceId == receipt.deviceId,
    );
    if (idx == -1) return;
    transfers[idx] = transfers[idx].copyWith(
      transferPhase: receipt.transferState,
      applyPhase: receipt.applyState,
      reason: receipt.reason,
      updatedAtUtc: receipt.updatedAtUtc,
    );
    onChanged();
  }

  void cancelTransfer(String transferId) {
    activeTokens.remove(transferId)?.cancel();
    final idx = transfers.indexWhere((t) => t.id == transferId);
    if (idx != -1 && transfers[idx].canCancel) {
      transfers[idx] = transfers[idx].copyWith(
        transferPhase: SyncTransferPhase.cancelled,
        reason: 'cancelled',
        updatedAtUtc: _clock().toUtc(),
      );
      onChanged();
    }
  }

  Future<File?> resolveOutgoingBlob(String sha256) async {
    final normalized = sha256.toLowerCase();
    final cachedPath = blobPathsBySha256[normalized];
    if (cachedPath != null && await File(cachedPath).exists()) {
      return File(cachedPath);
    }
    for (final asset in listAssets()) {
      if (asset.contentHash?.toLowerCase() == normalized) {
        final file = File(asset.assetPath);
        if (await file.exists()) {
          blobPathsBySha256[normalized] = asset.assetPath;
          return file;
        }
      }
    }
    return null;
  }

  Future<void> reconcile({
    required bool active,
    required bool lanEnabled,
    required bool cloudEnabled,
  }) => _transition(
    () => _reconcile(
      active: active,
      lanEnabled: lanEnabled,
      cloudEnabled: cloudEnabled,
    ),
  );

  void wakeCloudPollLoop() {
    if (!_cloudLoopActive) return;
    _cloudDelayTimer?.cancel();
    _cloudDelayTimer = null;
    final wake = _cloudDelayWake;
    _cloudDelayWake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  Future<void> _transition(Future<void> Function() action) {
    final transition = _lifecycle.then((_) => action());
    _lifecycle = transition.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return transition;
  }

  Future<void> _reconcile({
    required bool active,
    required bool lanEnabled,
    required bool cloudEnabled,
  }) async {
    if (!active) {
      await _stopAll();
      return;
    }
    tasks.open();
    inboundTasks.open();
    if (lanEnabled) {
      await refreshLanHosts();
      final desiredPort = _lanBindPortProvider();
      if (lanTransport.running && desiredPort != _lastConfiguredLanPort) {
        await discovery.stop();
        await lanTransport.stop();
      }
      _lastConfiguredLanPort = desiredPort;
      await lanTransport.start(host: lanBindHost, port: desiredPort);
      if (enableLanDiscovery && !discovery.running) {
        await discovery.start(
          announcementBuilder: () => LanDiscoveryAnnouncement(
            deviceId: deviceId,
            name: localName(),
            platform: Platform.operatingSystem,
            httpPort: lanTransport.boundPort ?? 0,
            receiveEnabled: isReceiveEnabled(),
            rotationLeaderEligible: isRotationLeaderEligible?.call() ?? false,
            hosts: _cachedLanHosts,
          ),
          onPeerSeen: _directory.mergeDiscoveredPeer,
          onPeersStale: (ids) {
            _directory.markPeersOffline(ids);
            wakeCloudPollLoop();
          },
        );
      }
      if (!cloudEnabled) {
        await natTraversal.stop();
      }
    } else {
      await discovery.stop();
      await lanTransport.stop();
      await natTraversal.stop();
      wakeCloudPollLoop();
    }

    final shouldPollCloud = cloudEnabled && cloudTransport?.available == true;
    if (shouldPollCloud) {
      if (!_cloudLoopActive) {
        _startCloudPollLoop(immediate: startCloudPollImmediately);
      }
    } else {
      _stopCloudPollLoop();
    }
  }

  void _startCloudPollLoop({required bool immediate}) {
    _stopCloudPollLoop();
    _cloudLoopActive = true;
    final epoch = ++_cloudLoopEpoch;
    unawaited(_runCloudPollLoop(epoch, immediate: immediate));
  }

  void _stopCloudPollLoop() {
    _cloudLoopActive = false;
    _cloudLoopEpoch++;
    _cloudDelayTimer?.cancel();
    _cloudDelayTimer = null;
    final wake = _cloudDelayWake;
    _cloudDelayWake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  Future<void> _sleepPollLoop(Duration duration, int epoch) async {
    if (duration <= Duration.zero ||
        !_cloudLoopActive ||
        epoch != _cloudLoopEpoch) {
      return;
    }
    final completer = Completer<void>();
    _cloudDelayWake = completer;
    _cloudDelayTimer = Timer(duration, () {
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
    _cloudDelayTimer?.cancel();
    _cloudDelayTimer = null;
    if (identical(_cloudDelayWake, completer)) _cloudDelayWake = null;
  }

  Future<void> _runCloudPollLoop(int epoch, {required bool immediate}) async {
    if (!immediate) {
      await _sleepPollLoop(cloudPollInterval, epoch);
    }
    var consecutiveFailures = 0;
    const failureBackoffs = [
      Duration(seconds: 5),
      Duration(seconds: 15),
      Duration(seconds: 30),
    ];
    while (_cloudLoopActive && epoch == _cloudLoopEpoch) {
      if (cloudTransport?.available != true) break;
      final lanCovered = isLanMeshCoveringCloud?.call() == true;
      final waitSecs = lanCovered
          ? 0
          : cloudLongPollWait.inSeconds.clamp(0, 25);
      final outcome = await onPollTick(waitSeconds: waitSecs);
      if (!_cloudLoopActive || epoch != _cloudLoopEpoch) break;

      Duration nextDelay;
      if (outcome == null) {
        final idx = consecutiveFailures < failureBackoffs.length
            ? consecutiveFailures
            : failureBackoffs.length - 1;
        consecutiveFailures++;
        nextDelay = failureBackoffs[idx];
      } else {
        consecutiveFailures = 0;
        if (outcome.pausedForWifi) {
          nextDelay = cloudPollInterval;
        } else if (outcome.receivedEvents) {
          nextDelay = const Duration(milliseconds: 50);
        } else if (lanCovered) {
          // All authorized devices are directly reachable over LAN/Overlay P2P:
          // drop to ultra-light standby fallback to keep Cloud server load near zero.
          nextDelay = cloudStandbyPollInterval;
        } else if (waitSecs > 0 &&
            outcome.elapsed < const Duration(seconds: 2)) {
          // Server returned immediately with no events (legacy server without
          // long-poll support); fall back to periodic polling to avoid spinning.
          nextDelay = cloudPollInterval;
        } else {
          nextDelay = const Duration(milliseconds: 50);
        }
      }
      await _sleepPollLoop(nextDelay, epoch);
    }
  }

  Future<void> stopAll() => _transition(_stopAll);

  Future<void> resetAfterMaintenance() async {
    await stopAll();
    // Transfer history remains visible; an old retry plan or file lookup must
    // never address data from a different restored profile epoch.
    retrySpecs.clear();
    blobPathsBySha256.clear();
  }

  void abortNetwork() {
    _stopCloudPollLoop();
    tasks.cancelCurrent();
    inboundTasks.cancelCurrent();
    for (final token in activeTokens.values.toList()) {
      token.cancel();
    }
    if (cloudTransport?.auth case final AbortableWallpaperSyncCloudAuth auth) {
      auth.abortAll();
    }
  }

  Future<void> _stopAll() async {
    _stopCloudPollLoop();
    final drained = Future.wait([
      tasks.closeAndDrain(),
      inboundTasks.closeAndDrain(),
    ]);
    if (cloudTransport?.auth case final AbortableWallpaperSyncCloudAuth auth) {
      auth.abortAll();
    }
    for (var i = 0; i < transfers.length; i++) {
      if (transfers[i].canCancel) {
        transfers[i] = transfers[i].copyWith(
          transferPhase: SyncTransferPhase.cancelled,
          reason: 'sync_stopped',
          updatedAtUtc: _clock().toUtc(),
        );
      }
    }
    await discovery.stop();
    await lanTransport.stop();
    await natTraversal.stop();
    await drained;
    activeTokens.clear();
  }

  Future<DateTime> _resolveLiveDesktopEffectiveAtUtc(
    WallpaperAsset asset,
    File file,
  ) async {
    DateTime? latest = _lastDesktopEffectiveAtUtc;
    void consider(DateTime? candidate) {
      if (candidate == null) return;
      final utc = candidate.toUtc();
      if (latest == null || utc.isAfter(latest!)) latest = utc;
    }

    consider(_lastManualApplyUtc());
    consider(_lastAppliedSyncUtc());
    if (latest != null) return latest!;
    if (asset.createdAt != null) return asset.createdAt!.toUtc();
    try {
      return (await file.lastModified()).toUtc();
    } on Object {
      return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    }
  }

  Future<Map<String, Object?>?> _handleDesktopSnapshotRequest() async {
    final asset = _activeDesktopAsset();
    if (asset == null) return null;
    final file = File(asset.assetPath);
    if (!await file.exists()) return null;
    final item = await buildSyncItemFromAsset(asset, favorite: asset.favorite);
    rememberBlobPath(item.sha256, asset.assetPath);
    final effectiveAtUtc = await _resolveLiveDesktopEffectiveAtUtc(asset, file);
    return {
      'originDeviceId': activeLeaderOriginDeviceId?.call() ?? deviceId,
      'sentAtUtc': effectiveAtUtc.toIso8601String(),
      'item': item.toJson(),
    };
  }

  /// Torrent-style multi-peer blob fetch: tries online paired peers sorted by
  /// lowest measured RTT, verifies SHA-256 on a staging file, and streams into
  /// [sink] only after verification succeeds (leaving [sink] untouched on miss).
  Future<bool> _tryDownloadFromOnlinePeers(
    SyncWallpaperItem item,
    IOSink sink,
    void Function(int receivedBytes, int totalBytes) onProgress,
    SyncCancelToken cancelToken,
  ) async {
    if (!lanTransport.running) return false;
    final peers = _directory.lanPeers
        .where((p) => p.paired && p.online && p.deviceId != deviceId)
        .toList();
    if (peers.isEmpty) return false;
    peers.sort((a, b) {
      final ra = lanTransport.lastRttForPeer(a.deviceId);
      final rb = lanTransport.lastRttForPeer(b.deviceId);
      if (ra == null && rb == null) return a.deviceId.compareTo(b.deviceId);
      if (ra == null) return 1;
      if (rb == null) return -1;
      return ra.compareTo(rb);
    });
    final expected = item.sha256.toLowerCase();
    for (final peer in peers) {
      cancelToken.throwIfCancelled();
      final stagingDir = Directory(_tempDirectory);
      await stagingDir.create(recursive: true);
      final part = File(
        '$_tempDirectory${Platform.pathSeparator}peer-mesh-$expected-${++_tempFileSeq}.part',
      );
      IOSink? partSink;
      try {
        partSink = part.openWrite();
        await lanTransport.downloadBlob(
          peer: peer,
          sha256: expected,
          sink: partSink,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
        await partSink.flush();
        await partSink.close();
        partSink = null;
        if (await computeFileSha256(part) != expected) continue;
        await for (final chunk in part.openRead()) {
          cancelToken.throwIfCancelled();
          sink.add(chunk);
        }
        return true;
      } on SyncCancelledException {
        rethrow;
      } on Object {
        // Peer lacked blob or dropped connection; try next online peer.
      } finally {
        if (partSink != null) {
          try {
            await partSink.close();
          } on Object {
            // Ignore close errors.
          }
        }
        try {
          if (await part.exists()) await part.delete();
        } on Object {
          // Ignore temp cleanup errors.
        }
      }
    }
    return false;
  }

  Future<SyncEventReceipt> receiveLanEvent(
    WallpaperSyncEvent event,
    LanPeer sender,
  ) => _handleLanEvent(event, sender);

  Future<SyncEventReceipt> _handleLanEvent(
    WallpaperSyncEvent event,
    LanPeer sender,
  ) async {
    return inbound.receiveLan(
      event: event,
      sourceLabel: sender.name,
      downloadBlob: (item, sink, onProgress, ct) async {
        final pushed = lanTransport.lookupPushedBlob(item.sha256);
        if (pushed != null && await pushed.exists()) {
          final total = await pushed.length();
          var copied = 0;
          await for (final chunk in pushed.openRead()) {
            ct.throwIfCancelled();
            sink.add(chunk);
            copied += chunk.length;
            onProgress(copied, total);
          }
          return;
        }
        await lanTransport.downloadBlob(
          peer: sender,
          sha256: item.sha256,
          sink: sink,
          onProgress: onProgress,
          cancelToken: ct,
        );
      },
    );
  }

  Future<List<Map<String, Object?>>> _handleFeedManifestRequest({
    required List<String> sourcePluginIds,
    required List<String> excludeHashes,
    required int limit,
  }) async {
    final excluded = excludeHashes.map((e) => e.toLowerCase()).toSet();
    final filterPlugins = sourcePluginIds.toSet();
    final out = <Map<String, Object?>>[];
    for (final asset in listAssets()) {
      final pluginId = asset.sourcePluginId;
      if (pluginId == null || pluginId.isEmpty) continue;
      if (filterPlugins.isNotEmpty && !filterPlugins.contains(pluginId)) {
        continue;
      }
      final hash = asset.contentHash?.toLowerCase();
      if (hash == null || !isValidSha256Hex(hash) || excluded.contains(hash)) {
        continue;
      }
      final file = File(asset.assetPath);
      if (!await file.exists()) continue;
      final size = await file.length();
      if (size <= 0 || size > maxSyncedWallpaperBytes) continue;
      rememberBlobPath(hash, asset.assetPath);
      out.add({
        'sha256': hash,
        'bytes': size,
        'source_plugin_id': pluginId,
        'source_instance_id': asset.sourceInstanceId ?? '',
        'source_item_id': asset.id,
        'source_page_url': asset.sourceUri,
        'title': asset.title,
        if (asset.description != null) 'description': asset.description,
        'author': asset.author,
        'license': asset.license,
        if (asset.attributionText != null)
          'attribution_text': asset.attributionText,
        'tags': asset.tags,
        'width': asset.width,
        'height': asset.height,
      });
      if (out.length >= limit) break;
    }
    return List.unmodifiable(out);
  }

  static String defaultDeviceName() {
    try {
      final host = Platform.localHostname.trim();
      if (host.isNotEmpty) return host;
    } on Object {
      // Fallback below.
    }
    return 'Still ${Platform.operatingSystem}';
  }
}
