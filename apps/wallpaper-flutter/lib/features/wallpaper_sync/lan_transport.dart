import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'lan_auth.dart';
import 'lan_client.dart';
import 'lan_discovery.dart' show selectPreferredLanHost;
import 'lan_identity.dart';
import 'lan_pairing_server.dart';
import 'models.dart';
import 'peer_store.dart';
import 'task_scope.dart';

export 'lan_pairing_server.dart' show LanTransportException, LanPairingMessage;

/// TLS 1.3 only. A device's certificate, not a JSON/header device ID, is the
/// authenticated principal for every event, ACK and image request.
class LanTransport {
  LanTransport({
    String? localDeviceId,
    String Function()? localDeviceIdProvider,
    required this.localName,
    required this.localPlatform,
    required this.isReceiveEnabled,
    required this.pairedPeers,
    required this.onPeerPaired,
    required this.onPeerUnpaired,
    required this.onEventReceived,
    required this.resolveBlobFile,
    required this.identityProvider,
    required WallpaperSyncPeerStore store,
    required this.bindLocalIdentity,
    this.onAckReceived,
    DateTime Function()? clock,
  }) : assert(localDeviceId != null || localDeviceIdProvider != null),
       _localDeviceIdStatic = localDeviceId,
       _localDeviceIdProvider = localDeviceIdProvider,
       _clock = clock ?? DateTime.now {
    _client = LanHttpClient(identity: () => _identity!);
    _pairings = LanPairingRegistry(store: store, clock: _clock);
  }
  final String? _localDeviceIdStatic;
  final String Function()? _localDeviceIdProvider;
  String get localDeviceId =>
      _localDeviceIdProvider?.call() ?? _localDeviceIdStatic!;
  final String localPlatform;
  final String Function() localName;
  final bool Function() isReceiveEnabled;
  final List<LanPeer> Function() pairedPeers;
  final Future<void> Function(LanPeer) onPeerPaired;
  final Future<void> Function(String) onPeerUnpaired;
  final Future<SyncEventReceipt> Function(WallpaperSyncEvent, LanPeer)
  onEventReceived;
  final Future<File?> Function(String) resolveBlobFile;
  final Future<LanTlsIdentity> Function() identityProvider;
  final Future<void> Function(String) bindLocalIdentity;
  final Future<void> Function(SyncEventReceipt)? onAckReceived;
  final DateTime Function() _clock;
  late final LanHttpClient _client;
  late final LanPairingRegistry _pairings;
  LanTlsIdentity? _identity;
  HttpServer? _server;
  String _bindHost = '0.0.0.0';
  int _boundPort = 0;
  Future<void> _listener = Future.value();
  bool _enabled = false;
  final SyncTaskScope _serverTasks = SyncTaskScope();
  bool get running => _server != null;
  int? get boundPort => _server?.port;

  Future<int> start({String host = '0.0.0.0', int port = 0}) async {
    await _listener;
    _enabled = true;
    if (_server != null) return _server!.port;
    // Revalidate the persistent key/certificate on every enable/resume. A bad
    // on-disk identity must fail explicitly, never be hidden by a cached one.
    _identity = await identityProvider();
    await bindLocalIdentity(_identity!.fingerprint);
    await _pairings.initialize();
    _serverTasks.open();
    _bindHost = host;
    _boundPort = port;
    await _refreshListener();
    return _boundPort;
  }

  Future<void> _refreshListener() {
    final next = _listener.then((_) async {
      if (!_enabled) return;
      final old = _server;
      _server = null;
      if (old != null) await old.close(force: true);
      if (!_enabled) return;
      final trusted = [
        ...pairedPeers().where((p) => p.paired),
        ..._pairings.trustedPendingPeers,
      ];
      final context = _identity!.context(
        trustedCertificates: trusted.map((p) => p.certificatePem!).toSet(),
      );
      final server = await HttpServer.bindSecure(
        _bindHost,
        _boundPort,
        context,
        requestClientCertificate: true,
      );
      if (!_enabled) {
        await server.close(force: true);
        return;
      }
      _server = server;
      _boundPort = server.port;
      server.listen(
        (request) => unawaited(
          _serverTasks
              .run((token) => _handleRequest(request, token))
              .catchError((Object _) async {
                try {
                  await request.response.close();
                } on Object {
                  /* Closed TLS connection. */
                }
              }),
        ),
        onError: (Object _) {
          // Failed TLS handshakes never become HTTP requests.
        },
      );
    });
    _listener = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  Future<void> stop() async {
    _enabled = false;
    final drained = _serverTasks.closeAndDrain();
    await _listener;
    final server = _server;
    _server = null;
    _client.abortAll();
    if (server != null) await server.close(force: true);
    await _pairings.drain();
    await drained;
  }

  Future<LanPeer> _localPeer() async {
    if (!running) throw const LanTransportException('lan_sync_disabled');
    var host = _bindHost;
    if (host == '0.0.0.0' || host == '::') {
      host = await selectPreferredLanHost();
    }
    return LanPeer(
      deviceId: localDeviceId,
      name: localName(),
      platform: localPlatform,
      host: host,
      httpPort: _boundPort,
      paired: false,
      receiveEnabled: isReceiveEnabled(),
      online: true,
      lastSeenUtc: _clock().toUtc(),
      certificatePem: _identity!.certificatePem,
      certificateSha256: _identity!.fingerprint,
    );
  }

  Future<String> createPairingRequest() async =>
      (await _pairings.createRequest(await _localPeer())).encode();
  Future<String> acceptPairingRequest(String text) async {
    final invitation = await _pairings.acceptRequest(text, await _localPeer());
    await _refreshListener();
    return invitation.encode();
  }

  Future<LanPeer> completePairing(String text) async {
    final invitation = await _pairings.prepareConfirmation(
      text,
      await _localPeer(),
    );
    final peer = await _client.confirm(invitation);
    await onPeerPaired(peer);
    await _pairings.finish(invitation.requestId);
    await _refreshListener();
    return peer;
  }

  Future<void> revokePeer(LanPeer peer, {bool notifyRemote = true}) async {
    _client.abortPeer(peer.deviceId);
    await _pairings.revoke(peer.deviceId);
    await onPeerUnpaired(peer.deviceId);
    if (running) await _refreshListener();
    if (notifyRemote) {
      try {
        await _client.jsonRequest(
          peer: peer,
          method: 'POST',
          path: '/v2/lan/unpair',
        );
      } on Object {
        /* Local revocation is immediate even when the peer is offline. */
      }
    }
  }

  Future<void> cancelPairing(String requestId) async {
    final peerId = await _pairings.cancel(requestId);
    if (peerId != null) _client.abortPeer(peerId);
    if (running) await _refreshListener();
  }

  Future<SyncEventReceipt> sendEvent({
    required LanPeer peer,
    required WallpaperSyncEvent event,
    SyncCancelToken? cancelToken,
  }) => _client.sendEvent(peer: peer, event: event, cancelToken: cancelToken);
  Future<void> sendAck({
    required LanPeer peer,
    required SyncEventReceipt receipt,
    SyncCancelToken? cancelToken,
  }) => _client.sendAck(peer: peer, receipt: receipt, cancelToken: cancelToken);
  Future<int> downloadBlob({
    required LanPeer peer,
    required String sha256,
    required IOSink sink,
    void Function(int, int)? onProgress,
    SyncCancelToken? cancelToken,
  }) => _client.downloadBlob(
    peer: peer,
    sha256: sha256,
    sink: sink,
    onProgress: onProgress,
    cancelToken: cancelToken,
  );

  LanPeer? _authenticatedPeer(HttpRequest request) {
    final certificate = request.certificate;
    if (certificate == null) return null;
    final pin = sha256Hex(certificate.der);
    return pairedPeers()
        .where((p) => p.paired && p.certificateSha256 == pin)
        .firstOrNull;
  }

  Future<void> _handleRequest(
    HttpRequest request,
    SyncCancelToken token,
  ) async {
    try {
      token.throwIfCancelled();
      final path = request.uri.path, method = request.method;
      if (path == '/v2/lan/pair/confirm' && method == 'POST') {
        if (request.certificate == null) {
          await _json(request, 403, {'error': 'client_certificate_required'});
          return;
        }
        final body = await _body(request);
        token.throwIfCancelled();
        await _pairings.consume(
          requestId: requireSyncString(body, 'requestId'),
          token: requireSyncString(body, 'token'),
          clientFingerprint: sha256Hex(request.certificate!.der),
          savePeer: onPeerPaired,
        );
        await _json(request, 200, {'paired': true, 'deviceId': localDeviceId});
        return;
      }
      final peer = _authenticatedPeer(request);
      if (peer == null) {
        await _json(request, 403, {'error': 'unpaired_device'});
        return;
      }
      if (path == '/v2/lan/pair/status' && method == 'GET') {
        await _json(request, 200, {'paired': true, 'deviceId': localDeviceId});
        return;
      }
      if (path == '/v2/lan/unpair' && method == 'POST') {
        _client.abortPeer(peer.deviceId);
        await _pairings.revoke(peer.deviceId);
        await onPeerUnpaired(peer.deviceId);
        await _json(request, 200, {'unpaired': true});
        if (running) await _refreshListener();
        return;
      }
      if (path == '/v2/lan/events' && method == 'POST') {
        final event = WallpaperSyncEvent.fromJson(await _body(request));
        token.throwIfCancelled();
        if (event.originDeviceId != peer.deviceId) {
          await _json(request, 403, {'error': 'origin_device_mismatch'});
          return;
        }
        final receipt = await onEventReceived(event, peer);
        await _json(request, 200, receipt.toJson());
        return;
      }
      if (path == '/v2/lan/acks' && method == 'POST') {
        final receipt = SyncEventReceipt.fromJson(await _body(request));
        token.throwIfCancelled();
        if (receipt.deviceId != peer.deviceId) {
          await _json(request, 403, {'error': 'ack_device_mismatch'});
          return;
        }
        await onAckReceived?.call(receipt);
        await _json(request, 200, {});
        return;
      }
      if (path.startsWith('/v2/lan/blobs/') && method == 'GET') {
        final hash = path.substring('/v2/lan/blobs/'.length);
        if (!isValidSha256Hex(hash))
          throw const FormatException('Invalid hash');
        final file = await resolveBlobFile(hash);
        if (file == null || !await file.exists()) {
          await _json(request, 404, {'error': 'blob_not_found'});
          return;
        }
        final size = await file.length();
        token.throwIfCancelled();
        if (size <= 0 || size > maxSyncedWallpaperBytes) {
          await _json(request, 413, {'error': 'blob_too_large'});
          return;
        }
        if (_authenticatedPeer(request) == null) {
          await _json(request, 403, {'error': 'unpaired_device'});
          return;
        }
        request.response.headers.contentType = ContentType.binary;
        request.response.contentLength = size;
        await for (final chunk in file.openRead()) {
          token.throwIfCancelled();
          if (_authenticatedPeer(request) == null)
            throw const LanTransportException('peer_revoked');
          request.response.add(chunk);
        }
        await request.response.close();
        return;
      }
      await _json(request, 404, {'error': 'not_found'});
    } on LanTransportException catch (error) {
      await _json(request, error.statusCode ?? 400, {'error': error.code});
    } on FormatException {
      await _json(request, 400, {'error': 'invalid_request'});
    } on Object {
      try {
        await _json(request, 500, {'error': 'request_failed'});
      } on Object {
        /* Closed socket. */
      }
    }
  }

  Future<Map<String, Object?>> _body(HttpRequest request) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (bytes.length + chunk.length > 512 * 1024)
        throw const FormatException('Request too large');
      bytes.add(chunk);
    }
    return requireSyncMap(
      jsonDecode(utf8.decode(bytes.takeBytes())),
      'request',
    );
  }

  Future<void> _json(
    HttpRequest request,
    int status,
    Map<String, Object?> body,
  ) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
    await request.response.close();
  }
}
