import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'lan_auth.dart';
import 'lan_identity.dart';
import 'lan_pairing_server.dart';
import 'models.dart';

export 'lan_pairing_server.dart' show LanTransportException, LanPairingMessage;

class LanHttpClient {
  LanHttpClient({required this.identity});
  final LanTlsIdentity Function() identity;
  final Map<HttpClient, String> _active = {};
  final Map<String, String> _preferredHosts = {};
  final Map<String, Duration> _peerRtt = {};
  final Map<String, bool> _peerRotationEligible = {};

  Duration? lastRttForPeer(String peerId) => _peerRtt[peerId];
  String? preferredHostForPeer(String peerId) => _preferredHosts[peerId];
  bool? peerRotationEligible(String peerId) => _peerRotationEligible[peerId];

  void abortPeer(String peerId) {
    _preferredHosts.remove(peerId);
    _peerRtt.remove(peerId);
    _peerRotationEligible.remove(peerId);
    for (final entry in _active.entries.toList()) {
      if (entry.value == peerId) {
        entry.key.close(force: true);
        _active.remove(entry.key);
      }
    }
  }

  void abortAll() {
    _preferredHosts.clear();
    _peerRtt.clear();
    _peerRotationEligible.clear();
    for (final client in _active.keys.toList()) {
      client.close(force: true);
    }
    _active.clear();
  }

  HttpClient _open(LanPeer peer, SyncCancelToken? token) {
    final pin = peer.certificateSha256;
    if (pin == null ||
        peer.certificatePem == null ||
        certificateFingerprint(peer.certificatePem!) != pin) {
      throw const LanTransportException('peer_requires_repair');
    }
    final client = HttpClient(context: identity().context())
      ..connectionTimeout = const Duration(seconds: 15)
      ..badCertificateCallback = (cert, _, _) =>
          sha256Hex(cert.der) == pin &&
          DateTime.now().isAfter(cert.startValidity) &&
          DateTime.now().isBefore(cert.endValidity);
    _active[client] = peer.deviceId;
    token?.onCancel(() => client.close(force: true));
    return client;
  }

  void _close(HttpClient client) {
    _active.remove(client);
    client.close(force: true);
  }

  Future<HttpClientResponse> _sendToHost(
    HttpClient client,
    String host,
    LanPeer peer,
    String method,
    String path, {
    List<int>? body,
    Stream<List<int>> Function()? bodyStreamFactory,
    int? contentLength,
    ContentType? contentType,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final request = await client
        .openUrl(
          method,
          Uri(scheme: 'https', host: host, port: peer.httpPort, path: path),
        )
        .timeout(timeout);
    request.followRedirects = false;
    headers?.forEach(request.headers.set);
    if (body != null) {
      request.headers.contentType = contentType ?? ContentType.json;
      request.contentLength = body.length;
      request.add(body);
    } else if (bodyStreamFactory != null) {
      request.headers.contentType = contentType ?? ContentType.binary;
      if (contentLength != null) request.contentLength = contentLength;
      await request.addStream(bodyStreamFactory());
    }
    final response = await request.close().timeout(timeout);
    if (response.certificate == null ||
        sha256Hex(response.certificate!.der) != peer.certificateSha256) {
      throw const LanTransportException('peer_identity_mismatch');
    }
    return response;
  }

  Future<HttpClientResponse> _send(
    HttpClient client,
    LanPeer peer,
    String method,
    String path, {
    List<int>? body,
    Stream<List<int>> Function()? bodyStreamFactory,
    int? contentLength,
    ContentType? contentType,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final rawHosts = peer.candidateHosts;
    if (rawHosts.isEmpty) {
      throw const SocketException('No candidate host for LAN peer');
    }
    final preferred = _preferredHosts[peer.deviceId];
    final hosts = preferred != null && rawHosts.contains(preferred)
        ? <String>[preferred, ...rawHosts.where((h) => h != preferred)]
        : rawHosts;
    Object? lastError;
    for (var i = 0; i < hosts.length; i++) {
      final host = hosts[i];
      final hasMore = i + 1 < hosts.length;
      final attemptTimeout = hasMore && timeout > const Duration(seconds: 2)
          ? const Duration(seconds: 2)
          : timeout;
      client.connectionTimeout = attemptTimeout;
      try {
        final response = await _sendToHost(
          client,
          host,
          peer,
          method,
          path,
          body: body,
          bodyStreamFactory: bodyStreamFactory,
          contentLength: contentLength,
          contentType: contentType,
          headers: headers,
          timeout: attemptTimeout,
        );
        _preferredHosts[peer.deviceId] = host;
        return response;
      } on LanTransportException {
        rethrow;
      } on Object catch (error) {
        final retryable =
            error is SocketException ||
            error is HandshakeException ||
            error is TimeoutException ||
            error is HttpException;
        if (!retryable || !hasMore) rethrow;
        if (_preferredHosts[peer.deviceId] == host) {
          _preferredHosts.remove(peer.deviceId);
        }
        lastError = error;
      }
    }
    throw lastError!;
  }

  Future<Map<String, Object?>> jsonRequest({
    required LanPeer peer,
    required String method,
    required String path,
    Map<String, Object?>? body,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 15),
    SyncCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final client = _open(peer, cancelToken);
    try {
      final response = await _send(
        client,
        peer,
        method,
        path,
        body: body == null ? null : utf8.encode(jsonEncode(body)),
        headers: headers,
        timeout: timeout,
      );
      final bytes = await _readBounded(response, 512 * 1024, cancelToken);
      cancelToken?.throwIfCancelled();
      final decoded = bytes.isEmpty
          ? <String, Object?>{}
          : jsonDecode(utf8.decode(bytes));
      if (response.statusCode < 200 || response.statusCode >= 300)
        throw LanTransportException(
          decoded is Map && decoded['error'] is String
              ? decoded['error'] as String
              : 'lan_request_failed',
          statusCode: response.statusCode,
        );
      return requireSyncMap(decoded, 'response');
    } on Object {
      cancelToken?.throwIfCancelled();
      rethrow;
    } finally {
      _close(client);
    }
  }

  /// Races all candidate hosts concurrently (Happy-Eyeballs) over mTLS and
  /// pins the fastest verified endpoint + measured RTT for [peer].
  Future<bool> probePeer(
    LanPeer peer, {
    SyncCancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final hosts = peer.candidateHosts;
    if (hosts.isEmpty) return false;
    final raceToken = SyncCancelToken();
    cancelToken?.onCancel(raceToken.cancel);
    final winner =
        Completer<({String host, Duration rtt, bool rotationEligible})?>();
    var remaining = hosts.length;

    Future<void> probeHost(String host) async {
      final sw = Stopwatch()..start();
      HttpClient? client;
      try {
        raceToken.throwIfCancelled();
        client = _open(peer, raceToken)..connectionTimeout = timeout;
        final response = await _sendToHost(
          client,
          host,
          peer,
          'GET',
          '/v2/lan/pair/status',
          timeout: timeout,
        );
        final bytes = await _readBounded(response, 64 * 1024, raceToken);
        if (response.statusCode == HttpStatus.ok && bytes.isNotEmpty) {
          final decoded = jsonDecode(utf8.decode(bytes));
          if (decoded is Map &&
              decoded['paired'] == true &&
              decoded['deviceId'] == peer.deviceId &&
              !winner.isCompleted) {
            winner.complete((
              host: host,
              rtt: sw.elapsed,
              rotationEligible: decoded['rotationLeaderEligible'] == true,
            ));
            raceToken.cancel();
            return;
          }
        }
      } on Object {
        // Individual candidate path failed or lost the race.
      } finally {
        if (client != null) _close(client);
        remaining--;
        if (remaining == 0 && !winner.isCompleted) {
          winner.complete(null);
        }
      }
    }

    for (final host in hosts) {
      unawaited(probeHost(host));
    }
    final result = await winner.future;
    if (result == null) return false;
    _preferredHosts[peer.deviceId] = result.host;
    _peerRtt[peer.deviceId] = result.rtt;
    _peerRotationEligible[peer.deviceId] = result.rotationEligible;
    return true;
  }

  Future<Map<String, Object?>?> fetchLiveDesktop({
    required LanPeer peer,
    SyncCancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    try {
      final decoded = await jsonRequest(
        peer: peer,
        method: 'GET',
        path: '/v2/lan/desktop',
        timeout: timeout,
        cancelToken: cancelToken,
      );
      if (decoded['hasDesktop'] != true) return null;
      return decoded;
    } on LanTransportException catch (e) {
      if (e.statusCode == HttpStatus.notFound) return null;
      rethrow;
    }
  }

  Future<LanPeer> confirm(LanPairingMessage invitation) async {
    final peer = invitation.peer;
    try {
      await jsonRequest(
        peer: peer,
        method: 'POST',
        path: '/v2/lan/pair/confirm',
        body: {'requestId': invitation.requestId, 'token': invitation.token},
      );
    } on LanTransportException catch (error) {
      if (error.code != 'invitation_used') rethrow;
      // Lost success responses can be recovered over the already authenticated
      // channel. A consumed invitation itself never grants access a second time.
      final status = await jsonRequest(
        peer: peer,
        method: 'GET',
        path: '/v2/lan/pair/status',
      );
      if (status['paired'] != true || status['deviceId'] != peer.deviceId)
        rethrow;
    }
    return peer.copyWith(paired: true, needsRepair: false, online: true);
  }

  Future<SyncEventReceipt> sendEvent({
    required LanPeer peer,
    required WallpaperSyncEvent event,
    DateTime? senderNowUtc,
    SyncCancelToken? cancelToken,
  }) async => SyncEventReceipt.fromJson(
    await jsonRequest(
      peer: peer,
      method: 'POST',
      path: '/v2/lan/events',
      body: event.toJson(),
      headers: senderNowUtc == null
          ? null
          : {'x-still-sender-now-utc': senderNowUtc.toUtc().toIso8601String()},
      cancelToken: cancelToken,
    ),
  );
  Future<void> sendAck({
    required LanPeer peer,
    required SyncEventReceipt receipt,
    SyncCancelToken? cancelToken,
  }) async {
    await jsonRequest(
      peer: peer,
      method: 'POST',
      path: '/v2/lan/acks',
      body: receipt.toJson(),
      cancelToken: cancelToken,
    );
  }

  Future<bool> pushBlob({
    required LanPeer peer,
    required String sha256,
    required File file,
    void Function(int sentBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    if (!isValidSha256Hex(sha256)) {
      throw const FormatException('Invalid blob hash');
    }
    final length = await file.length();
    if (length <= 0 || length > maxSyncedWallpaperBytes) {
      throw const LanTransportException('blob_too_large');
    }
    cancelToken?.throwIfCancelled();
    final client = _open(peer, cancelToken);
    try {
      var sent = 0;
      final response = await _send(
        client,
        peer,
        'PUT',
        '/v2/lan/blobs/$sha256',
        contentType: ContentType.binary,
        contentLength: length,
        timeout: const Duration(seconds: 30),
        bodyStreamFactory: () => file.openRead().map((chunk) {
          cancelToken?.throwIfCancelled();
          sent += chunk.length;
          onProgress?.call(sent, length);
          return chunk;
        }),
      );
      await response.drain<void>();
      if (response.statusCode == HttpStatus.notFound ||
          response.statusCode == HttpStatus.methodNotAllowed ||
          response.statusCode == HttpStatus.notImplemented) {
        return false;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw LanTransportException(
          'blob_push_failed',
          statusCode: response.statusCode,
        );
      }
      return true;
    } on Object {
      cancelToken?.throwIfCancelled();
      rethrow;
    } finally {
      _close(client);
    }
  }

  Future<List<Map<String, Object?>>> requestFeedManifest({
    required LanPeer peer,
    required List<String> sourcePluginIds,
    required List<String> excludeHashes,
    int limit = 24,
    SyncCancelToken? cancelToken,
  }) async {
    final decoded = await jsonRequest(
      peer: peer,
      method: 'POST',
      path: '/v2/lan/feed/manifest',
      body: {
        'sourcePluginIds': sourcePluginIds,
        'excludeHashes': excludeHashes,
        'limit': limit.clamp(1, 50),
      },
      timeout: const Duration(seconds: 8),
      cancelToken: cancelToken,
    );
    final raw = decoded['items'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map(
          (entry) =>
              Map<String, Object?>.unmodifiable(entry.cast<String, Object?>()),
        )
        .toList(growable: false);
  }

  Future<int> downloadBlob({
    required LanPeer peer,
    required String sha256,
    required IOSink sink,
    void Function(int, int)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    if (!isValidSha256Hex(sha256))
      throw const FormatException('Invalid blob hash');
    cancelToken?.throwIfCancelled();
    final client = _open(peer, cancelToken);
    try {
      final response = await _send(
        client,
        peer,
        'GET',
        '/v2/lan/blobs/$sha256',
      );
      if (response.statusCode != 200)
        throw LanTransportException(
          'blob_download_failed',
          statusCode: response.statusCode,
        );
      if (response.contentLength > maxSyncedWallpaperBytes)
        throw const LanTransportException('blob_too_large');
      var received = 0;
      await for (final chunk in response) {
        cancelToken?.throwIfCancelled();
        received += chunk.length;
        if (received > maxSyncedWallpaperBytes)
          throw const LanTransportException('blob_too_large');
        sink.add(chunk);
        onProgress?.call(received, response.contentLength);
      }
      return received;
    } on Object {
      cancelToken?.throwIfCancelled();
      rethrow;
    } finally {
      _close(client);
    }
  }

  Future<List<int>> _readBounded(
    Stream<List<int>> response,
    int limit,
    SyncCancelToken? token,
  ) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      token?.throwIfCancelled();
      if (bytes.length + chunk.length > limit)
        throw const LanTransportException('response_too_large');
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}
