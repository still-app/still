import 'dart:async';
import 'dart:io';

import '../../models/wallpaper_asset.dart';
import '../../platform/portable_paths.dart';
import '../../services/download_policy.dart';
import 'media_io.dart';
import 'models.dart';

typedef ImportSyncedFileCallback = Future<WallpaperAsset> Function({
  required String filePath,
  required String sha256,
  required SyncWallpaperMetadata metadata,
  required bool favorite,
});

typedef ApplySyncedDesktopCallback = Future<void> Function(
  WallpaperAsset asset, {
  required String eventId,
  required DateTime sentAtUtc,
  required void Function() checkAdmission,
});

class _SupersededSyncEvent implements Exception {
  const _SupersededSyncEvent(this.phase, this.reason);
  final SyncApplyPhase phase;
  final String reason;
}

typedef SetSyncedFavoriteCallback = Future<void> Function(
  WallpaperAsset asset,
  bool favorite,
);

typedef SyncBlobDownloader = Future<void> Function(
  SyncWallpaperItem item,
  IOSink sink,
  void Function(int received, int total) onProgress,
  SyncCancelToken cancelToken,
);

class WallpaperSyncReceiver {
  WallpaperSyncReceiver({
    required this.paths,
    String? localDeviceId,
    String Function()? localDeviceIdProvider,
    required this.isPluginEnabled,
    required this.isReceiveEnabled,
    required this.isAutoApplyLiveEnabled,
    bool Function()? isRespectManualOverrideEnabled,
    required this.listLocalAssets,
    WallpaperAsset? Function()? activeDesktopAsset,
    required this.lastManualApplyUtc,
    required this.lastAppliedSyncUtc,
    required this.hasProcessedEvent,
    required this.markEventProcessed,
    required this.importSyncedFile,
    required this.applySyncedDesktop,
    required this.setAssetFavorite,
    this.onDesktopAppliedSha256,
    this.onSyncedLiveDesktopOrigin,
    this.onTransferUpdate,
    DateTime Function()? serverClock,
    DateTime Function()? clock,
  }) : assert(localDeviceId != null || localDeviceIdProvider != null),
       _localDeviceIdStatic = localDeviceId,
       _localDeviceIdProvider = localDeviceIdProvider,
       _isRespectManualOverrideEnabled =
           isRespectManualOverrideEnabled ?? (() => true),
       _activeDesktopAsset = activeDesktopAsset,
       _clock = clock ?? DateTime.now,
       _serverClock = serverClock ?? clock ?? DateTime.now;

  final PortablePaths paths;
  final String? _localDeviceIdStatic;
  final String Function()? _localDeviceIdProvider;
  String get localDeviceId =>
      _localDeviceIdProvider?.call() ?? _localDeviceIdStatic!;
  final bool Function() isPluginEnabled;
  final bool Function() isReceiveEnabled;
  final bool Function() isAutoApplyLiveEnabled;
  final bool Function() _isRespectManualOverrideEnabled;
  final List<WallpaperAsset> Function() listLocalAssets;
  final WallpaperAsset? Function()? _activeDesktopAsset;
  final DateTime? Function() lastManualApplyUtc;
  final DateTime? Function() lastAppliedSyncUtc;
  final bool Function(String eventId) hasProcessedEvent;
  final Future<void> Function(String eventId, {DateTime? appliedSyncAtUtc})
  markEventProcessed;
  final ImportSyncedFileCallback importSyncedFile;
  final ApplySyncedDesktopCallback applySyncedDesktop;
  final SetSyncedFavoriteCallback setAssetFavorite;
  final void Function(String sha256)? onDesktopAppliedSha256;
  final void Function(String originDeviceId, DateTime sentAtUtc)?
  onSyncedLiveDesktopOrigin;
  final void Function(SyncTransferRecord record)? onTransferUpdate;
  final DateTime Function() _clock;
  final DateTime Function() _serverClock;

  Future<SyncEventReceipt> handleEvent({
    required WallpaperSyncEvent event,
    required SyncTransportKind transport,
    required String sourceLabel,
    required SyncBlobDownloader downloadBlob,
    SyncCancelToken? cancelToken,
    void Function()? checkAdmission,
  }) async {
    final precheck = await _precheck(event);
    if (precheck != null) return precheck;

    final token = cancelToken ?? SyncCancelToken();
    void checkpoint({bool applying = false}) {
      token.throwIfCancelled();
      checkAdmission?.call();
      if (!isPluginEnabled() || !isReceiveEnabled()) {
        throw const SyncCancelledException('receive_disabled');
      }
      if (event.expiresAtUtc != null &&
          !_serverClock().toUtc().isBefore(event.expiresAtUtc!)) {
        throw const _SupersededSyncEvent(
          SyncApplyPhase.skippedSuperseded,
          'event_expired',
        );
      }
      if (event.intent == WallpaperSyncIntent.liveDesktop) {
        if (_isRespectManualOverrideEnabled()) {
          final manual = lastManualApplyUtc()?.toUtc();
          if (manual != null && !event.sentAtUtc.isAfter(manual)) {
            throw const _SupersededSyncEvent(
              SyncApplyPhase.skippedManualOverride,
              'manual_override',
            );
          }
        }
        final newer = lastAppliedSyncUtc()?.toUtc();
        if (newer != null && !event.sentAtUtc.isAfter(newer)) {
          throw const _SupersededSyncEvent(
            SyncApplyPhase.skippedSuperseded,
            'superseded_by_newer_sync',
          );
        }
        if (applying && !isAutoApplyLiveEnabled()) {
          throw const _SupersededSyncEvent(
            SyncApplyPhase.rejectedDisabled,
            'auto_apply_disabled',
          );
        }
      }
    }

    final totalBytes = event.items.fold<int>(0, (s, i) => s + i.bytes);
    var record = SyncTransferRecord(
      id: 'in-${event.eventId}',
      eventId: event.eventId,
      targetDeviceId: event.originDeviceId,
      targetLabel: sourceLabel,
      transport: transport,
      intent: event.intent,
      incoming: true,
      itemCount: event.items.length,
      bytesTransferred: 0,
      totalBytes: totalBytes,
      transferPhase: SyncTransferPhase.downloading,
      applyPhase: event.intent == WallpaperSyncIntent.liveDesktop
          ? SyncApplyPhase.pending
          : SyncApplyPhase.notApplicable,
      updatedAtUtc: _clock().toUtc(),
    );
    onTransferUpdate?.call(record);

    final resolved = <WallpaperAsset>[];
    var downloadedAny = false;
    var doneBytes = 0;
    try {
      await Directory(paths.temporary).create(recursive: true);
      for (var i = 0; i < event.items.length; i++) {
        checkpoint();
        final item = event.items[i];
        final existing = _findLocalAsset(item);
        if (existing != null) {
          // A prior attempt may have imported bytes but failed to save text.
          // Complete the same durable import contract before acknowledging reuse.
          resolved.add(
            await importSyncedFile(
              filePath: existing.assetPath,
              sha256: existing.contentHash?.toLowerCase() ?? item.sha256,
              metadata: item.metadata,
              favorite: item.favorite,
            ),
          );
          doneBytes += item.bytes;
          record = _emitProgress(record, doneBytes);
          continue;
        }
        downloadedAny = true;
        resolved.add(
          await _downloadAndImport(
            event: event,
            item: item,
            index: i,
            downloadBlob: downloadBlob,
            cancelToken: token,
            checkAdmission: checkpoint,
            onProgress: (r, _) => record = _emitProgress(record, doneBytes + r),
          ),
        );
        doneBytes += item.bytes;
      }
      return await _finalize(
        event: event,
        assets: resolved,
        record: record,
        totalBytes: totalBytes,
        reusedAll: !downloadedAny,
        checkAdmission: checkpoint,
      );
    } on _SupersededSyncEvent catch (rejection) {
      token.throwIfCancelled();
      await markEventProcessed(event.eventId);
      _emitFinal(
        record,
        doneBytes,
        SyncTransferPhase.reusedLocal,
        rejection.phase,
        rejection.reason,
      );
      return _receipt(
        event.eventId,
        SyncTransferPhase.reusedLocal,
        !downloadedAny,
        rejection.phase,
        rejection.reason,
      );
    } on WifiRequired {
      _emitFinal(
        record,
        doneBytes,
        SyncTransferPhase.pending,
        event.intent == WallpaperSyncIntent.liveDesktop
            ? SyncApplyPhase.pending
            : SyncApplyPhase.notApplicable,
        'paused_wifi_only',
      );
      rethrow;
    } on SyncCancelledException {
      return _fail(
        event.eventId,
        record,
        SyncTransferPhase.cancelled,
        'cancelled',
      );
    } on Object catch (error) {
      return _fail(
        event.eventId,
        record,
        SyncTransferPhase.failed,
        error.toString(),
      );
    }
  }

  Future<SyncEventReceipt?> _precheck(WallpaperSyncEvent event) async {
    if (event.originDeviceId == localDeviceId) {
      return _receipt(
        event.eventId,
        SyncTransferPhase.reusedLocal,
        true,
        SyncApplyPhase.skippedSuperseded,
        'origin_self',
      );
    }
    if (hasProcessedEvent(event.eventId)) {
      return _receipt(
        event.eventId,
        SyncTransferPhase.reusedLocal,
        true,
        SyncApplyPhase.skippedSuperseded,
        'duplicate_event',
      );
    }
    if (!isPluginEnabled() || !isReceiveEnabled()) {
      return _receipt(
        event.eventId,
        SyncTransferPhase.cancelled,
        false,
        SyncApplyPhase.rejectedDisabled,
        !isPluginEnabled() ? 'plugin_disabled' : 'receive_disabled',
      );
    }
    if (event.expiresAtUtc != null &&
        _serverClock().toUtc().isAfter(event.expiresAtUtc!)) {
      await markEventProcessed(event.eventId);
      return _receipt(
        event.eventId,
        SyncTransferPhase.cancelled,
        false,
        SyncApplyPhase.skippedSuperseded,
        'event_expired',
      );
    }
    if (event.intent == WallpaperSyncIntent.liveDesktop) {
      if (_isRespectManualOverrideEnabled()) {
        final manualAt = lastManualApplyUtc()?.toUtc();
        if (manualAt != null && !event.sentAtUtc.isAfter(manualAt)) {
          await markEventProcessed(event.eventId);
          return _receipt(
            event.eventId,
            SyncTransferPhase.reusedLocal,
            true,
            SyncApplyPhase.skippedManualOverride,
            'manual_override',
          );
        }
      }
      final lastSyncAt = lastAppliedSyncUtc()?.toUtc();
      if (lastSyncAt != null && !event.sentAtUtc.isAfter(lastSyncAt)) {
        await markEventProcessed(event.eventId);
        return _receipt(
          event.eventId,
          SyncTransferPhase.reusedLocal,
          true,
          SyncApplyPhase.skippedSuperseded,
          'superseded_by_newer_sync',
        );
      }
    }
    return null;
  }

  Future<SyncEventReceipt> _finalize({
    required WallpaperSyncEvent event,
    required List<WallpaperAsset> assets,
    required SyncTransferRecord record,
    required int totalBytes,
    required bool reusedAll,
    required void Function({bool applying}) checkAdmission,
  }) async {
    checkAdmission();
    final transfer = reusedAll
        ? SyncTransferPhase.reusedLocal
        : SyncTransferPhase.receivedVerified;
    if (event.intent == WallpaperSyncIntent.collectionCopy) {
      for (final asset in assets) {
        checkAdmission();
        if (!asset.favorite) await setAssetFavorite(asset, true);
      }
      checkAdmission();
      await markEventProcessed(event.eventId);
      _emitFinal(record, totalBytes, transfer, SyncApplyPhase.notApplicable);
      return _receipt(
        event.eventId,
        transfer,
        reusedAll,
        SyncApplyPhase.notApplicable,
      );
    }
    if (!isAutoApplyLiveEnabled()) {
      await markEventProcessed(event.eventId);
      _emitFinal(
        record,
        totalBytes,
        transfer,
        SyncApplyPhase.rejectedDisabled,
        'auto_apply_disabled',
      );
      return _receipt(
        event.eventId,
        transfer,
        reusedAll,
        SyncApplyPhase.rejectedDisabled,
        'auto_apply_disabled',
      );
    }
    final targetSha = event.items.first.sha256.toLowerCase();
    final activeSha = _activeDesktopAsset?.call()?.contentHash?.toLowerCase();
    if (activeSha != null && activeSha == targetSha) {
      await markEventProcessed(
        event.eventId,
        appliedSyncAtUtc: event.sentAtUtc,
      );
      onDesktopAppliedSha256?.call(targetSha);
      onSyncedLiveDesktopOrigin?.call(event.originDeviceId, event.sentAtUtc);
      _emitFinal(
        record,
        totalBytes,
        transfer,
        SyncApplyPhase.applied,
        'already_active',
      );
      return _receipt(
        event.eventId,
        transfer,
        reusedAll,
        SyncApplyPhase.applied,
        'already_active',
      );
    }
    await applySyncedDesktop(
      assets.first,
      eventId: event.eventId,
      sentAtUtc: event.sentAtUtc,
      checkAdmission: () => checkAdmission(applying: true),
    );
    await markEventProcessed(event.eventId, appliedSyncAtUtc: event.sentAtUtc);
    onDesktopAppliedSha256?.call(targetSha);
    onSyncedLiveDesktopOrigin?.call(event.originDeviceId, event.sentAtUtc);
    _emitFinal(record, totalBytes, transfer, SyncApplyPhase.applied);
    return _receipt(event.eventId, transfer, reusedAll, SyncApplyPhase.applied);
  }

  WallpaperAsset? _findLocalAsset(SyncWallpaperItem item) {
    final targetHash = item.sha256.toLowerCase();
    final assets = listLocalAssets();
    for (final asset in assets) {
      if (asset.contentHash?.toLowerCase() == targetHash) return asset;
    }
    final pluginId = item.metadata.sourcePluginId;
    final itemId = item.metadata.sourceItemId;
    if (pluginId != null && itemId != null) {
      for (final asset in assets) {
        if (asset.sourcePluginId == pluginId && asset.id == itemId) {
          return asset;
        }
      }
    }
    final sourceUri = item.metadata.sourceUri;
    if (sourceUri != null && sourceUri.isNotEmpty) {
      for (final asset in assets) {
        if (asset.sourceUri == sourceUri) return asset;
      }
    }
    return null;
  }

  Future<WallpaperAsset> _downloadAndImport({
    required WallpaperSyncEvent event,
    required SyncWallpaperItem item,
    required int index,
    required SyncBlobDownloader downloadBlob,
    required SyncCancelToken cancelToken,
    required void Function() checkAdmission,
    required void Function(int received, int total) onProgress,
  }) => withVerifiedDownloadedWallpaper(
    tempDirectory: paths.temporary,
    eventId: event.eventId,
    itemIndex: index,
    expectedSha256: item.sha256,
    verifyExactSha256: item.blobUploaded,
    cancelToken: cancelToken,
    writeBlob: (sink) => downloadBlob(item, sink, onProgress, cancelToken),
    onVerified: (filePath, actualHash) {
      checkAdmission();
      return importSyncedFile(
        filePath: filePath,
        sha256: actualHash,
        metadata: item.metadata,
        favorite:
            event.intent == WallpaperSyncIntent.collectionCopy || item.favorite,
      );
    },
  );

  SyncTransferRecord _emitProgress(SyncTransferRecord record, int bytes) {
    final next = record.copyWith(
      bytesTransferred: bytes,
      updatedAtUtc: _clock().toUtc(),
    );
    onTransferUpdate?.call(next);
    return next;
  }

  void _emitFinal(
    SyncTransferRecord record,
    int totalBytes,
    SyncTransferPhase transfer,
    SyncApplyPhase apply, [
    String? reason,
  ]) => onTransferUpdate?.call(
    record.copyWith(
      bytesTransferred: totalBytes,
      transferPhase: transfer,
      applyPhase: apply,
      reason: reason,
      updatedAtUtc: _clock().toUtc(),
    ),
  );

  SyncEventReceipt _fail(
    String eventId,
    SyncTransferRecord record,
    SyncTransferPhase phase,
    String reason,
  ) {
    _emitFinal(
      record,
      record.bytesTransferred,
      phase,
      SyncApplyPhase.failed,
      reason,
    );
    return _receipt(eventId, phase, false, SyncApplyPhase.failed, reason);
  }

  SyncEventReceipt _receipt(
    String eventId,
    SyncTransferPhase transfer,
    bool reused,
    SyncApplyPhase apply, [
    String? reason,
  ]) => SyncEventReceipt(
    eventId: eventId,
    deviceId: localDeviceId,
    transferState: transfer,
    reusedLocalAsset: reused,
    applyState: apply,
    reason: reason,
    updatedAtUtc: _clock().toUtc(),
  );
}
