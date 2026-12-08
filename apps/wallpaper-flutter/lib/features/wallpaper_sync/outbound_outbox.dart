import 'dart:async';
import 'dart:io';

import '../../models/wallpaper_asset.dart';
import 'models.dart';
import 'peer_store.dart';

const defaultOutboxBackoffSchedule = <Duration>[
  Duration(seconds: 5),
  Duration(seconds: 15),
  Duration(seconds: 45),
  Duration(minutes: 2),
  Duration(minutes: 5),
];

/// Maps plugin configuration keys onto persisted wallpaper-sync runtime state.
({WallpaperSyncPersistedState state, bool shouldReconcile, bool cancelInbound})
mergePluginConfigIntoSyncState(
  WallpaperSyncPersistedState current,
  Map<String, Object?> config,
) {
  var next = current;
  var shouldReconcile = false;
  var cancelInbound = false;

  if (config.containsKey('device_alias')) {
    final raw = config['device_alias'];
    final alias = raw is String ? trimOrNull(raw) : null;
    if (alias != next.localDeviceAlias) {
      next = alias == null
          ? next.copyWith(clearLocalDeviceAlias: true)
          : next.copyWith(localDeviceAlias: alias);
    }
  }
  if (config['lan_enabled'] is bool &&
      config['lan_enabled'] != next.lanEnabled) {
    next = next.copyWith(lanEnabled: config['lan_enabled'] as bool);
    shouldReconcile = true;
  }
  if (config['lan_port'] is num) {
    final port = (config['lan_port'] as num).toInt();
    if ((port == 0 || (port >= 1024 && port <= 65535)) &&
        port != next.lanPort) {
      next = next.copyWith(lanPort: port);
      shouldReconcile = true;
    }
  }
  if (config['cloud_enabled'] is bool &&
      config['cloud_enabled'] != next.cloudEnabled) {
    final enabled = config['cloud_enabled'] as bool;
    if (!enabled) cancelInbound = true;
    next = next.copyWith(
      cloudEnabled: enabled,
      cloudEnabledExplicitlyDisabled: !enabled,
    );
    shouldReconcile = true;
  }
  if (config['auto_send_desktop'] is bool) {
    next = next.copyWith(autoSendDesktop: config['auto_send_desktop'] as bool);
  }
  if (config['auto_receive_desktop'] is bool) {
    final enabled = config['auto_receive_desktop'] as bool;
    if (!enabled) cancelInbound = true;
    next = next.copyWith(receiveEnabled: enabled, autoApplyLive: enabled);
  }
  if (config['respect_manual_override'] is bool) {
    next = next.copyWith(
      respectManualOverride: config['respect_manual_override'] as bool,
    );
  }
  if (config['target_mode'] is String) {
    try {
      next = next.copyWith(
        targetMode: WallpaperSyncTargetMode.fromWire(
          config['target_mode'] as String,
        ),
      );
    } on FormatException {
      // Ignore unrecognized target_mode from plugin config.
    }
  }

  return (
    state: next,
    shouldReconcile: shouldReconcile,
    cancelInbound: cancelInbound,
  );
}

typedef OutboundLiveSendCallback = Future<List<SyncTransferRecord>> Function({
  required WallpaperAsset asset,
  required WallpaperSyncTargetMode targetMode,
  required List<String> targetDeviceIds,
  required List<String> targetGroupIds,
  SyncCancelToken? cancelToken,
  int existingOutboxAttempts,
});

/// Owns debounced latest-wins auto-send, same-SHA dedup, and durable outbox
/// exponential backoff retries for live desktop wallpaper sync.
class WallpaperSyncOutboundOutbox {
  WallpaperSyncOutboundOutbox({
    required this.autoSendDebounce,
    required this.backoffSchedule,
    required this.isActive,
    required this.hasAvailableTransport,
    required this.listAssets,
    required this.state,
    required this.updateState,
    required this.sendLiveAsset,
    required this.onChanged,
    required DateTime Function() clock,
  }) : _clock = clock;

  final Duration autoSendDebounce;
  final List<Duration> backoffSchedule;
  final bool Function() isActive;
  final bool Function() hasAvailableTransport;
  final List<WallpaperAsset> Function() listAssets;
  final WallpaperSyncPersistedState Function() state;
  final Future<void> Function(WallpaperSyncPersistedState next) updateState;
  final OutboundLiveSendCallback sendLiveAsset;
  final void Function() onChanged;
  final DateTime Function() _clock;

  bool _flushing = false;
  bool _disposed = false;
  String? _lastSyncedDesktopSha256;
  Timer? _debounceTimer;
  Timer? _retryTimer;
  SyncCancelToken? _activeAutoToken;

  bool get flushing => _flushing;
  String? get lastSyncedDesktopSha256 => _lastSyncedDesktopSha256;

  void noteSyncedSha256(String sha256) {
    _lastSyncedDesktopSha256 = sha256.toLowerCase();
  }

  void cancelPending() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _activeAutoToken?.cancel();
    _activeAutoToken = null;
  }

  void cancelAutoDebounce() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _activeAutoToken?.cancel();
    _activeAutoToken = null;
  }

  void scheduleAutoSend(
    WallpaperAsset asset, {
    bool fromAutomaticRotation = false,
    void Function(Object error)? onError,
  }) {
    final snapshot = state();
    if (_disposed || !isActive() || !snapshot.autoSendDesktop) return;
    if (fromAutomaticRotation && !snapshot.syncAutomaticRotation) return;
    if (!hasAvailableTransport()) return;
    final hash = asset.contentHash?.toLowerCase();
    if (hash != null &&
        hash.isNotEmpty &&
        hash == _lastSyncedDesktopSha256 &&
        snapshot.pendingLiveDesktop == null) {
      return;
    }
    cancelAutoDebounce();
    final token = SyncCancelToken();
    _activeAutoToken = token;
    _debounceTimer = Timer(autoSendDebounce, () {
      _debounceTimer = null;
      if (_disposed || token.isCancelled) return;
      unawaited(
        _runAutoSend(asset, token).catchError((Object error) {
          onError?.call(error);
        }),
      );
    });
  }

  Future<void> _runAutoSend(WallpaperAsset asset, SyncCancelToken token) async {
    final snapshot = state();
    if (_disposed || !isActive() || token.isCancelled) return;
    final hash = asset.contentHash?.toLowerCase();
    if (hash != null &&
        hash.isNotEmpty &&
        hash == _lastSyncedDesktopSha256 &&
        snapshot.pendingLiveDesktop == null) {
      return;
    }
    await sendLiveAsset(
      asset: asset,
      targetMode: snapshot.targetMode,
      targetDeviceIds: snapshot.selectedDeviceIds,
      targetGroupIds: snapshot.selectedGroupIds,
      cancelToken: token,
      existingOutboxAttempts: 0,
    );
  }

  Future<void> reconcileAfterDispatch({
    required WallpaperAsset asset,
    required String sha256,
    required WallpaperSyncTargetMode targetMode,
    required List<String> targetDeviceIds,
    required List<String> targetGroupIds,
    required List<SyncTransferRecord> results,
    required bool hasOfflinePairedLan,
    required int existingAttempts,
  }) async {
    bool isPermanentCloudFailure(SyncTransferRecord record) {
      if (record.transport != SyncTransportKind.cloud ||
          record.transferPhase != SyncTransferPhase.failed) {
        return false;
      }
      final reason = (record.reason ?? '').toLowerCase();
      return reason.contains('local_file_requires_lan_or_byos') ||
          reason.contains('local_file_requires_lan_or_self_hosted') ||
          reason.contains('blob_quota_exceeded') ||
          reason.contains('blob quota') ||
          reason.contains('quota exceeded') ||
          reason.contains('quota_exceeded') ||
          reason.contains('payload_too_large') ||
          reason.contains('http 413') ||
          reason.contains('sync_entitlement_required') ||
          reason.contains('device_limit_reached') ||
          reason.contains('bad_request') ||
          reason.contains('402') ||
          reason.contains('403') ||
          reason.contains('413');
    }

    final anyFailedOrPaused = results.any(
      (r) =>
          !isPermanentCloudFailure(r) &&
          (r.transferPhase == SyncTransferPhase.failed ||
              (r.transferPhase == SyncTransferPhase.pending &&
                  r.reason == 'paused_wifi_only')),
    );
    final anySucceeded = results.any(
      (r) =>
          r.transferPhase == SyncTransferPhase.receivedVerified ||
          r.transferPhase == SyncTransferPhase.reusedLocal,
    );
    final cloudFailedOrPaused = results.any(
      (r) =>
          r.transport == SyncTransportKind.cloud &&
          !isPermanentCloudFailure(r) &&
          (r.transferPhase == SyncTransferPhase.failed ||
              (r.transferPhase == SyncTransferPhase.pending &&
                  r.reason == 'paused_wifi_only')),
    );
    final needsRetry =
        cloudFailedOrPaused ||
        (!anySucceeded && (anyFailedOrPaused || hasOfflinePairedLan));

    final normalizedSha = sha256.toLowerCase();
    final currentPending = state().pendingLiveDesktop;
    final matchesCurrentPending =
        currentPending == null ||
        (currentPending.assetId == asset.id &&
            (currentPending.sha256 == null ||
                currentPending.sha256!.toLowerCase() == normalizedSha));

    if (!needsRetry) {
      _lastSyncedDesktopSha256 = normalizedSha;
      if (currentPending != null && matchesCurrentPending) {
        _retryTimer?.cancel();
        _retryTimer = null;
        await updateState(state().copyWith(clearPendingLiveDesktop: true));
      }
      return;
    }

    if (!matchesCurrentPending) {
      // A newer live desktop selection already superseded this outbox entry.
      return;
    }

    final nextAttempts = existingAttempts + 1;
    final outbox = PendingLiveDesktopOutbox(
      assetId: asset.id,
      assetPath: asset.assetPath,
      sha256: normalizedSha,
      targetMode: targetMode,
      targetDeviceIds: List.unmodifiable(targetDeviceIds),
      targetGroupIds: List.unmodifiable(targetGroupIds),
      enqueuedAtUtc: _clock().toUtc(),
      attempts: nextAttempts,
    );
    await updateState(state().copyWith(pendingLiveDesktop: outbox));
    scheduleFlush(_backoffForAttempt(nextAttempts));
  }

  void scheduleFlush(Duration delay) {
    if (_disposed || !isActive()) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      unawaited(flush());
    });
  }

  Future<void> flush() async {
    if (_disposed || !isActive() || _flushing) return;
    final pending = state().pendingLiveDesktop;
    if (pending == null) return;
    _retryTimer?.cancel();
    _retryTimer = null;

    final asset = _resolveAsset(pending);
    if (asset == null || !await File(asset.assetPath).exists()) {
      await updateState(state().copyWith(clearPendingLiveDesktop: true));
      return;
    }
    if (!hasAvailableTransport()) {
      scheduleFlush(_backoffForAttempt(pending.attempts));
      return;
    }

    _flushing = true;
    onChanged();
    try {
      await sendLiveAsset(
        asset: asset,
        targetMode: pending.targetMode,
        targetDeviceIds: pending.targetDeviceIds,
        targetGroupIds: pending.targetGroupIds,
        existingOutboxAttempts: pending.attempts,
      );
    } on Object {
      final latestPending = state().pendingLiveDesktop;
      final stillSameEntry =
          latestPending != null &&
          latestPending.assetId == pending.assetId &&
          latestPending.sha256 == pending.sha256 &&
          latestPending.enqueuedAtUtc == pending.enqueuedAtUtc;
      if (!_disposed && stillSameEntry) {
        final nextAttempts = pending.attempts + 1;
        await updateState(
          state().copyWith(
            pendingLiveDesktop: pending.withAttempts(nextAttempts),
          ),
        );
        scheduleFlush(_backoffForAttempt(nextAttempts));
      }
    } finally {
      _flushing = false;
      onChanged();
    }
  }

  Duration _backoffForAttempt(int attempt) {
    if (backoffSchedule.isEmpty) return const Duration(seconds: 5);
    final idx = (attempt - 1).clamp(0, backoffSchedule.length - 1);
    return backoffSchedule[idx];
  }

  WallpaperAsset? _resolveAsset(PendingLiveDesktopOutbox pending) {
    final assets = listAssets();
    for (final asset in assets) {
      if (asset.id == pending.assetId) return asset;
    }
    if (pending.sha256 != null) {
      final hash = pending.sha256!.toLowerCase();
      for (final asset in assets) {
        if (asset.contentHash?.toLowerCase() == hash) return asset;
      }
    }
    for (final asset in assets) {
      if (asset.assetPath == pending.assetPath) return asset;
    }
    return null;
  }

  void dispose() {
    _disposed = true;
    cancelPending();
  }
}
