import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const defaultStunServers = <({String host, int port})>[
  (host: 'stun.cloudflare.com', port: 3478),
  (host: 'stun.l.google.com', port: 19302),
];

const _stunBindingRequest = 0x0001;
const _stunBindingSuccess = 0x0101;
const _stunMagicCookie = 0x2112A442;
const _attrMappedAddress = 0x0001;
const _attrXorMappedAddress = 0x0020;

/// Public reflexive UDP endpoint discovered via RFC 5389 STUN.
class NatEndpoint {
  const NatEndpoint({
    required this.host,
    required this.port,
    required this.discoveredAtUtc,
  });

  final String host;
  final int port;
  final DateTime discoveredAtUtc;

  Map<String, Object?> toJson() => {
    'host': host,
    'port': port,
    'discoveredAtUtc': discoveredAtUtc.toUtc().toIso8601String(),
  };

  static NatEndpoint? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final host = raw['host'];
    final port = raw['port'];
    final discovered = raw['discoveredAtUtc'];
    if (host is! String || host.trim().isEmpty || port is! num) return null;
    final portInt = port.toInt();
    if (portInt < 1 || portInt > 65535) return null;
    final parsed = discovered is String
        ? DateTime.tryParse(discovered)?.toUtc()
        : null;
    return NatEndpoint(
      host: host.trim(),
      port: portInt,
      discoveredAtUtc:
          parsed ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

class NatPunchResult {
  const NatPunchResult({
    required this.succeeded,
    required this.remoteHost,
    required this.remotePort,
    this.rtt,
  });

  final bool succeeded;
  final String remoteHost;
  final int remotePort;
  final Duration? rtt;
}

/// Builds a 20-byte RFC 5389 STUN Binding Request with a random 96-bit txId.
({Uint8List packet, Uint8List transactionId}) buildStunBindingRequest([
  Random? random,
]) {
  final rng = random ?? Random.secure();
  final packet = Uint8List(20);
  final view = ByteData.sublistView(packet);
  view.setUint16(0, _stunBindingRequest);
  view.setUint16(2, 0);
  view.setUint32(4, _stunMagicCookie);
  final txId = Uint8List(12);
  for (var i = 0; i < 12; i++) {
    final b = rng.nextInt(256);
    txId[i] = b;
    packet[8 + i] = b;
  }
  return (packet: packet, transactionId: txId);
}

/// Parses an RFC 5389 STUN Binding Success Response, extracting the IPv4
/// XOR-MAPPED-ADDRESS (preferred) or MAPPED-ADDRESS.
({String host, int port})? parseStunBindingResponse(
  Uint8List data,
  Uint8List expectedTransactionId,
) {
  if (data.length < 20 || expectedTransactionId.length != 12) return null;
  final view = ByteData.sublistView(data);
  if (view.getUint16(0) != _stunBindingSuccess) return null;
  final msgLen = view.getUint16(2);
  if (20 + msgLen > data.length) return null;
  if (view.getUint32(4) != _stunMagicCookie) return null;
  for (var i = 0; i < 12; i++) {
    if (data[8 + i] != expectedTransactionId[i]) return null;
  }

  ({String host, int port})? fallbackMapped;
  var offset = 20;
  final end = 20 + msgLen;
  while (offset + 4 <= end) {
    final attrType = view.getUint16(offset);
    final attrLen = view.getUint16(offset + 2);
    offset += 4;
    if (offset + attrLen > end) break;
    if (attrType == _attrXorMappedAddress && attrLen >= 8) {
      final family = data[offset + 1];
      if (family == 0x01) {
        final port = view.getUint16(offset + 2) ^ (_stunMagicCookie >> 16);
        final cookieBytes = [
          (_stunMagicCookie >> 24) & 0xFF,
          (_stunMagicCookie >> 16) & 0xFF,
          (_stunMagicCookie >> 8) & 0xFF,
          _stunMagicCookie & 0xFF,
        ];
        final ip = List<int>.generate(
          4,
          (i) => data[offset + 4 + i] ^ cookieBytes[i],
        );
        if (port >= 1 && port <= 65535) {
          return (host: ip.join('.'), port: port);
        }
      }
    } else if (attrType == _attrMappedAddress && attrLen >= 8) {
      final family = data[offset + 1];
      if (family == 0x01) {
        final port = view.getUint16(offset + 2);
        final ip = [
          data[offset + 4],
          data[offset + 5],
          data[offset + 6],
          data[offset + 7],
        ];
        if (port >= 1 && port <= 65535) {
          fallbackMapped = (host: ip.join('.'), port: port);
        }
      }
    }
    // STUN attributes are padded to 4-byte boundaries.
    offset += (attrLen + 3) & ~3;
  }
  return fallbackMapped;
}

/// Self-contained RFC 5389 STUN client + active UDP hole-puncher.
/// Zero central Still server dependency: uses public STUN only to discover
/// the external reflexive mapping and sends direct UDP punch bursts to peers.
class UdpNatTraversal {
  UdpNatTraversal({
    this.stunServers = defaultStunServers,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final List<({String host, int port})> stunServers;
  final DateTime Function() _clock;

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _sub;
  NatEndpoint? _reflexiveEndpoint;
  int _handlerSeq = 0;
  final Map<String, void Function(Datagram)> _packetHandlers = {};

  bool get running => _socket != null;
  int? get localPort => _socket?.port;
  NatEndpoint? get reflexiveEndpoint => _reflexiveEndpoint;

  Future<int?> start({int bindPort = 0}) async {
    if (_socket != null) return _socket!.port;
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        bindPort,
        reuseAddress: true,
      );
      _socket = socket;
      _sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        while (true) {
          final d = socket.receive();
          if (d == null) break;
          for (final handler in _packetHandlers.values.toList()) {
            handler(d);
          }
        }
      }, onError: (_) {});
      return socket.port;
    } on Object {
      return null;
    }
  }

  Future<void> stop() async {
    _packetHandlers.clear();
    _reflexiveEndpoint = null;
    await _sub?.cancel();
    _sub = null;
    _socket?.close();
    _socket = null;
  }

  Future<NatEndpoint?> discoverReflexiveEndpoint({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (_socket == null) {
      final port = await start();
      if (port == null) return null;
    }
    final socket = _socket!;
    for (final server in stunServers) {
      try {
        final addrs = await InternetAddress.lookup(
          server.host,
          type: InternetAddressType.IPv4,
        ).timeout(timeout);
        if (addrs.isEmpty) continue;
        final target = addrs.first;
        final req = buildStunBindingRequest();
        final completer = Completer<({String host, int port})?>();
        final handlerKey = 'stun-${++_handlerSeq}';
        _packetHandlers[handlerKey] = (datagram) {
          if (completer.isCompleted) return;
          final parsed = parseStunBindingResponse(
            datagram.data,
            req.transactionId,
          );
          if (parsed != null) completer.complete(parsed);
        };
        try {
          socket.send(req.packet, target, server.port);
          final result = await completer.future.timeout(
            timeout,
            onTimeout: () => null,
          );
          if (result != null) {
            final endpoint = NatEndpoint(
              host: result.host,
              port: result.port,
              discoveredAtUtc: _clock().toUtc(),
            );
            _reflexiveEndpoint = endpoint;
            return endpoint;
          }
        } finally {
          _packetHandlers.remove(handlerKey);
        }
      } on Object {
        // Try next STUN server.
      }
    }
    return null;
  }

  /// Actively sends periodic UDP hole-punch datagrams to [remote] until a
  /// matching reciprocal punch or ACK arrives from [expectedPeerDeviceId]
  /// carrying [expectedPeerCertPinPrefix].
  ///
  /// Note: UDP punching verifies reflexive NAT reachability and opens cone
  /// mappings; authenticated wallpaper data transfer continues over mTLS TCP
  /// (probing the punched reflexive host on the peer's mTLS port).
  Future<NatPunchResult> punchPeer({
    required NatEndpoint remote,
    required String localDeviceId,
    required String expectedPeerDeviceId,
    required String certPinPrefix,
    required String expectedPeerCertPinPrefix,
    Duration duration = const Duration(milliseconds: 2500),
    Duration interval = const Duration(milliseconds: 150),
  }) async {
    final normalizedExpectedPin = expectedPeerCertPinPrefix
        .trim()
        .toLowerCase();
    final normalizedLocalPin = certPinPrefix.trim().toLowerCase();
    if (normalizedExpectedPin.isEmpty || normalizedLocalPin.isEmpty) {
      return NatPunchResult(
        succeeded: false,
        remoteHost: remote.host,
        remotePort: remote.port,
      );
    }
    if (_socket == null) {
      final port = await start();
      if (port == null) {
        return NatPunchResult(
          succeeded: false,
          remoteHost: remote.host,
          remotePort: remote.port,
        );
      }
    }
    final socket = _socket!;
    final targetAddr = InternetAddress.tryParse(remote.host);
    if (targetAddr == null) {
      return NatPunchResult(
        succeeded: false,
        remoteHost: remote.host,
        remotePort: remote.port,
      );
    }

    final sw = Stopwatch()..start();
    final completer = Completer<NatPunchResult>();
    final handlerKey = 'punch-$expectedPeerDeviceId-${++_handlerSeq}';
    final punchBytes = utf8.encode(
      jsonEncode({
        'type': 'still-punch-v1',
        'from': localDeviceId,
        'to': expectedPeerDeviceId,
        'pin': normalizedLocalPin,
      }),
    );
    final ackBytes = utf8.encode(
      jsonEncode({
        'type': 'still-punch-ack-v1',
        'from': localDeviceId,
        'to': expectedPeerDeviceId,
        'pin': normalizedLocalPin,
      }),
    );

    _packetHandlers[handlerKey] = (datagram) {
      if (datagram.data.length > 1024) return;
      try {
        final decoded = jsonDecode(utf8.decode(datagram.data));
        if (decoded is! Map) return;
        final type = decoded['type'];
        if (type != 'still-punch-v1' && type != 'still-punch-ack-v1') return;
        if (decoded['from'] != expectedPeerDeviceId) return;
        if (decoded['to'] != localDeviceId) return;
        final incomingPin = decoded['pin'];
        if (incomingPin is! String ||
            incomingPin.trim().toLowerCase() != normalizedExpectedPin) {
          return;
        }
        if (type == 'still-punch-v1') {
          try {
            socket.send(ackBytes, datagram.address, datagram.port);
          } on Object {
            // Best-effort ACK.
          }
        }
        if (!completer.isCompleted) {
          completer.complete(
            NatPunchResult(
              succeeded: true,
              remoteHost: datagram.address.address,
              remotePort: datagram.port,
              rtt: sw.elapsed,
            ),
          );
        }
      } on Object {
        // Ignore non-punch UDP packets.
      }
    };

    Timer? burst;
    try {
      void sendOnce() {
        try {
          socket.send(punchBytes, targetAddr, remote.port);
        } on Object {
          // Ignore transient UDP send failures while punching.
        }
      }

      sendOnce();
      burst = Timer.periodic(interval, (_) => sendOnce());
      return await completer.future.timeout(
        duration,
        onTimeout: () => NatPunchResult(
          succeeded: false,
          remoteHost: remote.host,
          remotePort: remote.port,
        ),
      );
    } finally {
      burst?.cancel();
      _packetHandlers.remove(handlerKey);
    }
  }
}
