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
  void abortPeer(String peerId) {
    for (final entry in _active.entries.toList()) {
      if (entry.value == peerId) {
        entry.key.close(force: true);
        _active.remove(entry.key);
      }
    }
  }

  void abortAll() {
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

  Future<HttpClientResponse> _send(
    HttpClient client,
    LanPeer peer,
    String method,
    String path, {
    List<int>? body,
  }) async {
    final request = await client.openUrl(
      method,
      Uri(scheme: 'https', host: peer.host, port: peer.httpPort, path: path),
    );
    request.followRedirects = false;
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close();
    if (response.certificate == null ||
        sha256Hex(response.certificate!.der) != peer.certificateSha256) {
      throw const LanTransportException('peer_identity_mismatch');
    }
    return response;
  }

  Future<Map<String, Object?>> jsonRequest({
    required LanPeer peer,
    required String method,
    required String path,
    Map<String, Object?>? body,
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
    SyncCancelToken? cancelToken,
  }) async => SyncEventReceipt.fromJson(
    await jsonRequest(
      peer: peer,
      method: 'POST',
      path: '/v2/lan/events',
      body: event.toJson(),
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
