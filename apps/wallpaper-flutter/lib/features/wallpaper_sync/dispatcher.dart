import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../../models/wallpaper_asset.dart';
import '../../services/download_policy.dart';
import 'byos_storage.dart';
import 'cloud_transport.dart';
import 'e2ee.dart';
import 'lan_transport.dart';
import 'media_io.dart';
import 'models.dart';
import 'task_scope.dart';

String _generateUuidV4() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0F) | 0x40;
  bytes[8] = (bytes[8] & 0x3F) | 0x80;
  String hex(int start, int end) => bytes
      .sublist(start, end)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

class SyncRetrySpec {
  const SyncRetrySpec({
    required this.transport,
    required this.event,
    this.lanPeer,
  });

  final SyncTransportKind transport;
  final WallpaperSyncEvent event;
  final LanPeer? lanPeer;
}

class WallpaperSyncDispatcher {
  WallpaperSyncDispatcher({
    String? localDeviceId,
    String Function()? localDeviceIdProvider,
    required this.lanTransport,
    required this.cloudTransport,
    required this.tasks,
    required this.registerToken,
    required this.unregisterToken,
    required this.onTransferUpdate,
    required this.onRetrySpec,
    required this.onError,
    required this.resolveOutgoingBlob,
    required this.rememberOutgoingBlob,
    this.checkCloudDownloadPolicy,
    this.onWifiPaused,
    this.byosConfigProvider,
    this.tempDirectory,
    DateTime Function()? serverClock,
    required DateTime Function() clock,
  }) : assert(localDeviceId != null || localDeviceIdProvider != null),
       _localDeviceIdStatic = localDeviceId,
       _localDeviceIdProvider = localDeviceIdProvider,
       _serverClock = serverClock ?? clock,
       _clock = clock;

  final String? _localDeviceIdStatic;
  final String Function()? _localDeviceIdProvider;
  String get localDeviceId =>
      _localDeviceIdProvider?.call() ?? _localDeviceIdStatic!;
  final LanTransport lanTransport;
  final WallpaperSyncCloudTransport? cloudTransport;
  final SyncTaskScope tasks;
  final void Function(String id, SyncCancelToken token) registerToken;
  final void Function(String id) unregisterToken;
  final void Function(SyncTransferRecord record) onTransferUpdate;
  final void Function(String id, SyncRetrySpec spec) onRetrySpec;
  final void Function(String? error) onError;
  final Future<File?> Function(String sha256) resolveOutgoingBlob;
  final void Function(String sha256, String filePath) rememberOutgoingBlob;
  final Future<void> Function()? checkCloudDownloadPolicy;
  final void Function(bool paused)? onWifiPaused;
  final ByosStorageConfig Function()? byosConfigProvider;
  final String? tempDirectory;
  final DateTime Function() _serverClock;
  final DateTime Function() _clock;

  Future<WallpaperSyncEvent> buildEvent({
    required List<WallpaperAsset> assets,
    required WallpaperSyncIntent intent,
    required WallpaperSyncTargetMode targetMode,
    required List<String> targetDeviceIds,
    required List<String> targetGroupIds,
  }) async {
    final items = <SyncWallpaperItem>[];
    for (final asset in assets) {
      final item = await buildSyncItemFromAsset(
        asset,
        favorite:
            intent == WallpaperSyncIntent.collectionCopy || asset.favorite,
      );
      rememberOutgoingBlob(item.sha256, asset.assetPath);
      items.add(item);
    }
    final now = _serverClock().toUtc();
    return WallpaperSyncEvent(
      eventId: _generateUuidV4(),
      originDeviceId: localDeviceId,
      sentAtUtc: now,
      expiresAtUtc: now.add(const Duration(hours: 24)),
      intent: intent,
      targetMode: targetMode,
      targetDeviceIds: List.unmodifiable(targetDeviceIds),
      targetGroupIds: List.unmodifiable(targetGroupIds),
      items: List.unmodifiable(items),
    );
  }

  Future<SyncTransferRecord> dispatchLan(
    LanPeer peer,
    WallpaperSyncEvent event, {
    SyncCancelToken? cancelToken,
  }) => tasks.run((token) async {
    final removeCancelListener = cancelToken?.onCancel(token.cancel);
    try {
      return await _dispatchLan(peer, event, token);
    } finally {
      removeCancelListener?.call();
    }
  });

  Future<SyncTransferRecord> _dispatchLan(
    LanPeer peer,
    WallpaperSyncEvent event,
    SyncCancelToken token,
  ) async {
    final total = event.items.fold<int>(0, (s, i) => s + i.bytes);
    final id = 'lan-${event.eventId}-${peer.deviceId}';
    registerToken(id, token);
    onRetrySpec(
      id,
      SyncRetrySpec(
        transport: SyncTransportKind.lan,
        event: event,
        lanPeer: peer,
      ),
    );
    var record = SyncTransferRecord(
      id: id,
      eventId: event.eventId,
      targetDeviceId: peer.deviceId,
      targetLabel: peer.name,
      transport: SyncTransportKind.lan,
      intent: event.intent,
      incoming: false,
      itemCount: event.items.length,
      bytesTransferred: 0,
      totalBytes: total,
      transferPhase: SyncTransferPhase.uploading,
      applyPhase: event.intent == WallpaperSyncIntent.liveDesktop
          ? SyncApplyPhase.pending
          : SyncApplyPhase.notApplicable,
      updatedAtUtc: _clock().toUtc(),
    );
    onTransferUpdate(record);
    try {
      for (final item in event.items) {
        token.throwIfCancelled();
        final file = await resolveOutgoingBlob(item.sha256);
        if (file != null && await file.exists()) {
          try {
            await lanTransport.pushBlob(
              peer: peer,
              sha256: item.sha256,
              file: file,
              cancelToken: token,
            );
          } on SyncCancelledException {
            rethrow;
          } on LanTransportException catch (error) {
            if (error.code == 'peer_identity_mismatch' ||
                error.code == 'peer_requires_repair') {
              rethrow;
            }
            // Best-effort proactive push; fall back cleanly to peer pull.
          } on Object {
            // Fall back cleanly to peer pull in sendEvent below.
          }
        }
      }
      final receipt = await lanTransport.sendEvent(
        peer: peer,
        event: event,
        senderNowUtc: _clock().toUtc(),
        cancelToken: token,
      );
      record = record.copyWith(
        bytesTransferred: total,
        transferPhase: receipt.transferState,
        applyPhase: receipt.applyState,
        reason: receipt.reason,
        updatedAtUtc: _clock().toUtc(),
      );
      onError(null);
    } on SyncCancelledException {
      record = record.copyWith(
        transferPhase: SyncTransferPhase.cancelled,
        reason: 'cancelled',
        updatedAtUtc: _clock().toUtc(),
      );
    } on Object catch (error) {
      onError(error.toString());
      final (httpStatus, errorCode) = _extractStructuredError(error);
      record = record.copyWith(
        transferPhase: SyncTransferPhase.failed,
        applyPhase: SyncApplyPhase.failed,
        reason: error.toString(),
        httpStatus: httpStatus,
        errorCode: errorCode,
        updatedAtUtc: _clock().toUtc(),
      );
    } finally {
      unregisterToken(id);
      onTransferUpdate(record);
    }
    return record;
  }

  Future<SyncTransferRecord> dispatchCloud(
    WallpaperSyncEvent event, {
    SyncCancelToken? cancelToken,
  }) => tasks.run((token) async {
    final removeCancelListener = cancelToken?.onCancel(token.cancel);
    try {
      return await _dispatchCloud(event, token);
    } finally {
      removeCancelListener?.call();
    }
  });

  Future<SyncTransferRecord> _dispatchCloud(
    WallpaperSyncEvent event,
    SyncCancelToken token,
  ) async {
    final total = event.items.fold<int>(0, (s, i) => s + i.bytes);
    final id = 'cloud-${event.eventId}';
    registerToken(id, token);
    onRetrySpec(
      id,
      SyncRetrySpec(transport: SyncTransportKind.cloud, event: event),
    );
    var record = SyncTransferRecord(
      id: id,
      eventId: event.eventId,
      targetDeviceId: 'cloud',
      targetLabel: 'Still Cloud',
      transport: SyncTransportKind.cloud,
      intent: event.intent,
      incoming: false,
      itemCount: event.items.length,
      bytesTransferred: 0,
      totalBytes: total,
      transferPhase: SyncTransferPhase.uploading,
      applyPhase: event.intent == WallpaperSyncIntent.liveDesktop
          ? SyncApplyPhase.pending
          : SyncApplyPhase.notApplicable,
      updatedAtUtc: _clock().toUtc(),
    );
    onTransferUpdate(record);
    try {
      final cloud = cloudTransport;
      if (cloud == null) {
        throw const CloudTransportException('cloud_sync_unavailable');
      }
      var uploadedBytes = 0;
      var uploadedAny = false;
      final byos = byosConfigProvider?.call() ?? const ByosStorageConfig();
      final byosClient = byos.enabled
          ? ByosBlobStorageClient(config: byos)
          : null;
      final publishedItems = <SyncWallpaperItem>[];
      try {
        for (final item in event.items) {
          token.throwIfCancelled();
          final hasRemoteMapping =
              item.metadata.effectiveDirectDownloadUri != null;
          // 1. Online-source wallpapers never upload image bytes; receiving
          // devices reuse local copies or re-fetch directly from downloadUrl /
          // sourceUri.
          if (hasRemoteMapping) {
            publishedItems.add(item.copyWith(blobUploaded: false));
            uploadedBytes += item.bytes;
            continue;
          }

          // 2. Local-only wallpaper + BYOS configured -> encrypt & upload to
          // user's own WebDAV or S3/R2 storage (long-term, zero Still traffic).
          if (!hasRemoteMapping && byosClient != null) {
            await checkCloudDownloadPolicy?.call();
            onWifiPaused?.call(false);
            final file = await resolveOutgoingBlob(item.sha256);
            if (file == null) {
              throw FileSystemException('Missing wallpaper blob', item.sha256);
            }
            final encryptedFile = await _createTempEncryptedFile(item.sha256);
            try {
              final envelope = await encryptFileForRelay(
                source: file,
                target: encryptedFile,
                plaintextSha256: item.sha256,
                passphrase: byos.e2eePassphrase,
              );
              final exists = await byosClient.blobExists(
                envelope.cipherSha256,
                cancelToken: token,
              );
              if (!exists) {
                await byosClient.uploadBlob(
                  sha256: envelope.cipherSha256,
                  file: encryptedFile,
                  contentType: 'application/octet-stream',
                  cancelToken: token,
                  onProgress: (sent, _) {
                    record = record.copyWith(
                      bytesTransferred: uploadedBytes + sent,
                      updatedAtUtc: _clock().toUtc(),
                    );
                    onTransferUpdate(record);
                  },
                );
                uploadedAny = true;
              }
              publishedItems.add(
                item.copyWith(
                  blobUploaded: true,
                  blobStorage: 'byos',
                  e2ee: envelope,
                ),
              );
            } finally {
              if (await encryptedFile.exists()) {
                await encryptedFile.delete();
              }
            }
            uploadedBytes += item.bytes;
            continue;
          }

          // 3. Official Still Cloud ephemeral R2 presigned E2EE relay (72h TTL,
          // burn-after-reading, 50 MiB rolling pool).
          if (!hasRemoteMapping &&
              cloud.blobRelaySupported &&
              cloud.presignedRelaySupported) {
            await checkCloudDownloadPolicy?.call();
            onWifiPaused?.call(false);
            final file = await resolveOutgoingBlob(item.sha256);
            if (file == null) {
              throw FileSystemException('Missing wallpaper blob', item.sha256);
            }
            final encryptedFile = await _createTempEncryptedFile(item.sha256);
            try {
              final envelope = await encryptFileForRelay(
                source: file,
                target: encryptedFile,
                plaintextSha256: item.sha256,
                passphrase: byos.e2eePassphrase,
              );
              final didUpload = await cloud.uploadPresignedBlob(
                sha256: envelope.cipherSha256,
                file: encryptedFile,
                mimeType: 'application/octet-stream',
                cancelToken: token,
                onProgress: (sent, _) {
                  record = record.copyWith(
                    bytesTransferred: uploadedBytes + sent,
                    updatedAtUtc: _clock().toUtc(),
                  );
                  onTransferUpdate(record);
                },
              );
              if (didUpload) uploadedAny = true;
              publishedItems.add(
                item.copyWith(
                  blobUploaded: true,
                  blobStorage: 'r2_relay',
                  e2ee: envelope,
                ),
              );
            } finally {
              if (await encryptedFile.exists()) {
                await encryptedFile.delete();
              }
            }
            uploadedBytes += item.bytes;
            continue;
          }

          // 4. Direct self-hosted blob relay (legacy/self-hosted disk mode).
          if (!cloud.blobRelaySupported) {
            throw const CloudTransportException(
              'local_file_requires_lan_or_byos',
              statusCode: 413,
              message: 'Cloud blob relay is disabled on this server; configure WebDAV/S3 storage or use LAN pairing for local-only wallpaper files.',
            );
          }
          final exists = await cloud.blobExists(
            item.sha256,
            cancelToken: token,
          );
          if (!exists) {
            await checkCloudDownloadPolicy?.call();
            onWifiPaused?.call(false);
            final file = await resolveOutgoingBlob(item.sha256);
            if (file == null) {
              throw FileSystemException('Missing wallpaper blob', item.sha256);
            }
            await cloud.uploadBlob(
              sha256: item.sha256,
              file: file,
              mimeType: item.mimeType,
              cancelToken: token,
              onProgress: (sent, _) {
                record = record.copyWith(
                  bytesTransferred: uploadedBytes + sent,
                  updatedAtUtc: _clock().toUtc(),
                );
                onTransferUpdate(record);
              },
            );
            uploadedAny = true;
          }
          publishedItems.add(item);
          uploadedBytes += item.bytes;
        }
      } finally {
        byosClient?.close(force: false);
      }

      final publishEvent = WallpaperSyncEvent(
        schemaVersion: event.schemaVersion,
        eventId: event.eventId,
        originDeviceId: event.originDeviceId,
        sentAtUtc: event.sentAtUtc,
        expiresAtUtc: event.expiresAtUtc,
        intent: event.intent,
        targetMode: event.targetMode,
        targetDeviceIds: event.targetDeviceIds,
        targetGroupIds: event.targetGroupIds,
        items: List.unmodifiable(publishedItems),
      );
      await cloud.publishEvent(publishEvent, cancelToken: token);
      onWifiPaused?.call(false);
      record = record.copyWith(
        bytesTransferred: total,
        transferPhase: uploadedAny
            ? SyncTransferPhase.receivedVerified
            : SyncTransferPhase.reusedLocal,
        updatedAtUtc: _clock().toUtc(),
      );
      onError(null);
    } on WifiRequired {
      onWifiPaused?.call(true);
      record = record.copyWith(
        transferPhase: SyncTransferPhase.pending,
        reason: 'paused_wifi_only',
        updatedAtUtc: _clock().toUtc(),
      );
    } on SyncCancelledException {
      record = record.copyWith(
        transferPhase: SyncTransferPhase.cancelled,
        reason: 'cancelled',
        updatedAtUtc: _clock().toUtc(),
      );
    } on Object catch (error) {
      onError(error.toString());
      final (httpStatus, errorCode) = _extractStructuredError(error);
      record = record.copyWith(
        transferPhase: SyncTransferPhase.failed,
        applyPhase: SyncApplyPhase.failed,
        reason: error.toString(),
        httpStatus: httpStatus,
        errorCode: errorCode,
        updatedAtUtc: _clock().toUtc(),
      );
    } finally {
      unregisterToken(id);
      onTransferUpdate(record);
    }
    return record;
  }

  static (int?, String?) _extractStructuredError(Object error) =>
      switch (error) {
        final CloudTransportException e => (
          e.statusCode,
          e.serverCode ?? e.code,
        ),
        final ByosStorageException e => (e.statusCode, e.code),
        final LanTransportException e => (e.statusCode, e.code),
        _ => (null, null),
      };

  Future<File> _createTempEncryptedFile(String sha256) async {
    final baseDir = tempDirectory != null
        ? Directory(tempDirectory!)
        : Directory.systemTemp;
    await baseDir.create(recursive: true);
    final suffix =
        '${DateTime.now().microsecondsSinceEpoch}-${_generateUuidV4().substring(0, 8)}';
    return File(
      '${baseDir.path}${Platform.pathSeparator}sync-e2ee-${sha256.substring(0, 12)}-$suffix.enc',
    );
  }
}
