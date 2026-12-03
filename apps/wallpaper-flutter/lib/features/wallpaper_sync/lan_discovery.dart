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

bool isVirtualLanInterfaceName(String name) {
  final lower = name.toLowerCase();
  for (final marker in _virtualInterfaceMarkers) {
    if (lower.contains(marker)) return true;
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
      } else {
        fallbackOther.add(entry);
      }
    }
  }
  if (physicalPrivate.isNotEmpty || physicalOther.isNotEmpty) {
    return [...physicalPrivate, ...physicalOther];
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
    this.hosts = const [],
    this.protocolVersion = 2,
  });

  final String deviceId;
  final String name;
  final String platform;
  final int httpPort;
  final bool receiveEnabled;
  final List<String> hosts;
  final int protocolVersion;

  Map<String, Object?> toJson() => {
    'protocolVersion': protocolVersion,
    'deviceId': deviceId,
    'name': name,
    'platform': platform,
    'httpPort': httpPort,
    'receiveEnabled': receiveEnabled,
    if (hosts.isNotEmpty) 'hosts': hosts,
  };
}

class LanDiscoveryService {
  LanDiscoveryService({
    this.multicastAddress = defaultLanMulticastAddress,
    this.port = defaultLanDiscoveryPort,
    this.announceInterval = const Duration(seconds: 10),
    this.staleTimeout = const Duration(seconds: 35),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final String multicastAddress;
  final int port;
  final Duration announceInterval;
  final Duration staleTimeout;
  final DateTime Function() _clock;

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _subscription;
  Timer? _timer;
  LanDiscoveryAnnouncement Function()? _announcementBuilder;
  void Function(LanPeer discovered)? _onPeerSeen;
  void Function(Set<String> offlineDeviceIds)? _onPeersStale;
  final Map<String, DateTime> _lastSeenByDevice = {};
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

    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
        reusePort: false,
      );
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
      _subscription = socket.listen(_handleEvent, onError: (_) {});
      announceNow();
      var ticks = 0;
      _timer = Timer.periodic(announceInterval, (_) {
        ticks++;
        if (ticks % 6 == 0) {
          unawaited(_refreshMulticastInterfaces());
        }
        announceNow();
        pruneStalePeers();
      });
      return true;
    } on Object {
      // Gracefully degrade when UDP sockets are unavailable/sandboxed.
      _socket?.close();
      _socket = null;
      _timer = Timer.periodic(announceInterval, (_) => pruneStalePeers());
      return false;
    }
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
      final localId = _announcementBuilder?.call().deviceId;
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
          online: true,
          lastSeenUtc: now,
        ),
      );
    } on Object {
      // Ignore malformed UDP packets on the LAN.
    }
  }
}
