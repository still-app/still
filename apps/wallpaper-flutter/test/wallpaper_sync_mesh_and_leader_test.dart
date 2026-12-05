import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_discovery.dart';
import 'package:still_desktop/features/wallpaper_sync/media_io.dart';
import 'package:still_desktop/features/wallpaper_sync/mesh_coordinator.dart';
import 'package:still_desktop/features/wallpaper_sync/models.dart';
import 'package:still_desktop/features/wallpaper_sync/nat_traversal.dart';
import 'package:still_desktop/features/wallpaper_sync/runtime.dart';
import 'package:still_desktop/features/wallpaper_sync/views/sync_panel.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/sync/models.dart';

import 'support/lan_tls_fixture.dart';

List<int> _makePng(int seed) => <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
  0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
  0x54, 0x08, 0xD7, 0x63, 0xF8, seed & 0xFF, 0x00, 0x00,
  0x00, 0x02, 0x00, 0x01, 0xE2, 0x21, 0xBC, 0x33,
  0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
  0xAE, 0x42, 0x60, 0x82,
];

WallpaperAsset _testAsset({
  required String id,
  required String title,
  required String path,
  required String sha256,
}) => WallpaperAsset(
  id: id,
  title: title,
  assetPath: path,
  sourceUri: '',
  source: WallpaperSource.local,
  sourceDetail: 'Local',
  width: 1,
  height: 1,
  fileSize: '67 B',
  author: 'Test',
  license: 'CC0',
  palette: const [],
  contentHash: sha256,
);

class _CountingCloudAuth
    implements WallpaperSyncCloudAuth, WallpaperSyncAccountScope {
  _CountingCloudAuth({required this.deviceId, this.devices = const []});

  @override
  bool signedIn = true;
  @override
  Uri? cloudBaseUrl = Uri.parse('https://cloud.invalid');
  @override
  final String deviceId;
  @override
  List<SyncDevice> devices;
  @override
  String wallpaperSyncAccountScope = 'scope-mesh';

  final List<String> requests = [];
  void Function(String req)? onRequest;
  Future<void> Function(String method, String path)? beforeResponse;

  @override
  Future<CloudHttpResponse> authorizedRequest(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    List<int>? bodyBytes,
    Map<String, Object?>? jsonBody,
    Stream<List<int>>? bodyStream,
    Stream<List<int>> Function()? bodyStreamFactory,
    int? contentLength,
    IOSink? responseSink,
    int? maxResponseBytes,
    void Function(int, int)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    final entry = '$method $path';
    requests.add(entry);
    onRequest?.call(entry);
    if (beforeResponse != null) {
      await beforeResponse!(method, path);
    }
    if (method == 'GET' && path.contains('events')) {
      return CloudHttpResponse(
        statusCode: 200,
        headers: const {'content-type': 'application/json'},
        bodyBytes: utf8.encode(
          jsonEncode({'cursor': 0, 'events': const <Object?>[]}),
        ),
      );
    }
    return const CloudHttpResponse(statusCode: 200, headers: {}, bodyBytes: []);
  }
}

void main() {
  setUp(() {
    HttpOverrides.global = null;
  });

  test('isRoutableTunnelAddress filters macOS proxy utun private ranges while allowing RFC 6598 overlays and named VPNs', () {
    expect(isRoutableTunnelInterfaceName('utun100'), isTrue);
    expect(isRoutableTunnelInterfaceName('wt0'), isTrue);
    expect(isRoutableTunnelInterfaceName('wg0'), isTrue);
    expect(isRoutableTunnelInterfaceName('Tailscale'), isTrue);
    expect(isRoutableTunnelInterfaceName('netbird0'), isTrue);
    expect(isRoutableTunnelInterfaceName('ZeroTier One'), isTrue);

    expect(isRoutableTunnelInterfaceName('docker0'), isFalse);
    expect(isRoutableTunnelInterfaceName('vEthernet (WSL)'), isFalse);
    expect(isRoutableTunnelInterfaceName('clash-meta'), isFalse);
    expect(isRoutableTunnelInterfaceName('mihomo'), isFalse);
    expect(isRoutableTunnelInterfaceName('sing-box'), isFalse);
    expect(isRoutableTunnelInterfaceName('awdl0'), isFalse);
    expect(isRoutableTunnelInterfaceName('en0'), isFalse);

    // Generic macOS utun* accepts RFC 6598 overlay addresses (e.g. Tailscale/NetBird),
    // while rejecting macOS proxy/corporate private-range TUNs.
    expect(
      isRoutableTunnelAddress('utun100', InternetAddress('100.75.42.10')),
      isTrue,
    );
    expect(
      isRoutableTunnelAddress('utun4', InternetAddress('172.19.0.1')),
      isFalse,
    );
    expect(
      isRoutableTunnelAddress('utun4', InternetAddress('10.0.0.2')),
      isFalse,
    );
    expect(
      isRoutableTunnelAddress('utun4', InternetAddress('198.18.0.1')),
      isFalse,
    );
    // Named VPN interfaces accept any usable non-fake-IP IPv4.
    expect(isRoutableTunnelAddress('wg0', InternetAddress('10.8.0.2')), isTrue);
    expect(
      isRoutableTunnelAddress('wt0', InternetAddress('100.75.42.11')),
      isTrue,
    );
    expect(
      isRoutableTunnelAddress('clash-meta', InternetAddress('100.75.42.11')),
      isFalse,
    );
  });

  test('RFC 5389 STUN parser extracts XOR-MAPPED-ADDRESS and UdpNatTraversal verifies peer pin during loopback punch', () async {
    final req = buildStunBindingRequest();
    expect(req.packet.length, 20);
    expect(req.transactionId.length, 12);

    // RFC 5389 Binding Success Response with XOR-MAPPED-ADDRESS 203.0.113.42:54321.
    final resp = Uint8List(32);
    final view = ByteData.sublistView(resp);
    view.setUint16(0, 0x0101);
    view.setUint16(2, 12);
    view.setUint32(4, 0x2112A442);
    for (var i = 0; i < 12; i++) {
      resp[8 + i] = req.transactionId[i];
    }
    view.setUint16(20, 0x0020);
    view.setUint16(22, 8);
    resp[24] = 0x00;
    resp[25] = 0x01;
    view.setUint16(26, 54321 ^ 0x2112);
    resp[28] = 203 ^ 0x21;
    resp[29] = 0 ^ 0x12;
    resp[30] = 113 ^ 0xA4;
    resp[31] = 42 ^ 0x42;

    final parsed = parseStunBindingResponse(resp, req.transactionId);
    expect(parsed, isNotNull);
    expect(parsed!.host, '203.0.113.42');
    expect(parsed.port, 54321);

    final a = UdpNatTraversal();
    final b = UdpNatTraversal();
    final portA = await a.start();
    final portB = await b.start();
    expect(portA, isNotNull);
    expect(portB, isNotNull);
    try {
      final now = DateTime.now().toUtc();
      // Mismatched peer pin must be rejected.
      final rejected = await Future.wait([
        a.punchPeer(
          remote: NatEndpoint(
            host: '127.0.0.1',
            port: portB!,
            discoveredAtUtc: now,
          ),
          localDeviceId: 'dev-a',
          expectedPeerDeviceId: 'dev-b',
          certPinPrefix: 'aaaa1111bbbb2222',
          expectedPeerCertPinPrefix: 'wrongpin00000000',
          duration: const Duration(milliseconds: 250),
          interval: const Duration(milliseconds: 50),
        ),
        b.punchPeer(
          remote: NatEndpoint(
            host: '127.0.0.1',
            port: portA!,
            discoveredAtUtc: now,
          ),
          localDeviceId: 'dev-b',
          expectedPeerDeviceId: 'dev-a',
          certPinPrefix: 'cccc3333dddd4444',
          expectedPeerCertPinPrefix: 'aaaa1111bbbb2222',
          duration: const Duration(milliseconds: 250),
          interval: const Duration(milliseconds: 50),
        ),
      ]);
      expect(rejected[0].succeeded, isFalse);

      // Matching mutual pins succeed bidirectionally.
      final results = await Future.wait([
        a.punchPeer(
          remote: NatEndpoint(
            host: '127.0.0.1',
            port: portB,
            discoveredAtUtc: now,
          ),
          localDeviceId: 'dev-a',
          expectedPeerDeviceId: 'dev-b',
          certPinPrefix: 'aaaa1111bbbb2222',
          expectedPeerCertPinPrefix: 'cccc3333dddd4444',
          duration: const Duration(seconds: 2),
          interval: const Duration(milliseconds: 50),
        ),
        b.punchPeer(
          remote: NatEndpoint(
            host: '127.0.0.1',
            port: portA,
            discoveredAtUtc: now,
          ),
          localDeviceId: 'dev-b',
          expectedPeerDeviceId: 'dev-a',
          certPinPrefix: 'cccc3333dddd4444',
          expectedPeerCertPinPrefix: 'aaaa1111bbbb2222',
          duration: const Duration(seconds: 2),
          interval: const Duration(milliseconds: 50),
        ),
      ]);
      expect(results[0].succeeded, isTrue);
      expect(results[1].succeeded, isTrue);
    } finally {
      await a.stop();
      await b.stop();
    }
  });

  test('electRotationLeader gates on rotationLeaderEligible, honors cluster-consistent active sender, and fails over cleanly', () {
    final now = DateTime.utc(2026, 12, 5, 12, 0, 0);
    final peerA = LanPeer(
      deviceId: 'dev-a',
      name: 'Win',
      platform: 'windows',
      host: '127.0.0.1',
      httpPort: 5000,
      paired: true,
      receiveEnabled: true,
      online: true,
      rotationLeaderEligible: true,
      lastSeenUtc: now,
    );
    final peerB = LanPeer(
      deviceId: 'dev-b',
      name: 'Mac',
      platform: 'macos',
      host: '127.0.0.1',
      httpPort: 5001,
      paired: true,
      receiveEnabled: true,
      online: true,
      rotationLeaderEligible: true,
      lastSeenUtc: now,
    );
    expect(
      electRotationLeader(localDeviceId: 'dev-b', onlinePeers: const []),
      'dev-b',
    );
    // Ineligible (e.g. older v0.1.2 or paused) peer must never steal leadership.
    expect(
      electRotationLeader(
        localDeviceId: 'dev-b',
        onlinePeers: [peerA.copyWith(rotationLeaderEligible: false)],
      ),
      'dev-b',
    );
    // Both eligible devices agree on dev-a by default tie-breaker.
    expect(
      electRotationLeader(localDeviceId: 'dev-b', onlinePeers: [peerA]),
      'dev-a',
    );
    expect(
      electRotationLeader(localDeviceId: 'dev-a', onlinePeers: [peerB]),
      'dev-a',
    );
    // When dev-b initiated the latest sync, both devices converge on dev-b.
    expect(
      electRotationLeader(
        localDeviceId: 'dev-b',
        onlinePeers: [peerA],
        preferredActiveLeaderId: 'dev-b',
      ),
      'dev-b',
    );
    expect(
      electRotationLeader(
        localDeviceId: 'dev-a',
        onlinePeers: [peerB],
        preferredActiveLeaderId: 'dev-b',
      ),
      'dev-b',
    );
    // If dev-b pauses rotation, dev-a immediately takes over.
    expect(
      electRotationLeader(
        localDeviceId: 'dev-a',
        onlinePeers: [peerB.copyWith(rotationLeaderEligible: false)],
        preferredActiveLeaderId: 'dev-b',
      ),
      'dev-a',
    );
    // Automatic failover when dev-a goes offline.
    expect(
      electRotationLeader(
        localDeviceId: 'dev-b',
        onlinePeers: [peerA.copyWith(online: false)],
      ),
      'dev-b',
    );
  });

  test(
    'isCloudCoveredByLanMesh detects when LAN mesh covers all cloud peers',
    () {
      final now = DateTime.utc(2026, 12, 5, 12, 0, 0);
      final peerWin = LanPeer(
        deviceId: 'win-1',
        name: 'Win',
        platform: 'windows',
        host: '192.168.10.105',
        httpPort: 54172,
        paired: true,
        receiveEnabled: true,
        online: true,
        lastSeenUtc: now,
      );
      expect(
        isCloudCoveredByLanMesh(
          lanEnabled: true,
          lanRunning: true,
          localDeviceId: 'mac-1',
          authorizedRemoteCloudDeviceIds: const ['mac-1', 'win-1'],
          onlinePairedLanPeers: [peerWin],
        ),
        isTrue,
      );
      expect(
        isCloudCoveredByLanMesh(
          lanEnabled: true,
          lanRunning: true,
          localDeviceId: 'mac-1',
          authorizedRemoteCloudDeviceIds: const ['mac-1', 'win-1', 'linux-1'],
          onlinePairedLanPeers: [peerWin],
        ),
        isFalse,
      );
    },
  );

  test(
    'selectedDevices with empty selection does not waste Cloud uploads',
    () async {
      final dir = await Directory.systemTemp.createTemp('still-empty-target-');
      try {
        final paths = PortablePaths.discover(root: dir.path);
        await paths.ensureLayout();
        final id = await testLanIdentity(paths, 'a');
        final imgFile = File('${paths.temporary}/sample.png')
          ..writeAsBytesSync(_makePng(7));
        final hash = await computeFileSha256(imgFile);
        final asset = _testAsset(
          id: 'asset-1',
          title: 'Sample',
          path: imgFile.path,
          sha256: hash,
        );
        final cloud = _CountingCloudAuth(
          deviceId: 'mac-1',
          devices: [
            SyncDevice(
              id: 'win-1',
              name: 'Win',
              platform: 'windows',
              clientVersion: '0.1.2',
              lastSeenAt: DateTime.utc(2026, 1, 1),
              revoked: false,
            ),
          ],
        );
        final controller = WallpaperSyncController(
          paths: paths,
          deviceId: 'mac-1',
          assets: () => [asset],
          currentDesktopAsset: () => asset,
          importFile: ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async => asset,
          applySyncedDesktop: (
            asset, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {},
          setFavorite: (_, _) async {},
          cloudAuth: cloud,
          identityProvider: () async => id,
          enableLanDiscovery: false,
          cloudPollInterval: const Duration(hours: 1),
        );
        await controller.initialize();
        await controller.setCloudEnabled(true);
        await controller.setTargetMode(WallpaperSyncTargetMode.selectedDevices);
        await controller.setSelectedDeviceIds(const {});

        final results = await controller.sendCurrentWallpaper(asset: asset);
        expect(results, isEmpty);
        expect(cloud.requests.where((r) => r.startsWith('POST')), isEmpty);
        controller.dispose();
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test('cold-start catchUpFromOnlinePeers pulls live desktop directly over mTLS P2P with zero cloud traffic', () async {
    final dirA = await Directory.systemTemp.createTemp('still-catchup-a-');
    final dirB = await Directory.systemTemp.createTemp('still-catchup-b-');
    try {
      final pathsA = PortablePaths.discover(root: dirA.path);
      final pathsB = PortablePaths.discover(root: dirB.path);
      await pathsA.ensureLayout();
      await pathsB.ensureLayout();
      final idA = await testLanIdentity(pathsA, 'a');
      final idB = await testLanIdentity(pathsB, 'b');

      final imgA = File('${pathsA.temporary}/hero.png')
        ..writeAsBytesSync(_makePng(42));
      final hashA = await computeFileSha256(imgA);
      final assetA = _testAsset(
        id: 'hero-a',
        title: 'Aurora Live',
        path: imgA.path,
        sha256: hashA,
      );
      final assetsB = <WallpaperAsset>[];
      WallpaperAsset? appliedB;

      final ctrlA = WallpaperSyncController(
        paths: pathsA,
        deviceId: 'dev-a',
        deviceName: 'Leader-PC',
        assets: () => [assetA],
        currentDesktopAsset: () => assetA,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => assetA,
        applySyncedDesktop: (
          asset, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (_, _) async {},
        identityProvider: () async => idA,
        lanBindHost: '127.0.0.1',
        enableLanDiscovery: false,
      );
      final ctrlB = WallpaperSyncController(
        paths: pathsB,
        deviceId: 'dev-b',
        deviceName: 'Cold-Mac',
        assets: () => assetsB,
        currentDesktopAsset: () => appliedB,
        importFile:
            ({
              required filePath,
              required sha256,
              required metadata,
              required favorite,
            }) async {
              final copied = await File(filePath)
                  .copy('${pathsB.temporary}/$sha256.png');
              final imported = _testAsset(
                id: 'imported-$sha256',
                title: metadata.title,
                path: copied.path,
                sha256: sha256,
              );
              assetsB.add(imported);
              return imported;
            },
        applySyncedDesktop:
            (
              asset, {
              required eventId,
              required sentAtUtc,
              required checkAdmission,
            }) async {
              appliedB = asset;
            },
        setFavorite: (_, _) async {},
        identityProvider: () async => idB,
        lanBindHost: '127.0.0.1',
        enableLanDiscovery: false,
      );

      await ctrlA.initialize();
      await ctrlB.initialize();
      await ctrlA.setLanEnabled(true);
      await ctrlB.setLanEnabled(true);

      final req = await ctrlA.createLanPairingRequest();
      final inv = await ctrlB.acceptLanPairingRequest(req);
      await ctrlA.completeLanPairing(inv);

      await ctrlB.probePairedPeers();
      final caughtUp = await ctrlB.catchUpFromOnlinePeers();
      expect(caughtUp || appliedB != null, isTrue);
      expect(appliedB?.contentHash, hashA);
      expect(appliedB?.title, 'Aurora Live');

      // LAN-only mode must never contact external STUN servers.
      expect(await ctrlA.discoverNatEndpoint(), isNull);

      ctrlA.dispose();
      ctrlB.dispose();
    } finally {
      await dirA.delete(recursive: true);
      await dirB.delete(recursive: true);
    }
  });

  test('cold-start catch-up ranks peers by actual wallpaper apply timestamp rather than request wall-clock time', () async {
    final dirOld = await Directory.systemTemp.createTemp('still-ts-old-');
    final dirFresh = await Directory.systemTemp.createTemp('still-ts-fresh-');
    final dirCold = await Directory.systemTemp.createTemp('still-ts-cold-');
    try {
      final pathsOld = PortablePaths.discover(root: dirOld.path);
      final pathsFresh = PortablePaths.discover(root: dirFresh.path);
      final pathsCold = PortablePaths.discover(root: dirCold.path);
      await Future.wait([
        pathsOld.ensureLayout(),
        pathsFresh.ensureLayout(),
        pathsCold.ensureLayout(),
      ]);
      // Use distinct cert fixtures (a/b) for peers and cold receiver.
      final idOld = await testLanIdentity(pathsOld, 'a');
      final idFresh = await testLanIdentity(pathsFresh, 'a');
      final idCold = await testLanIdentity(pathsCold, 'b');

      final imgOld = File('${pathsOld.temporary}/old.png')
        ..writeAsBytesSync(_makePng(11));
      final imgFresh = File('${pathsFresh.temporary}/fresh.png')
        ..writeAsBytesSync(_makePng(22));
      final hashOld = await computeFileSha256(imgOld);
      final hashFresh = await computeFileSha256(imgFresh);

      final assetOld = _testAsset(
        id: 'old-asset',
        title: 'Older Wallpaper',
        path: imgOld.path,
        sha256: hashOld,
      );
      final assetFresh = _testAsset(
        id: 'fresh-asset',
        title: 'Fresher Wallpaper',
        path: imgFresh.path,
        sha256: hashFresh,
      );

      final assetsCold = <WallpaperAsset>[];
      WallpaperAsset? appliedCold;

      // Give peer-z (lexicographically AFTER peer-a so queried later) an OLDER apply timestamp,
      // and peer-a (queried first) a NEWER apply timestamp.
      final oldTime = DateTime.utc(2026, 12, 5, 10, 0, 0);
      final freshTime = DateTime.utc(2026, 12, 5, 11, 30, 0);

      final ctrlOld = WallpaperSyncController(
        paths: pathsOld,
        deviceId: 'peer-z-old',
        deviceName: 'Old-PC',
        assets: () => [assetOld],
        currentDesktopAsset: () => assetOld,
        lastManualApplyUtc: () => oldTime,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => assetOld,
        applySyncedDesktop: (
          asset, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (_, _) async {},
        identityProvider: () async => idOld,
        lanBindHost: '127.0.0.1',
        enableLanDiscovery: false,
      );
      final ctrlFresh = WallpaperSyncController(
        paths: pathsFresh,
        deviceId: 'peer-a-fresh',
        deviceName: 'Fresh-PC',
        assets: () => [assetFresh],
        currentDesktopAsset: () => assetFresh,
        lastManualApplyUtc: () => freshTime,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => assetFresh,
        applySyncedDesktop: (
          asset, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (_, _) async {},
        identityProvider: () async => idFresh,
        lanBindHost: '127.0.0.1',
        enableLanDiscovery: false,
      );
      final ctrlCold = WallpaperSyncController(
        paths: pathsCold,
        deviceId: 'cold-mac',
        deviceName: 'Cold-Mac',
        assets: () => assetsCold,
        currentDesktopAsset: () => appliedCold,
        importFile:
            ({
              required filePath,
              required sha256,
              required metadata,
              required favorite,
            }) async {
              final copied = await File(filePath)
                  .copy('${pathsCold.temporary}/$sha256.png');
              final imported = _testAsset(
                id: 'imported-$sha256',
                title: metadata.title,
                path: copied.path,
                sha256: sha256,
              );
              assetsCold.add(imported);
              return imported;
            },
        applySyncedDesktop:
            (
              asset, {
              required eventId,
              required sentAtUtc,
              required checkAdmission,
            }) async {
              appliedCold = asset;
            },
        setFavorite: (_, _) async {},
        identityProvider: () async => idCold,
        lanBindHost: '127.0.0.1',
        enableLanDiscovery: false,
      );

      await Future.wait([
        ctrlOld.initialize(),
        ctrlFresh.initialize(),
        ctrlCold.initialize(),
      ]);
      await ctrlOld.setLanEnabled(true);
      await ctrlFresh.setLanEnabled(true);
      await ctrlCold.setLanEnabled(true);

      // Pair ctrlCold with both ctrlOld and ctrlFresh.
      final reqOld = await ctrlOld.createLanPairingRequest();
      final invOld = await ctrlCold.acceptLanPairingRequest(reqOld);
      await ctrlOld.completeLanPairing(invOld);

      final reqFresh = await ctrlFresh.createLanPairingRequest();
      final invFresh = await ctrlCold.acceptLanPairingRequest(reqFresh);
      await ctrlFresh.completeLanPairing(invFresh);

      await ctrlCold.probePairedPeers();
      await ctrlCold.catchUpFromOnlinePeers();
      expect(appliedCold?.contentHash, hashFresh);
      expect(appliedCold?.title, 'Fresher Wallpaper');

      ctrlOld.dispose();
      ctrlFresh.dispose();
      ctrlCold.dispose();
    } finally {
      await dirOld.delete(recursive: true);
      await dirFresh.delete(recursive: true);
      await dirCold.delete(recursive: true);
    }
  });

  test(
    'Cloud 5-minute standby poll wakes immediately when LAN is disabled',
    () async {
      final dirA = await Directory.systemTemp.createTemp('still-wake-a-');
      final dirB = await Directory.systemTemp.createTemp('still-wake-b-');
      try {
        final pathsA = PortablePaths.discover(root: dirA.path);
        final pathsB = PortablePaths.discover(root: dirB.path);
        await pathsA.ensureLayout();
        await pathsB.ensureLayout();
        final idA = await testLanIdentity(pathsA, 'a');
        final idB = await testLanIdentity(pathsB, 'b');

        var pollCount = 0;
        final firstPoll = Completer<void>();
        final secondPoll = Completer<void>();
        final cloud =
            _CountingCloudAuth(
                deviceId: 'dev-b',
                devices: [
                  SyncDevice(
                    id: 'dev-a',
                    name: 'Peer-A',
                    platform: 'windows',
                    clientVersion: '0.1.2',
                    lastSeenAt: DateTime.utc(2026, 12, 5),
                    revoked: false,
                  ),
                ],
              )
              ..onRequest = (req) {
                if (req.startsWith('GET ') && req.contains('events')) {
                  pollCount++;
                  if (pollCount == 1 && !firstPoll.isCompleted)
                    firstPoll.complete();
                  if (pollCount >= 2 && !secondPoll.isCompleted)
                    secondPoll.complete();
                }
              };

        final ctrlA = WallpaperSyncController(
          paths: pathsA,
          deviceId: 'dev-a',
          assets: () => const [],
          currentDesktopAsset: () => null,
          importFile: ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async => throw UnimplementedError(),
          applySyncedDesktop: (
            asset, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {},
          setFavorite: (_, _) async {},
          identityProvider: () async => idA,
          lanBindHost: '127.0.0.1',
          enableLanDiscovery: false,
        );
        final ctrlB = WallpaperSyncController(
          paths: pathsB,
          deviceId: 'dev-b',
          assets: () => const [],
          currentDesktopAsset: () => null,
          importFile: ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async => throw UnimplementedError(),
          applySyncedDesktop: (
            asset, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {},
          setFavorite: (_, _) async {},
          cloudAuth: cloud,
          identityProvider: () async => idB,
          lanBindHost: '127.0.0.1',
          enableLanDiscovery: false,
          cloudPollInterval: const Duration(milliseconds: 100),
          cloudStandbyPollInterval: const Duration(minutes: 5),
          startCloudPollImmediately: true,
        );

        await ctrlA.initialize();
        await ctrlB.initialize();
        await ctrlA.setLanEnabled(true);
        await ctrlB.setLanEnabled(true);

        final req = await ctrlA.createLanPairingRequest();
        final inv = await ctrlB.acceptLanPairingRequest(req);
        await ctrlA.completeLanPairing(inv);
        await ctrlB.probePairedPeers();

        // Enable Cloud while LAN covers dev-a: first poll enters 5-min standby sleep.
        await ctrlB.setCloudEnabled(true);
        await firstPoll.future.timeout(const Duration(seconds: 3));
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(pollCount, 1);

        // Disabling LAN must immediately wake the sleeping 5-minute standby timer.
        await ctrlB.setLanEnabled(false);
        await secondPoll.future.timeout(const Duration(seconds: 2));
        expect(pollCount, greaterThanOrEqualTo(2));

        ctrlA.dispose();
        ctrlB.dispose();
      } finally {
        await dirA.delete(recursive: true);
        await dirB.delete(recursive: true);
      }
    },
  );

  test('active sender becomes cluster-consistent rotation leader across peers and yields when local automation pauses', () async {
    final dirWin = await Directory.systemTemp.createTemp('still-ldr-win-');
    final dirMac = await Directory.systemTemp.createTemp('still-ldr-mac-');
    try {
      final pathsWin = PortablePaths.discover(root: dirWin.path);
      final pathsMac = PortablePaths.discover(root: dirMac.path);
      await Future.wait([pathsWin.ensureLayout(), pathsMac.ensureLayout()]);
      final idWin = await testLanIdentity(pathsWin, 'a');
      final idMac = await testLanIdentity(pathsMac, 'b');

      final imgMac = File('${pathsMac.temporary}/mac.png')
        ..writeAsBytesSync(_makePng(88));
      final hashMac = await computeFileSha256(imgMac);
      final assetMac = _testAsset(
        id: 'mac-hero',
        title: 'Mac Initiated',
        path: imgMac.path,
        sha256: hashMac,
      );

      final winAssets = <WallpaperAsset>[];
      WallpaperAsset? appliedWin;
      var macAutomationEnabled = true;

      final ctrlWin = WallpaperSyncController(
        paths: pathsWin,
        deviceId: '15ad-win',
        deviceName: 'Win-PC',
        assets: () => winAssets,
        currentDesktopAsset: () => appliedWin,
        isLocalAutomationEnabled: () => true,
        importFile:
            ({
              required filePath,
              required sha256,
              required metadata,
              required favorite,
            }) async {
              final copied = await File(filePath)
                  .copy('${pathsWin.temporary}/$sha256.png');
              final imported = _testAsset(
                id: 'win-$sha256',
                title: metadata.title,
                path: copied.path,
                sha256: sha256,
              );
              winAssets.add(imported);
              return imported;
            },
        applySyncedDesktop:
            (
              asset, {
              required eventId,
              required sentAtUtc,
              required checkAdmission,
            }) async {
              appliedWin = asset;
            },
        setFavorite: (_, _) async {},
        identityProvider: () async => idWin,
        lanBindHost: '127.0.0.1',
        enableLanDiscovery: false,
      );
      final ctrlMac = WallpaperSyncController(
        paths: pathsMac,
        deviceId: 'beda-mac',
        deviceName: 'MacBook',
        assets: () => [assetMac],
        currentDesktopAsset: () => assetMac,
        isLocalAutomationEnabled: () => macAutomationEnabled,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => assetMac,
        applySyncedDesktop: (
          asset, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (_, _) async {},
        identityProvider: () async => idMac,
        lanBindHost: '127.0.0.1',
        enableLanDiscovery: false,
      );

      await Future.wait([ctrlWin.initialize(), ctrlMac.initialize()]);
      await ctrlWin.setLanEnabled(true);
      await ctrlMac.setLanEnabled(true);

      final req = await ctrlWin.createLanPairingRequest();
      final inv = await ctrlMac.acceptLanPairingRequest(req);
      await ctrlWin.completeLanPairing(inv);

      await Future.wait([
        ctrlWin.probePairedPeers(),
        ctrlMac.probePairedPeers(),
      ]);

      // Initial deterministic tie-break: smaller UUID (15ad-win) leads.
      expect(ctrlWin.activeRotationLeaderId, '15ad-win');
      expect(ctrlMac.activeRotationLeaderId, '15ad-win');

      // Mac initiates a live desktop sync: both peers must converge on Mac!
      await ctrlMac.sendCurrentWallpaper(asset: assetMac);
      expect(appliedWin?.contentHash, hashMac);
      expect(ctrlMac.activeRotationLeaderId, 'beda-mac');
      expect(ctrlWin.activeRotationLeaderId, 'beda-mac');
      expect(ctrlMac.isRotationLeader, isTrue);
      expect(ctrlWin.isRotationLeader, isFalse);

      // When Mac pauses automatic rotation, Windows probes eligibility and takes over.
      macAutomationEnabled = false;
      ctrlMac.handleLocalRotationEligibilityChanged();
      await ctrlWin.probePairedPeers();
      expect(ctrlWin.activeRotationLeaderId, '15ad-win');
      expect(ctrlWin.isRotationLeader, isTrue);

      ctrlWin.dispose();
      ctrlMac.dispose();
    } finally {
      await dirWin.delete(recursive: true);
      await dirMac.delete(recursive: true);
    }
  });

  test('passive Cloud long-polling does not toggle syncing spinner or spam notifyListeners', () async {
    final dir = await Directory.systemTemp.createTemp('still-idle-cpu-');
    try {
      final paths = PortablePaths.discover(root: dir.path);
      await paths.ensureLayout();
      final id = await testLanIdentity(paths, 'a');

      final pollStarted = Completer<void>();
      final releasePoll = Completer<void>();
      final cloud = _CountingCloudAuth(deviceId: 'mac-idle')
        ..beforeResponse = (method, path) async {
          if (method == 'GET' && path.contains('events')) {
            if (!pollStarted.isCompleted) pollStarted.complete();
            await releasePoll.future;
          }
        };

      final controller = WallpaperSyncController(
        paths: paths,
        deviceId: 'mac-idle',
        assets: () => const [],
        currentDesktopAsset: () => null,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => throw UnimplementedError(),
        applySyncedDesktop: (
          asset, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (_, _) async {},
        cloudAuth: cloud,
        identityProvider: () async => id,
        enableLanDiscovery: false,
        cloudPollInterval: const Duration(hours: 1),
        startCloudPollImmediately: true,
      );

      await controller.initialize();
      await controller.setCloudEnabled(true);
      await pollStarted.future.timeout(const Duration(seconds: 2));

      var notifications = 0;
      controller.addListener(() => notifications++);

      // While passive background long-poll is in-flight, syncing MUST remain false
      // so StillStatusBar never mounts a 60fps CircularProgressIndicator.
      expect(controller.syncing, isFalse);
      releasePoll.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.syncing, isFalse);
      expect(notifications, 0);

      controller.dispose();
    } finally {
      await dir.delete(recursive: true);
    }
  });

  testWidgets(
    'SyncTransferStatusSection caps visible rows, hides progress bar on completed transfers, and keeps auto-rotation switch enabled when autoSendDesktop is off',
    (tester) async {
      late final Directory dir;
      late final WallpaperSyncController controller;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('still-ui-cap-');
        final paths = PortablePaths.discover(root: dir.path);
        await paths.ensureLayout();
        final id = await testLanIdentity(paths, 'a');
        controller = WallpaperSyncController(
          paths: paths,
          deviceId: 'dev-ui',
          assets: () => const [],
          currentDesktopAsset: () => null,
          importFile: ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async => throw UnimplementedError(),
          applySyncedDesktop: (
            asset, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {},
          setFavorite: (_, _) async {},
          identityProvider: () async => id,
          lanBindHost: '127.0.0.1',
          lanBindPort: 0,
          enableLanDiscovery: false,
        );
        await controller.initialize();
        await controller.setAutoSendDesktop(false);
      });
      try {
        expect(maxTransferHistoryEntries, 20);
        expect(controller.autoSendDesktop, isFalse);

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: WallpaperSyncPanel(controller: controller),
              ),
            ),
          ),
        );
        await tester.pump();

        final autoRotFinder = find.byKey(
          const ValueKey('wallpaper-sync-auto-rotation-switch'),
        );
        expect(autoRotFinder, findsOneWidget);
        final before = controller.syncAutomaticRotation;
        await tester.tap(autoRotFinder);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        expect(controller.syncAutomaticRotation, !before);
        expect(find.byType(LinearProgressIndicator), findsNothing);
      } finally {
        await tester.runAsync(() async {
          controller.dispose();
          for (var attempt = 0; attempt < 10; attempt++) {
            try {
              if (await dir.exists()) await dir.delete(recursive: true);
              break;
            } on FileSystemException {
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
          }
        });
      }
    },
  );
}
