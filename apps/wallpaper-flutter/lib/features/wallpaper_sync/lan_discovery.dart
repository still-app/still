import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';

const _virtualInterfaceMarkers = <String>[
  'vethernet',
  'wsl',
  'docker',
  'br-',
  'veth',
  'virbr',
  'vmnet',
  'vboxnet',
  'vbox',
  'vmware',
  'virtualbox',
  'awdl',
  'llw',
  'anpi',
  'bridge',
  'hyper-v',
  'tailscale',
  'utun',
  'tun',
  'tap',
  'wg',
  'zerotier',
  'npcap',
  'loopback',
  'teredo',
  'isatap',
  'bluetooth',
  'hamachi',
  'radmin',
  'clash',
  'mihomo',
  'sing-box',
];

const _namedTunnelInterfaceMarkers = <String>[
  'tailscale',
  'netbird',
  'wireguard',
  'zerotier',
  'wg',
  'wt',
];

const _genericTunnelInterfaceMarkers = <String>['utun', 'tun', 'tap'];

bool isVirtualLanInterfaceName(String name) {
  final lower = name.toLowerCase();
  for (final marker in _virtualInterfaceMarkers) {
    if (lower.contains(marker)) return true;
  }
  return false;
}

bool _matchesInterfaceMarker(String lower, List<String> markers) {
  for (final marker in markers) {
    if (lower == marker ||
        lower.startsWith(marker) ||
        lower.contains('$marker-') ||
        lower.contains('_$marker')) {
      return true;
    }
  }
  return false;
}

bool _isExcludedVirtualAdapter(String lower) =>
    lower.contains('clash') ||
    lower.contains('mihomo') ||
    lower.contains('sing-box') ||
    lower.contains('docker') ||
    lower.contains('veth') ||
    lower.contains('vmnet') ||
    lower.contains('vbox') ||
    lower.contains('wsl') ||
    lower.contains('hyper-v') ||
    lower.contains('awdl') ||
    lower.contains('llw') ||
    lower.contains('anpi');

/// Identifies active point-to-point / overlay VPN tunnel interfaces (WireGuard,
/// Tailscale, NetBird, ZeroTier, utun/wt) that can carry direct peer-to-peer
/// traffic across subnets. Local-only/proxy/container virtual adapters are
/// excluded so host-only junk is never advertised.
bool isRoutableTunnelInterfaceName(String name) {
  final lower = name.toLowerCase();
  if (_isExcludedVirtualAdapter(lower)) return false;
  return _matchesInterfaceMarker(lower, _namedTunnelInterfaceMarkers) ||
      _matchesInterfaceMarker(lower, _genericTunnelInterfaceMarkers);
}

/// Returns true for RFC 6598 Shared Address Space (`100.64.0.0/10`), the
/// standard CGNAT overlay range used by WireGuard mesh VPNs (Tailscale,
/// NetBird, Headscale) on generic macOS `utun*` interfaces.
bool isCgnatOverlayIpv4(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final raw = address.rawAddress;
  return raw.length == 4 && raw[0] == 100 && raw[1] >= 64 && raw[1] <= 127;
}

/// Decides whether [address] on tunnel interface [interfaceName] should be
/// advertised for P2P discovery. Explicitly named VPN adapters allow any usable
/// IPv4, whereas generic OS `utun*`/`tun*`/`tap*` interfaces require RFC 6598
/// overlay addresses so macOS proxy TUNs binding arbitrary private ranges are
/// excluded.
bool isRoutableTunnelAddress(String interfaceName, InternetAddress address) {
  if (!isUsableLanIpv4(address)) return false;
  final lower = interfaceName.toLowerCase();
  if (_isExcludedVirtualAdapter(lower)) return false;
  if (_matchesInterfaceMarker(lower, _namedTunnelInterfaceMarkers)) {
    return true;
  }
  if (_matchesInterfaceMarker(lower, _genericTunnelInterfaceMarkers)) {
    return isCgnatOverlayIpv4(address);
  }
  return false;
}

bool isLinkLocalIpv4(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final raw = address.rawAddress;
  return raw.length == 4 && raw[0] == 169 && raw[1] == 254;
}

bool isUsableLanIpv4(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return false;
  }
  final raw = address.rawAddress;
  if (raw.length != 4) return false;
  if (raw[0] == 0 || (raw[0] == 169 && raw[1] == 254)) return false;
  // Exclude RFC 2544 / common TUN fake-IP range 198.18.0.0/15.
  if (raw[0] == 198 && (raw[1] == 18 || raw[1] == 19)) return false;
  return true;
}

bool isPrivateLanIpv4(InternetAddress address) {
  if (!isUsableLanIpv4(address)) return false;
  final raw = address.rawAddress;
  return raw[0] == 10 ||
      (raw[0] == 192 && raw[1] == 168) ||
      (raw[0] == 172 && raw[1] >= 16 && raw[1] <= 31);
}

Future<List<({NetworkInterface interface, InternetAddress address})>>
listUsableLanIpv4Interfaces() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  );
  final physicalPrivate =
      <({NetworkInterface interface, InternetAddress address})>[];
  final physicalOther =
      <({NetworkInterface interface, InternetAddress address})>[];
  final routableTunnel =
      <({NetworkInterface interface, InternetAddress address})>[];
  final fallbackOther =
      <({NetworkInterface interface, InternetAddress address})>[];

  for (final iface in interfaces) {
    final virtual = isVirtualLanInterfaceName(iface.name);
    for (final addr in iface.addresses) {
      if (!isUsableLanIpv4(addr)) continue;
      final entry = (interface: iface, address: addr);
      if (!virtual && isPrivateLanIpv4(addr)) {
        physicalPrivate.add(entry);
      } else if (!virtual) {
        physicalOther.add(entry);
      } else if (isRoutableTunnelAddress(iface.name, addr)) {
        routableTunnel.add(entry);
      } else {
        fallbackOther.add(entry);
      }
    }
  }
  if (physicalPrivate.isNotEmpty ||
      physicalOther.isNotEmpty ||
      routableTunnel.isNotEmpty) {
    return [...physicalPrivate, ...physicalOther, ...routableTunnel];
  }
  return fallbackOther;
}

Future<String> selectPreferredLanHost() async {
  try {
    final usable = await listUsableLanIpv4Interfaces();
    if (usable.isNotEmpty) return usable.first.address.address;
  } on Object {
    // Fallback below.
  }
  return '127.0.0.1';
}

Future<List<String>> listUsableLanHosts() async {
  try {
    final usable = await listUsableLanIpv4Interfaces();
    final out = <String>[];
    for (final entry in usable) {
      final ip = entry.address.address;
      if (!out.contains(ip)) out.add(ip);
    }
    return List.unmodifiable(out);
  } on Object {
    return const [];
  }
}

String? computeSubnetBroadcastIpv4(InternetAddress address) {
  if (!isPrivateLanIpv4(address)) return null;
  final raw = address.rawAddress;
  if (raw.length != 4) return null;
  return '${raw[0]}.${raw[1]}.${raw[2]}.255';
}

class LanDiscoveryAnnouncement {
  const LanDiscoveryAnnouncement({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.httpPort,
    required this.receiveEnabled,
    this.rotationCapable = false,
    this.hosts = const [],
    this.protocolVersion = 2,
  });

  final String deviceId;
  final String name;
  final String platform;
  final int httpPort;
  final bool receiveEnabled;
  final bool rotationCapable;
  final List<String> hosts;
  final int protocolVersion;

  Map<String, Object?> toJson() => {
    'protocolVersion': protocolVersion,
    'deviceId': deviceId,
    'name': name,
    'platform': platform,
    'httpPort': httpPort,
    'receiveEnabled': receiveEnabled,
    'rotationCapable': rotationCapable,
    if (hosts.isNotEmpty) 'hosts': hosts,
  };
}

class LanDiscoveryService {
  LanDiscoveryService({
    this.multicastAddress = defaultLanMulticastAddress,
    this.port = defaultLanDiscoveryPort,
    this.announceInterval = const Duration(seconds: 10),
    this.staleTimeout = const Duration(seconds: 35),
    this.solicitReplyCooldown = const Duration(seconds: 2),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final String multicastAddress;
  final int port;
  final Duration announceInterval;
  final Duration staleTimeout;
  final Duration solicitReplyCooldown;
  final DateTime Function() _clock;

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _subscription;
  Timer? _timer;
  Timer? _rebindTimer;
  LanDiscoveryAnnouncement Function()? _announcementBuilder;
  void Function(LanPeer discovered)? _onPeerSeen;
  void Function(Set<String> offlineDeviceIds)? _onPeersStale;
  final Map<String, DateTime> _lastSeenByDevice = {};
  final Map<String, DateTime> _lastSolicitReplyByIp = {};
  final Set<String> _subnetBroadcasts = {};
  bool _running = false;

  bool get running => _running;

  Future<bool> start({
    required LanDiscoveryAnnouncement Function() announcementBuilder,
    required void Function(LanPeer discovered) onPeerSeen,
    required void Function(Set<String> offlineDeviceIds) onPeersStale,
  }) async {
    await stop();
    _announcementBuilder = announcementBuilder;
    _onPeerSeen = onPeerSeen;
    _onPeersStale = onPeersStale;
    _running = true;

    final bound = await _bindSocket();
    var ticks = 0;
    _timer = Timer.periodic(announceInterval, (_) {
      if (_socket == null) {
        pruneStalePeers();
        return;
      }
      ticks++;
      if (ticks % 6 == 0) {
        unawaited(_refreshMulticastInterfaces());
      }
      announceNow();
      pruneStalePeers();
    });
    return bound;
  }

  Future<bool> _bindSocket() async {
    if (!_running) return false;
    await _subscription?.cancel();
    _subscription = null;
    _socket?.close();
    _socket = null;
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
        reusePort: false,
      );
      if (!_running) {
        socket.close();
        return false;
      }
      _socket = socket;
      try {
        socket.broadcastEnabled = true;
      } on Object {
        // Broadcast unavailable in restricted environments.
      }
      try {
        socket.joinMulticast(InternetAddress(multicastAddress));
      } on Object {
        // Multicast group join unavailable; broadcast or manual connect still works.
      }
      await _refreshMulticastInterfaces();
      _subscription = socket.listen(
        _handleEvent,
        onError: (_) => _scheduleRebind(),
        onDone: _scheduleRebind,
      );
      announceNow();
      solicitNow();
      return true;
    } on Object {
      // Gracefully degrade when UDP sockets are unavailable/sandboxed.
      _socket?.close();
      _socket = null;
      return false;
    }
  }

  void _scheduleRebind() {
    if (!_running) return;
    _subscription = null;
    _socket?.close();
    _socket = null;
    if (_rebindTimer != null) return;
    _rebindTimer = Timer(const Duration(seconds: 3), () {
      _rebindTimer = null;
      if (_running) unawaited(_bindSocket());
    });
  }

  Future<void> _refreshMulticastInterfaces() async {
    final socket = _socket;
    if (!_running || socket == null) return;
    try {
      final multicastAddr = InternetAddress(multicastAddress);
      final usable = await listUsableLanIpv4Interfaces();
      final joined = <int>{};
      final broadcasts = <String>{};
      for (final entry in usable) {
        final bcast = computeSubnetBroadcastIpv4(entry.address);
        if (bcast != null) broadcasts.add(bcast);
        if (!joined.add(entry.interface.index)) continue;
        try {
          socket.joinMulticast(multicastAddr, entry.interface);
        } on Object {
          // Best-effort re-join after sleep/wake or network switch.
        }
      }
      _subnetBroadcasts
        ..clear()
        ..addAll(broadcasts);
    } on Object {
      // Ignore transient interface enumeration errors.
    }
  }

  void announceNow() {
    final socket = _socket;
    final builder = _announcementBuilder;
    if (!_running || socket == null || builder == null) return;
    final announcement = builder();
    if (announcement.httpPort <= 0) return;
    final payload = utf8.encode(jsonEncode(announcement.toJson()));
    try {
      socket.send(payload, InternetAddress(multicastAddress), port);
    } on Object {
      // Ignore transient multicast errors.
    }
    try {
      socket.send(payload, InternetAddress('255.255.255.255'), port);
    } on Object {
      // Ignore transient broadcast errors.
    }
    for (final bcast in _subnetBroadcasts) {
      try {
        socket.send(payload, InternetAddress(bcast), port);
      } on Object {
        // Ignore transient per-interface subnet broadcast errors.
      }
    }
  }

  /// Actively solicits immediate unicast announcements from LAN peers and
  /// optionally known peer hosts (active sniffing without waiting for timers).
  void solicitNow({Iterable<String> unicastHosts = const []}) {
    final socket = _socket;
    final builder = _announcementBuilder;
    if (!_running || socket == null || builder == null) return;
    final local = builder();
    final payload = utf8.encode(
      jsonEncode({
        'protocolVersion': 2,
        'kind': 'solicit',
        'deviceId': local.deviceId,
      }),
    );
    final seenTargets = <String>{};
    for (final target in [
      multicastAddress,
      '255.255.255.255',
      ..._subnetBroadcasts,
      ...unicastHosts,
    ]) {
      final addr = InternetAddress.tryParse(target.trim());
      if (addr == null || addr.type != InternetAddressType.IPv4) continue;
      if (!seenTargets.add(addr.address)) continue;
      try {
        socket.send(payload, addr, port);
      } on Object {
        // Ignore unreachable solicitation targets.
      }
    }
  }

  void _replyUnicast(InternetAddress target, int targetPort) {
    final socket = _socket;
    final builder = _announcementBuilder;
    if (!_running || socket == null || builder == null) return;
    final now = _clock().toUtc();
    final key = target.address;
    final lastReply = _lastSolicitReplyByIp[key];
    if (lastReply != null && now.difference(lastReply) < solicitReplyCooldown) {
      return;
    }
    if (_lastSolicitReplyByIp.length >= 128 &&
        !_lastSolicitReplyByIp.containsKey(key)) {
      _lastSolicitReplyByIp.remove(_lastSolicitReplyByIp.keys.first);
    }
    _lastSolicitReplyByIp[key] = now;
    final announcement = builder();
    if (announcement.httpPort <= 0) return;
    try {
      socket.send(
        utf8.encode(jsonEncode(announcement.toJson())),
        target,
        targetPort,
      );
    } on Object {
      // Ignore transient unicast reply failures.
    }
  }

  void pruneStalePeers() {
    if (_lastSeenByDevice.isEmpty) return;
    final cutoff = _clock().toUtc().subtract(staleTimeout);
    final stale = <String>{};
    for (final entry in _lastSeenByDevice.entries) {
      if (entry.value.isBefore(cutoff)) stale.add(entry.key);
    }
    if (stale.isEmpty) return;
    stale.forEach(_lastSeenByDevice.remove);
    _onPeersStale?.call(stale);
  }

  Future<void> stop() async {
    _running = false;
    _rebindTimer?.cancel();
    _rebindTimer = null;
    _timer?.cancel();
    _timer = null;
    await _subscription?.cancel();
    _subscription = null;
    try {
      _socket?.leaveMulticast(InternetAddress(multicastAddress));
    } on Object {
      // Ignore if multicast was not joined.
    }
    _socket?.close();
    _socket = null;
    _lastSeenByDevice.clear();
    _lastSolicitReplyByIp.clear();
    _subnetBroadcasts.clear();
  }

  void _handleEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final socket = _socket;
    if (socket == null) return;
    while (true) {
      final datagram = socket.receive();
      if (datagram == null) break;
      _handleDatagram(datagram);
    }
  }

  void _handleDatagram(Datagram datagram) {
    if (datagram.data.length > 4096) return;
    try {
      final decoded = jsonDecode(utf8.decode(datagram.data));
      if (decoded is! Map) return;
      final map = decoded.cast<String, Object?>();
      if (map['protocolVersion'] != 2) return;
      final localId = _announcementBuilder?.call().deviceId;
      if (map['kind'] == 'solicit') {
        final fromId = map['deviceId'];
        if (fromId is String && fromId.isNotEmpty && fromId != localId) {
          _replyUnicast(datagram.address, datagram.port);
        }
        return;
      }
      final deviceId = map['deviceId'];
      final name = map['name'];
      final httpPort = map['httpPort'];
      if (deviceId is! String ||
          deviceId.isEmpty ||
          name is! String ||
          name.isEmpty ||
          httpPort is! num) {
        return;
      }
      final portInt = httpPort.toInt();
      if (portInt < 1 || portInt > 65535) return;
      if (isLinkLocalIpv4(datagram.address) ||
          datagram.address.address == '0.0.0.0') {
        return;
      }
      if (deviceId == localId) return;
      final sourceIp = datagram.address.address;
      final hosts = <String>[sourceIp];
      final rawHosts = map['hosts'];
      if (rawHosts is List) {
        for (final entry in rawHosts) {
          if (entry is! String) continue;
          final trimmed = entry.trim();
          if (trimmed.isEmpty ||
              trimmed == '0.0.0.0' ||
              trimmed.startsWith('169.254.') ||
              hosts.contains(trimmed)) {
            continue;
          }
          hosts.add(trimmed);
          if (hosts.length >= 8) break;
        }
      }
      final now = _clock().toUtc();
      _lastSeenByDevice[deviceId] = now;
      _onPeerSeen?.call(
        LanPeer(
          deviceId: deviceId,
          name: name,
          platform: map['platform'] is String
              ? map['platform'] as String
              : 'unknown',
          host: sourceIp,
          hosts: List.unmodifiable(hosts),
          httpPort: portInt,
          paired: false,
          receiveEnabled: map['receiveEnabled'] != false,
          rotationCapable: map['rotationCapable'] == true,
          online: true,
          lastSeenUtc: now,
        ),
      );
    } on Object {
      // Ignore malformed UDP packets on the LAN.
    }
  }
}
