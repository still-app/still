import 'dart:async';
import 'dart:convert';

import 'lan_auth.dart';
import 'models.dart';
import 'peer_store.dart';

class LanTransportException implements Exception {
  const LanTransportException(this.code, {this.statusCode, this.message});
  final String code;
  final int? statusCode;
  final String? message;
  @override
  String toString() => message == null ? code : '$code: $message';
}

class LanPairingMessage {
  const LanPairingMessage({
    required this.kind,
    required this.requestId,
    required this.peer,
    required this.expiresAtUtc,
    this.targetFingerprint,
    this.token,
  });
  static const lifetime = Duration(minutes: 5);
  final String kind, requestId;
  final LanPeer peer;
  final DateTime expiresAtUtc;
  final String? targetFingerprint, token;
  Map<String, Object?> toJson() => {
    'version': 2,
    'kind': kind,
    'requestId': requestId,
    'peer': peer.toStorageJson(),
    'expiresAtUtc': expiresAtUtc.toIso8601String(),
    if (targetFingerprint != null) 'targetFingerprint': targetFingerprint,
    if (token != null) 'token': token,
  };
  String encode() =>
      'still-pair://v2/${base64Url.encode(utf8.encode(jsonEncode(toJson()))).replaceAll('=', '')}';
  factory LanPairingMessage.parse(String text, DateTime now) {
    if (text.length > 32768)
      throw const FormatException('Pairing invitation too large');
    final uri = Uri.tryParse(text.trim());
    if (uri == null ||
        uri.scheme != 'still-pair' ||
        uri.host != 'v2' ||
        uri.pathSegments.length != 1 ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('Invalid v2 pairing invitation');
    }
    return LanPairingMessage.fromJson(
      requireSyncMap(
        jsonDecode(
          utf8.decode(
            base64Url.decode(base64Url.normalize(uri.pathSegments.single)),
          ),
        ),
        'invitation',
      ),
      now,
    );
  }
  factory LanPairingMessage.fromJson(Map<String, Object?> raw, DateTime now) {
    final kind = requireSyncString(raw, 'kind');
    final peer = LanPeer.fromStorageJson(requireSyncMap(raw['peer'], 'peer'));
    final expiry = DateTime.parse(requireSyncString(raw, 'expiresAtUtc'))
        .toUtc();
    if (raw['version'] != 2 ||
        !['request', 'confirmation'].contains(kind) ||
        peer.needsRepair ||
        !now.isBefore(expiry) ||
        expiry.isAfter(now.add(lifetime + const Duration(seconds: 15))) ||
        peer.httpPort < 1 ||
        peer.httpPort > 65535 ||
        peer.host.isEmpty ||
        peer.host.length > 253) {
      throw const FormatException('Expired or invalid pairing invitation');
    }
    final id = requireSyncString(raw, 'requestId');
    if (!RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(id))
      throw const FormatException('Invalid pairing request');
    final token = optionalSyncString(raw['token']);
    final target = optionalSyncString(raw['targetFingerprint']);
    if (kind == 'confirmation' &&
        (token == null ||
            !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token) ||
            target == null ||
            !isValidSha256Hex(target))) {
      throw const FormatException('Invalid confirmation invitation');
    }
    return LanPairingMessage(
      kind: kind,
      requestId: id,
      peer: peer,
      expiresAtUtc: expiry,
      targetFingerprint: target,
      token: token,
    );
  }
}

/// Invitation state is private, bounded and durable. TLS, not this registry,
/// performs key possession/authentication; invitations never contain a key.
class LanPairingRegistry {
  LanPairingRegistry({required this.store, required this.clock});
  final WallpaperSyncPeerStore store;
  final DateTime Function() clock;
  final Map<String, Map<String, Object?>> _requests = {}, _grants = {};
  Future<void> _tail = Future.value();
  Future<T> _mutate<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<void> initialize() async {
    await _tail;
    _requests.clear();
    _grants.clear();
    final raw = await store.loadPairing();
    for (final pair in [('requests', _requests), ('grants', _grants)]) {
      final items = raw[pair.$1];
      if (items is List)
        for (final entry in items.take(32)) {
          final map = requireSyncMap(entry, 'pairing');
          final request = requireSyncMap(map['request'], 'request');
          try {
            final parsed = LanPairingMessage.fromJson(request, clock().toUtc());
            pair.$2[parsed.requestId] = map;
          } on FormatException {
            /* Expired invitations cannot be resumed. */
          }
        }
    }
  }

  void _prune() {
    for (final map in [_requests, _grants]) {
      map.removeWhere((_, value) {
        try {
          LanPairingMessage.fromJson(
            requireSyncMap(value['request'], 'request'),
            clock().toUtc(),
          );
          return false;
        } on FormatException {
          return true;
        }
      });
    }
  }

  Future<void> _save() => store.savePairing({
    'version': 2,
    'requests': _requests.values.toList(),
    'grants': _grants.values.toList(),
  });
  Iterable<LanPeer> get trustedPendingPeers sync* {
    _prune();
    for (final value in _grants.values)
      yield LanPairingMessage.fromJson(
        requireSyncMap(value['request'], 'request'),
        clock().toUtc(),
      ).peer;
    for (final value in _requests.values) {
      if (value['confirmation'] is Map)
        yield LanPairingMessage.fromJson(
          requireSyncMap(value['confirmation'], 'confirmation'),
          clock().toUtc(),
        ).peer;
    }
  }

  Future<LanPairingMessage> createRequest(LanPeer local) => _mutate(() async {
    _prune();
    if (_requests.length >= 16)
      throw const LanTransportException('too_many_pairing_requests');
    final request = LanPairingMessage(
      kind: 'request',
      requestId: generateRandomToken(bytes: 16),
      peer: local,
      expiresAtUtc: clock().toUtc().add(LanPairingMessage.lifetime),
    );
    _requests[request.requestId] = {'request': request.toJson()};
    await _save();
    return request;
  });
  Future<LanPairingMessage> acceptRequest(String text, LanPeer local) =>
      _mutate(() async {
        _prune();
        final request = LanPairingMessage.parse(text, clock().toUtc());
        if (request.kind != 'request' ||
            request.peer.deviceId == local.deviceId)
          throw const LanTransportException('invalid_pairing_request');
        if (_grants.containsKey(request.requestId))
          throw const LanTransportException('invitation_used');
        if (_grants.length >= 16)
          throw const LanTransportException('too_many_pairing_requests');
        final token = generateRandomToken();
        final confirmation = LanPairingMessage(
          kind: 'confirmation',
          requestId: request.requestId,
          peer: local,
          expiresAtUtc: request.expiresAtUtc,
          targetFingerprint: request.peer.certificateSha256,
          token: token,
        );
        _grants[request.requestId] = {
          'request': request.toJson(),
          'tokenHash': sha256Hex(utf8.encode(token)),
          'used': false,
        };
        await _save();
        return confirmation;
      });
  Future<LanPairingMessage> prepareConfirmation(String text, LanPeer local) =>
      _mutate(() async {
        _prune();
        final confirmation = LanPairingMessage.parse(text, clock().toUtc());
        final request = _requests[confirmation.requestId];
        if (confirmation.kind != 'confirmation' ||
            confirmation.targetFingerprint != local.certificateSha256 ||
            confirmation.peer.deviceId == local.deviceId ||
            request == null)
          throw const LanTransportException('confirmation_target_mismatch');
        request['confirmation'] = confirmation.toJson();
        await _save();
        return confirmation;
      });
  Future<LanPeer> consume({
    required String requestId,
    required String token,
    required String clientFingerprint,
    required Future<void> Function(LanPeer) savePeer,
  }) => _mutate(() async {
    _prune();
    final grant = _grants[requestId];
    if (grant == null)
      throw const LanTransportException('invitation_expired', statusCode: 410);
    final request = LanPairingMessage.fromJson(
      requireSyncMap(grant['request'], 'request'),
      clock().toUtc(),
    );
    if (request.peer.certificateSha256 != clientFingerprint ||
        !constantTimeEqualsString(
          grant['tokenHash'] as String,
          sha256Hex(utf8.encode(token)),
        )) {
      throw const LanTransportException(
        'invitation_identity_mismatch',
        statusCode: 403,
      );
    }
    if (grant['used'] == true)
      throw const LanTransportException('invitation_used', statusCode: 409);
    final peer = request.peer.copyWith(
      paired: true,
      needsRepair: false,
      online: true,
    );
    await savePeer(peer);
    grant['used'] = true;
    await _save();
    return peer;
  });
  Future<void> finish(String requestId) => _mutate(() async {
    _requests.remove(requestId);
    await _save();
  });
  Future<void> revoke(String peerId) => _mutate(() async {
    _grants.removeWhere(
      (_, v) =>
          requireSyncMap(
            requireSyncMap(v['request'], 'request')['peer'],
            'peer',
          )['deviceId'] ==
          peerId,
    );
    _requests.removeWhere(
      (_, v) =>
          v['confirmation'] is Map &&
          requireSyncMap(
                requireSyncMap(v['confirmation'], 'confirmation')['peer'],
                'peer',
              )['deviceId'] ==
              peerId,
    );
    await _save();
  });
  Future<void> drain() => _tail;
  Future<String?> cancel(String requestId) => _mutate(() async {
    final outgoing = _requests.remove(requestId);
    final grant = _grants[requestId];
    String? peerId;
    if (outgoing?['confirmation'] is Map) {
      peerId = requireSyncString(
        requireSyncMap(
          requireSyncMap(outgoing!['confirmation'], 'confirmation')['peer'],
          'peer',
        ),
        'deviceId',
      );
    }
    if (grant != null && grant['used'] != true) {
      _grants.remove(requestId);
      peerId = requireSyncString(
        requireSyncMap(
          requireSyncMap(grant['request'], 'request')['peer'],
          'peer',
        ),
        'deviceId',
      );
    }
    await _save();
    return peerId;
  });
}
