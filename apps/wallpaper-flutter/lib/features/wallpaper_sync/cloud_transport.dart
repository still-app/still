import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'cloud_http.dart';
import 'lan_auth.dart' show sha256Hex;
import 'models.dart';

export 'cloud_http.dart';

class CloudEventPollResult {
  const CloudEventPollResult({
    required this.cursor,
    required this.hasMore,
    required this.events,
    this.rejectedReceipts = const [],
  });

  final int cursor;
  final bool hasMore;
  final List<WallpaperSyncEvent> events;
  final List<SyncEventReceipt> rejectedReceipts;
}

class WallpaperSyncCloudTransport {
  WallpaperSyncCloudTransport({required this.auth, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final WallpaperSyncCloudAuth auth;
  final DateTime Function() _clock;
  Duration _serverClockOffset = Duration.zero;

  bool get blobRelaySupported => switch (auth) {
    final WallpaperSyncCloudCapabilities caps => caps.cloudBlobRelaySupported,
    _ => true,
  };
  String get blobRelayMode => switch (auth) {
    final WallpaperSyncCloudCapabilities caps => caps.cloudBlobRelayMode,
    _ => 'direct',
  };
  int? get blobTtlHours => switch (auth) {
    final WallpaperSyncCloudCapabilities caps => caps.cloudBlobTtlHours,
    _ => null,
  };
  bool get presignedRelaySupported => blobRelayMode == 'r2_presigned';
  bool get syncEntitled => switch (auth) {
    final WallpaperSyncCloudCapabilities caps => caps.cloudSyncEntitled,
    _ => true,
  };
  bool get available =>
      auth.signedIn && auth.cloudBaseUrl != null && syncEntitled;
  Duration get serverClockOffset => _serverClockOffset;
  DateTime get serverNowUtc => _clock().toUtc().add(_serverClockOffset);

  String get accountScope => switch (auth) {
    final WallpaperSyncAccountScope scoped => scoped.wallpaperSyncAccountScope,
    _ => sha256Hex(utf8.encode('${auth.cloudBaseUrl}|${auth.deviceId}')),
  };

  void _observeServerClock(Map<String, String> headers) {
    final rawDate = headers['date'];
    if (rawDate == null || rawDate.trim().isEmpty) return;
    try {
      final serverUtc = HttpDate.parse(rawDate).toUtc();
      _serverClockOffset = serverUtc.difference(_clock().toUtc());
    } on Object {
      // Ignore unparseable Date headers.
    }
  }

  Map<String, String> _deviceHeaders([Map<String, String>? extra]) => {
    'x-still-device-id': auth.deviceId,
    ...?extra,
  };

  Future<bool> blobExists(String sha256, {SyncCancelToken? cancelToken}) async {
    _ensureAvailable();
    final hash = _validatedHash(sha256);
    final response = await auth.authorizedRequest(
      'HEAD',
      '/v1/wallpaper-sync/blobs/$hash',
      headers: _deviceHeaders(),
      cancelToken: cancelToken,
    );
    _observeServerClock(response.headers);
    if (response.statusCode == HttpStatus.ok ||
        response.statusCode == HttpStatus.noContent) {
      return true;
    }
    if (response.statusCode == HttpStatus.notFound) return false;
    throw _error('blob_head_failed', response);
  }

  Future<void> uploadBlob({
    required String sha256,
    required File file,
    required String mimeType,
    void Function(int sentBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    _ensureAvailable();
    final hash = _validatedHash(sha256);
    final length = await file.length();
    if (length <= 0 || length > maxSyncedWallpaperBytes) {
      throw const CloudTransportException('blob_size_invalid');
    }
    cancelToken?.throwIfCancelled();
    final response = await auth.authorizedRequest(
      'PUT',
      '/v1/wallpaper-sync/blobs/$hash',
      headers: _deviceHeaders({'content-type': mimeType}),
      bodyStreamFactory: () => file.openRead(),
      contentLength: length,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    _observeServerClock(response.headers);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _error('blob_upload_failed', response);
    }
  }

  Future<void> downloadBlob({
    required String sha256,
    required IOSink sink,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    _ensureAvailable();
    final hash = _validatedHash(sha256);
    cancelToken?.throwIfCancelled();
    final response = await auth.authorizedRequest(
      'GET',
      '/v1/wallpaper-sync/blobs/$hash',
      headers: _deviceHeaders(),
      responseSink: sink,
      maxResponseBytes: maxSyncedWallpaperBytes,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    _observeServerClock(response.headers);
    if (response.statusCode != HttpStatus.ok) {
      throw _error('blob_download_failed', response);
    }
    if (response.bodyBytes.isNotEmpty) {
      if (response.bodyBytes.length > maxSyncedWallpaperBytes) {
        throw const CloudTransportException('blob_too_large', statusCode: 413);
      }
      sink.add(response.bodyBytes);
      onProgress?.call(response.bodyBytes.length, response.bodyBytes.length);
    }
  }

  /// Uploads an encrypted blob directly to Cloudflare R2 via a short-lived
  /// presigned URL issued by Still Cloud, then confirms commit with the server.
  Future<bool> uploadPresignedBlob({
    required String sha256,
    required File file,
    required String mimeType,
    void Function(int sentBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    _ensureAvailable();
    final hash = _validatedHash(sha256);
    final length = await file.length();
    if (length <= 0 || length > maxSyncedWallpaperBytes + 64) {
      throw const CloudTransportException('blob_size_invalid');
    }
    cancelToken?.throwIfCancelled();
    final presignResp = await auth.authorizedRequest(
      'POST',
      '/v1/wallpaper-sync/blobs/$hash/presign-upload',
      headers: _deviceHeaders(),
      jsonBody: {'mimeType': mimeType, 'byteSize': length},
      cancelToken: cancelToken,
    );
    _observeServerClock(presignResp.headers);
    if (presignResp.statusCode < 200 || presignResp.statusCode >= 300) {
      throw _error('blob_presign_upload_failed', presignResp);
    }
    final decoded = _decodeMap(presignResp);
    if (decoded['alreadyExists'] == true) {
      onProgress?.call(length, length);
      return false;
    }
    final uploadUrlRaw = decoded['uploadUrl'];
    if (uploadUrlRaw is! String || uploadUrlRaw.isEmpty) {
      throw const CloudTransportException('invalid_presign_upload_response');
    }
    final uploadUri = Uri.parse(uploadUrlRaw);
    final signedHeaders = <String, String>{};
    if (decoded['headers'] is Map) {
      for (final entry in (decoded['headers'] as Map).entries) {
        if (entry.key is String && entry.value is String) {
          signedHeaders[entry.key as String] = entry.value as String;
        }
      }
    }
    await _directPutPresigned(
      uri: uploadUri,
      headers: signedHeaders,
      file: file,
      length: length,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    final confirmResp = await auth.authorizedRequest(
      'POST',
      '/v1/wallpaper-sync/blobs/$hash/confirm',
      headers: _deviceHeaders(),
      jsonBody: {'mimeType': mimeType, 'byteSize': length},
      cancelToken: cancelToken,
    );
    _observeServerClock(confirmResp.headers);
    if (confirmResp.statusCode < 200 || confirmResp.statusCode >= 300) {
      throw _error('blob_confirm_failed', confirmResp);
    }
    return true;
  }

  /// Downloads an encrypted blob directly from Cloudflare R2 via a short-lived
  /// presigned GET URL issued by Still Cloud.
  Future<void> downloadPresignedBlob({
    required String sha256,
    required IOSink sink,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    _ensureAvailable();
    final hash = _validatedHash(sha256);
    cancelToken?.throwIfCancelled();
    final presignResp = await auth.authorizedRequest(
      'GET',
      '/v1/wallpaper-sync/blobs/$hash/presign-download',
      headers: _deviceHeaders(),
      cancelToken: cancelToken,
    );
    _observeServerClock(presignResp.headers);
    if (presignResp.statusCode != HttpStatus.ok) {
      throw _error('blob_presign_download_failed', presignResp);
    }
    final decoded = _decodeMap(presignResp);
    final downloadUrlRaw = decoded['downloadUrl'];
    if (downloadUrlRaw is! String || downloadUrlRaw.isEmpty) {
      throw const CloudTransportException('invalid_presign_download_response');
    }
    await _directGetPresigned(
      uri: Uri.parse(downloadUrlRaw),
      sink: sink,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  Future<void> _directPutPresigned({
    required Uri uri,
    required Map<String, String> headers,
    required File file,
    required int length,
    void Function(int sentBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 30);
    final removeCancelListener = cancelToken?.onCancel(
      () => client.close(force: true),
    );
    try {
      final request = await client.putUrl(uri);
      request.followRedirects = false;
      request.contentLength = length;
      headers.forEach((k, v) {
        if (k.toLowerCase() != 'content-length') {
          request.headers.set(k, v);
        }
      });
      var sent = 0;
      await for (final chunk in file.openRead()) {
        cancelToken?.throwIfCancelled();
        request.add(chunk);
        sent += chunk.length;
        onProgress?.call(sent, length);
      }
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      await response.drain<void>();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CloudTransportException(
          'r2_presigned_put_failed',
          statusCode: response.statusCode,
        );
      }
    } finally {
      removeCancelListener?.call();
      client.close(force: false);
    }
  }

  Future<void> _directGetPresigned({
    required Uri uri,
    required IOSink sink,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 30);
    final removeCancelListener = cancelToken?.onCancel(
      () => client.close(force: true),
    );
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 45),
      );
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw CloudTransportException(
          'r2_presigned_get_failed',
          statusCode: response.statusCode,
        );
      }
      const cap = maxSyncedWallpaperBytes + 64;
      final total = response.contentLength > 0 ? response.contentLength : 0;
      var received = 0;
      await for (final chunk in response.timeout(const Duration(seconds: 45))) {
        cancelToken?.throwIfCancelled();
        received += chunk.length;
        if (received > cap) {
          throw const CloudTransportException(
            'blob_too_large',
            statusCode: 413,
          );
        }
        sink.add(chunk);
        onProgress?.call(received, total);
      }
    } finally {
      removeCancelListener?.call();
      client.close(force: false);
    }
  }

  Future<void> publishEvent(
    WallpaperSyncEvent event, {
    SyncCancelToken? cancelToken,
  }) async {
    _ensureAvailable();
    final body = {
      ...event.toJson(),
      'sentAt': event.sentAtUtc.toUtc().toIso8601String(),
      if (event.expiresAtUtc != null)
        'expiresAt': event.expiresAtUtc!.toUtc().toIso8601String(),
      'payload': {
        'schemaVersion': event.schemaVersion,
        'items': event.items
            .map((item) => item.toJson())
            .toList(growable: false),
      },
    };
    final response = await auth.authorizedRequest(
      'POST',
      '/v1/wallpaper-sync/events',
      headers: _deviceHeaders(),
      jsonBody: body,
      cancelToken: cancelToken,
    );
    _observeServerClock(response.headers);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _error('event_publish_failed', response);
    }
  }

  Future<CloudEventPollResult> pollEvents({
    required int cursor,
    int limit = 50,
    int waitSeconds = 0,
    SyncCancelToken? cancelToken,
  }) async {
    _ensureAvailable();
    final clampedWait = waitSeconds.clamp(0, 25);
    final response = await auth.authorizedRequest(
      'GET',
      '/v1/wallpaper-sync/events',
      headers: _deviceHeaders(),
      query: {
        'deviceId': auth.deviceId,
        'cursor': '${cursor < 0 ? 0 : cursor}',
        'limit': '${limit.clamp(1, 200)}',
        if (clampedWait > 0) 'waitSeconds': '$clampedWait',
      },
      cancelToken: cancelToken,
    );
    _observeServerClock(response.headers);
    if (response.statusCode != HttpStatus.ok) {
      throw _error('event_poll_failed', response);
    }
    final decoded = _decodeMap(response);
    final rawEvents = decoded['events'];
    if (rawEvents is! List) {
      throw const CloudTransportException('invalid_events_response');
    }
    final events = <WallpaperSyncEvent>[];
    final rejected = <SyncEventReceipt>[];
    if (rawEvents.length > limit.clamp(1, 200)) {
      throw const CloudTransportException('events_page_exceeds_limit');
    }
    for (final entry in rawEvents) {
      try {
        if (entry is! Map)
          throw const FormatException('Invalid event envelope');
        events.add(WallpaperSyncEvent.fromJson(entry.cast<String, Object?>()));
      } on Object {
        // A malformed event must not wedge the page or disappear silently.
        // Server event IDs are UUIDs; without an ID no safe ACK is possible.
        if (entry is! Map || entry['eventId'] is! String) rethrow;
        rejected.add(
          SyncEventReceipt(
            eventId: entry['eventId'] as String,
            deviceId: auth.deviceId,
            transferState: SyncTransferPhase.cancelled,
            reusedLocalAsset: false,
            applyState: SyncApplyPhase.skippedSuperseded,
            reason: 'invalid_event_payload',
            updatedAtUtc: DateTime.now().toUtc(),
          ),
        );
      }
    }
    final nextCursor = decoded['cursor'] is num
        ? (decoded['cursor'] as num).toInt()
        : cursor;
    return CloudEventPollResult(
      cursor: nextCursor,
      hasMore: decoded['hasMore'] == true,
      events: List.unmodifiable(events),
      rejectedReceipts: List.unmodifiable(rejected),
    );
  }

  Future<void> ackEvent(
    SyncEventReceipt receipt, {
    SyncCancelToken? cancelToken,
  }) async {
    _ensureAvailable();
    final encodedId = Uri.encodeComponent(receipt.eventId);
    final response = await auth.authorizedRequest(
      'POST',
      '/v1/wallpaper-sync/events/$encodedId/ack',
      headers: _deviceHeaders(),
      jsonBody: {...receipt.toJson(), 'reusedLocal': receipt.reusedLocalAsset},
      cancelToken: cancelToken,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _error('event_ack_failed', response);
    }
  }

  Future<List<DeviceGroup>> listGroups({SyncCancelToken? cancelToken}) async {
    _ensureAvailable();
    final response = await auth.authorizedRequest(
      'GET',
      '/v1/wallpaper-sync/groups',
      headers: _deviceHeaders(),
      cancelToken: cancelToken,
    );
    if (response.statusCode != HttpStatus.ok) {
      throw _error('groups_list_failed', response);
    }
    final decoded = jsonDecode(response.bodyText);
    final raw = decoded is List
        ? decoded
        : decoded is Map
        ? decoded['groups']
        : null;
    if (raw is! List) {
      throw const CloudTransportException('invalid_groups_response');
    }
    return List.unmodifiable(
      raw.whereType<Map<Object?, Object?>>().map(
        (item) => DeviceGroup.fromJson(item.cast<String, Object?>()),
      ),
    );
  }

  Future<DeviceGroup> upsertGroup(
    DeviceGroup group, {
    SyncCancelToken? cancelToken,
  }) async {
    _ensureAvailable();
    final response = await auth.authorizedRequest(
      'PUT',
      '/v1/wallpaper-sync/groups/${Uri.encodeComponent(group.id)}',
      headers: _deviceHeaders(),
      jsonBody: group.toJson(),
      cancelToken: cancelToken,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _error('group_upsert_failed', response);
    }
    if (response.bodyBytes.isEmpty) return group;
    return DeviceGroup.fromJson(_decodeMap(response));
  }

  Future<void> deleteGroup(
    String groupId, {
    SyncCancelToken? cancelToken,
  }) async {
    _ensureAvailable();
    final response = await auth.authorizedRequest(
      'DELETE',
      '/v1/wallpaper-sync/groups/${Uri.encodeComponent(groupId)}',
      headers: _deviceHeaders(),
      cancelToken: cancelToken,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _error('group_delete_failed', response);
    }
  }

  void _ensureAvailable() {
    if (!available) {
      throw const CloudTransportException('cloud_sync_unavailable');
    }
  }

  String _validatedHash(String sha256) {
    final normalized = sha256.toLowerCase();
    if (!isValidSha256Hex(normalized)) {
      throw const CloudTransportException('invalid_sha256');
    }
    return normalized;
  }

  Map<String, Object?> _decodeMap(CloudHttpResponse response) {
    final decoded = jsonDecode(response.bodyText);
    if (decoded is! Map) {
      throw const CloudTransportException('invalid_json_object');
    }
    return decoded.cast<String, Object?>();
  }

  CloudTransportException _error(String fallback, CloudHttpResponse response) {
    String? serverCode;
    String? message;
    try {
      final decoded = jsonDecode(response.bodyText);
      if (decoded is Map) {
        final nested = decoded['error'];
        if (nested is Map) {
          if (nested['code'] is String &&
              (nested['code'] as String).trim().isNotEmpty) {
            serverCode = (nested['code'] as String).trim();
          }
          if (nested['message'] is String) {
            message = nested['message'] as String;
          }
        }
        if (serverCode == null &&
            decoded['code'] is String &&
            (decoded['code'] as String).trim().isNotEmpty) {
          serverCode = (decoded['code'] as String).trim();
        }
        if (message == null && decoded['message'] is String) {
          message = decoded['message'] as String;
        }
      }
    } on Object {
      // Ignore non-JSON error bodies.
    }
    return CloudTransportException(
      fallback,
      statusCode: response.statusCode,
      serverCode: serverCode,
      message: message,
    );
  }
}
