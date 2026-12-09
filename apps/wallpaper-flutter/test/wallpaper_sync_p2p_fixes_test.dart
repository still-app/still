import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/dispatcher.dart';
import 'package:still_desktop/features/wallpaper_sync/inbound_coordinator.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_discovery.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/media_io.dart';
import 'package:still_desktop/features/wallpaper_sync/models.dart';
import 'package:still_desktop/features/wallpaper_sync/outbound_outbox.dart';
import 'package:still_desktop/features/wallpaper_sync/peer_directory.dart';
import 'package:still_desktop/features/wallpaper_sync/peer_feed_hydrator.dart';
import 'package:still_desktop/features/wallpaper_sync/peer_store.dart';
import 'package:still_desktop/features/wallpaper_sync/receiver.dart';
import 'package:still_desktop/features/wallpaper_sync/task_scope.dart';
import 'package:still_desktop/features/wallpaper_sync/views/sync_panel.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/source_instance.dart';
import 'package:still_desktop/models/sync_uri_sanitizer.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/sync/models.dart';

import 'support/lan_tls_fixture.dart';

List<int> _makePng(int seed) => <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x02,
  0x00,
  0x00,
  0x00,
  0x90,
  0x77,
  0x53,
  0xDE,
  0x00,
  0x00,
  0x00,
  0x0C,
  0x49,
  0x44,
  0x41,
  0x54,
  0x08,
  0xD7,
  0x63,
  0xF8,
  seed & 0xFF,
  0x00,
  0x00,
  0x00,
  0x02,
  0x00,
  0x01,
  0xE2,
  0x21,
  0xBC,
  0x33,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

class _GatedCloudAuth
    implements WallpaperSyncCloudAuth, WallpaperSyncAccountScope {
  _GatedCloudAuth({this.devices = const []});

  @override
  bool signedIn = true;
  @override
  Uri? cloudBaseUrl = Uri.parse('https://unused.invalid');
  @override
  String deviceId = 'local-dev';
  @override
  List<SyncDevice> devices;
  @override
  String wallpaperSyncAccountScope = 'scope-1';

  final pollEntered = Completer<void>();
  final pollRelease = Completer<void>();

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
    if (method == 'GET' && path == '/v1/wallpaper-sync/events') {
      if (!pollEntered.isCompleted) pollEntered.complete();
      await pollRelease.future;
      return CloudHttpResponse(
        statusCode: 200,
        headers: const {},
        bodyBytes: utf8.encode(
          jsonEncode({
            'cursor': 0,
            'hasMore': false,
            'events': const <Object?>[],
          }),
        ),
      );
    }
    return const CloudHttpResponse(statusCode: 200, headers: {}, bodyBytes: []);
  }
}

class _FakeBridge implements CoreBridge {
  final List<Map<String, Object?>> calls = [];

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    calls.add({'operation': operation, ...arguments});
    if (operation == 'sources' &&
        arguments['command'] == 'import_peer_source_assets') {
      final items = arguments['items']! as List;
      return {
        'imported': items.length,
        'reused': 0,
        'failed': const <Object?>[],
        'assetIds': [for (var i = 0; i < items.length; i++) 'imported-$i'],
      };
    }
    return const {};
  }
}

void main() {
  setUp(() {
    HttpOverrides.global = null;
  });

  test(
    '#22 virtual interface markers filter macOS & Windows virtual adapters',
    () {
      expect(isVirtualLanInterfaceName('awdl0'), isTrue);
      expect(isVirtualLanInterfaceName('llw0'), isTrue);
      expect(isVirtualLanInterfaceName('anpi0'), isTrue);
      expect(isVirtualLanInterfaceName('bridge100'), isTrue);
      expect(isVirtualLanInterfaceName('vEthernet (WSL)'), isTrue);
      expect(isVirtualLanInterfaceName('utun4'), isTrue);
      expect(isVirtualLanInterfaceName('Tailscale'), isTrue);
      expect(
        isVirtualLanInterfaceName('VMware Network Adapter VMnet8'),
        isTrue,
      );
      expect(isVirtualLanInterfaceName('VirtualBox Host-Only Network'), isTrue);

      expect(isVirtualLanInterfaceName('en0'), isFalse);
      expect(isVirtualLanInterfaceName('Ethernet'), isFalse);
      expect(isVirtualLanInterfaceName('WLAN'), isFalse);

      expect(
        computeSubnetBroadcastIpv4(InternetAddress('192.168.1.42')),
        '192.168.1.255',
      );
      expect(computeSubnetBroadcastIpv4(InternetAddress('8.8.8.8')), isNull);
    },
  );

  test('#22 isDirectDownloadUri rejects HTML gallery pages and allows direct images', () {
    expect(
      SyncWallpaperMetadata.isDirectDownloadUri(
        'https://unsplash.com/photos/mountain-view-abc123',
      ),
      isFalse,
    );
    expect(
      SyncWallpaperMetadata.isDirectDownloadUri(
        'https://www.artstation.com/artwork/xyz987',
      ),
      isFalse,
    );
    expect(
      SyncWallpaperMetadata.isDirectDownloadUri(
        'https://example.com/gallery/index.html',
      ),
      isFalse,
    );

    expect(
      SyncWallpaperMetadata.isDirectDownloadUri(
        'https://images.unsplash.com/photo-123456?fm=jpg&w=1920',
      ),
      isTrue,
    );
    expect(
      SyncWallpaperMetadata.isDirectDownloadUri(
        'https://cdna.artstation.com/p/assets/images/large/001.jpg',
      ),
      isTrue,
    );
    expect(
      SyncWallpaperMetadata.isDirectDownloadUri(
        'https://example.com/images/wallpaper.webp',
      ),
      isTrue,
    );
    expect(
      const SyncWallpaperMetadata(
        title: 'Arbitrary CDN',
        author: 'A',
        license: 'CC0',
        sourceLabel: 'Custom',
        downloadUrl: 'https://cdn.example.org/assets/42',
      ).effectiveDirectDownloadUri,
      'https://cdn.example.org/assets/42',
    );
    // IPv4-mapped IPv6 addresses targeting private/loopback IPv4 ranges must be blocked.
    expect(
      isBlockedPrivateIpAddress(InternetAddress('::ffff:127.0.0.1')),
      isTrue,
    );
    expect(
      isBlockedPrivateIpAddress(InternetAddress('::ffff:10.0.0.1')),
      isTrue,
    );
    expect(
      isBlockedPrivateIpAddress(InternetAddress('::ffff:169.254.169.254')),
      isTrue,
    );
    expect(
      isBlockedPrivateIpAddress(InternetAddress('::ffff:192.168.1.1')),
      isTrue,
    );
    expect(
      isBlockedPrivateIpAddress(InternetAddress('2606:4700:4700::1111')),
      isFalse,
    );
    expect(isBlockedPrivateIpAddress(InternetAddress('1.1.1.1')), isFalse);
  });

  test('#22 receiveLan executes immediately while 20s cloud long-poll wait is active', () async {
    final dir = await Directory.systemTemp.createTemp('still-p2p-queue-');
    addTearDown(() => dir.delete(recursive: true));
    final paths = PortablePaths.discover(root: dir.path);
    await paths.ensureLayout();

    final png = _makePng(9);
    final pngFile = File('${paths.temporary}/sample.png');
    await pngFile.writeAsBytes(png, flush: true);
    final hash = await computeFileSha256(pngFile);

    final auth = _GatedCloudAuth();
    final tasks = SyncTaskScope()..open();
    var applied = 0;
    final receiver = WallpaperSyncReceiver(
      paths: paths,
      localDeviceId: 'local-dev',
      isPluginEnabled: () => true,
      isReceiveEnabled: () => true,
      isAutoApplyLiveEnabled: () => true,
      listLocalAssets: () => const [],
      lastManualApplyUtc: () => null,
      lastAppliedSyncUtc: () => null,
      hasProcessedEvent: (_) => false,
      markEventProcessed: (_, {appliedSyncAtUtc}) async {},
      importSyncedFile:
          ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async => WallpaperAsset(
            id: 'imported-1',
            title: metadata.title,
            assetPath: filePath,
            sourceUri: metadata.sourceUri ?? '',
            source: WallpaperSource.local,
            sourceDetail: 'LAN',
            width: 1,
            height: 1,
            fileSize: '67 B',
            author: metadata.author,
            license: metadata.license,
            palette: const [],
            contentHash: sha256,
          ),
      applySyncedDesktop:
          (
            _, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {
            checkAdmission();
            applied++;
          },
      setAssetFavorite: (_, _) async {},
    );

    final coordinator = WallpaperSyncInboundCoordinator(
      tasks: tasks,
      receiver: receiver,
      cloud: WallpaperSyncCloudTransport(auth: auth),
      state: () => const WallpaperSyncPersistedState(),
      persistInbox: ({
        required scope,
        required cursor,
        required entries,
      }) async {},
      canReceive: () => true,
      registerToken: (_, _) {},
      unregisterToken: (_) {},
    );

    final cloudFuture = coordinator.pollCloud(waitSeconds: 20);
    await auth.pollEntered.future;

    // LAN ingress completes immediately without waiting for pollRelease.
    final event = WallpaperSyncEvent(
      eventId: 'lan-evt-1',
      originDeviceId: 'peer-1',
      sentAtUtc: DateTime.utc(2026, 12, 3, 12, 0),
      intent: WallpaperSyncIntent.liveDesktop,
      targetMode: WallpaperSyncTargetMode.allAuthorized,
      items: [
        SyncWallpaperItem(
          sha256: hash,
          bytes: png.length,
          mimeType: 'image/png',
          width: 1,
          height: 1,
          favorite: false,
          metadata: const SyncWallpaperMetadata(
            title: 'Fast LAN Wallpaper',
            author: 'Ada',
            license: 'CC0',
            sourceLabel: 'LAN',
          ),
        ),
      ],
    );
    final receipt = await coordinator.receiveLan(
      event: event,
      sourceLabel: 'Peer',
      downloadBlob: (_, sink, _, _) async => sink.add(png),
    );
    expect(receipt.applyState, SyncApplyPhase.applied);
    expect(applied, 1);

    auth.pollRelease.complete();
    await cloudFuture;
    await tasks.closeAndDrain();
  });

  test('#22 cloud p2pMetadata auto-trust, multi-host failover, probePeer, PUT push & #28 manifest/hydrator', () async {
    final dirA = await Directory.systemTemp.createTemp('still-p2p-a-');
    final dirB = await Directory.systemTemp.createTemp('still-p2p-b-');
    addTearDown(() async {
      await dirA.delete(recursive: true);
      await dirB.delete(recursive: true);
    });
    final pathsA = PortablePaths.discover(root: dirA.path);
    final pathsB = PortablePaths.discover(root: dirB.path);
    await pathsA.ensureLayout();
    await pathsB.ensureLayout();

    final idA = await testLanIdentity(pathsA, 'a');
    final idB = await testLanIdentity(pathsB, 'b');

    final pngFeed = _makePng(42);
    final feedFile = File('${pathsB.libraryItems}/feed-42.png');
    await feedFile.parent.create(recursive: true);
    await feedFile.writeAsBytes(pngFeed, flush: true);
    final feedHash = await computeFileSha256(feedFile);

    final assetsB = <WallpaperAsset>[
      WallpaperAsset(
        id: 'feed-item-42',
        title: 'Peer Feed Dawn',
        assetPath: feedFile.path,
        sourceUri: 'https://images.unsplash.com/photo-42',
        source: const WallpaperSource(
          'org.wallpaper.source.unsplash',
          'Unsplash',
        ),
        sourcePluginId: 'org.wallpaper.source.unsplash',
        sourceInstanceId: 'unsplash-main',
        sourceDetail: 'Unsplash',
        width: 1920,
        height: 1080,
        fileSize: '67 B',
        author: 'Ada',
        license: 'Unsplash',
        palette: const [],
        contentHash: feedHash,
        tags: const ['mountain'],
      ),
    ];

    final storeA = WallpaperSyncPeerStore(paths: pathsA);
    final storeB = WallpaperSyncPeerStore(paths: pathsB);
    final dirPeersA = WallpaperSyncPeerDirectory(
      store: storeA,
      onChanged: () {},
    );
    final dirPeersB = WallpaperSyncPeerDirectory(
      store: storeB,
      onChanged: () {},
    );
    await dirPeersA.load();
    await dirPeersB.load();

    final pushedEventsOnB = <WallpaperSyncEvent>[];
    final transportA = LanTransport(
      localDeviceId: 'dev-a',
      localName: () => 'Win Desktop',
      localPlatform: 'windows',
      isReceiveEnabled: () => true,
      pairedPeers: () => dirPeersA.lanPeers,
      onPeerPaired: dirPeersA.savePairedPeer,
      onPeerUnpaired: dirPeersA.unpairPeer,
      identityProvider: () async => idA,
      bindLocalIdentity: dirPeersA.bindLocalIdentity,
      store: storeA,
      onEventReceived: (event, _) async => SyncEventReceipt(
        eventId: event.eventId,
        deviceId: 'dev-a',
        transferState: SyncTransferPhase.reusedLocal,
        reusedLocalAsset: true,
        applyState: SyncApplyPhase.applied,
        updatedAtUtc: DateTime.utc(2026, 12, 3),
      ),
      resolveBlobFile: (_) async => null,
      tempDirectory: pathsA.temporary,
    );
    late LanTransport transportB;
    transportB = LanTransport(
      localDeviceId: 'dev-b',
      localName: () => 'MacBook Pro',
      localPlatform: 'macos',
      isReceiveEnabled: () => true,
      pairedPeers: () => dirPeersB.lanPeers,
      onPeerPaired: dirPeersB.savePairedPeer,
      onPeerUnpaired: dirPeersB.unpairPeer,
      identityProvider: () async => idB,
      bindLocalIdentity: dirPeersB.bindLocalIdentity,
      store: storeB,
      onEventReceived: (event, _) async {
        pushedEventsOnB.add(event);
        return SyncEventReceipt(
          eventId: event.eventId,
          deviceId: 'dev-b',
          transferState: SyncTransferPhase.receivedVerified,
          reusedLocalAsset: false,
          applyState: SyncApplyPhase.applied,
          updatedAtUtc: DateTime.utc(2026, 12, 3),
        );
      },
      resolveBlobFile: (hash) async => hash == feedHash ? feedFile : null,
      onFeedManifestRequested:
          ({
            required sourcePluginIds,
            required excludeHashes,
            required limit,
          }) async => [
            if (sourcePluginIds.contains('org.wallpaper.source.unsplash') &&
                !excludeHashes.contains(feedHash))
              {
                'sha256': feedHash,
                'bytes': pngFeed.length,
                'source_plugin_id': 'org.wallpaper.source.unsplash',
                'source_instance_id': 'unsplash-main',
                'source_item_id': 'feed-item-42',
                'source_page_url': 'https://unsplash.com/photos/42',
                'title': assetsB.first.title,
                'author': assetsB.first.author,
                'license': assetsB.first.license,
                'tags': assetsB.first.tags,
              },
          ],
      tempDirectory: pathsB.temporary,
    );

    final portA = await transportA.start(host: '127.0.0.1', port: 0);
    final portB = await transportB.start(host: '127.0.0.1', port: 0);
    addTearDown(() async {
      await transportA.stop();
      await transportB.stop();
    });

    // Cloud P2P metadata auto-trusts same-account peers without QR pairing!
    // Include an unreachable primary IP first to test candidateHosts failover.
    final cloudDevicesForA = [
      SyncDevice.fromJson({
        'deviceId': 'dev-b',
        'name': 'MacBook Pro',
        'platform': 'macos',
        'clientVersion': '0.1.0',
        'lastSeenAt': '2026-12-03T12:00:00Z',
        'p2pMetadata': {
          'protocolVersion': 2,
          'lanPort': portB,
          'hosts': ['192.0.2.1', '127.0.0.1'],
          'certificatePem': idB.certificatePem,
          'certificateSha256': idB.fingerprint,
          'receiveEnabled': true,
        },
      }),
      // Mismatched fingerprint must be ignored cleanly.
      SyncDevice.fromJson({
        'deviceId': 'dev-tampered',
        'name': 'Fake Device',
        'platform': 'linux',
        'clientVersion': '0.1.0',
        'lastSeenAt': '2026-12-03T12:00:00Z',
        'p2pMetadata': {
          'protocolVersion': 2,
          'lanPort': 44444,
          'hosts': ['127.0.0.1'],
          'certificatePem': idB.certificatePem,
          'certificateSha256': '0' * 64,
        },
      }),
    ];
    final cloudDevicesForB = [
      SyncDevice.fromJson({
        'deviceId': 'dev-a',
        'name': 'Win Desktop',
        'platform': 'windows',
        'clientVersion': '0.1.0',
        'lastSeenAt': '2026-12-03T12:00:00Z',
        'p2pMetadata': {
          'protocolVersion': 2,
          'lanPort': portA,
          'hosts': ['127.0.0.1'],
          'certificatePem': idA.certificatePem,
          'certificateSha256': idA.fingerprint,
        },
      }),
    ];

    expect(
      await dirPeersA.upsertCloudP2pPeers(
        localDeviceId: 'dev-a',
        devices: cloudDevicesForA,
        nowUtc: DateTime.utc(2026, 12, 3, 12),
      ),
      isTrue,
    );
    expect(
      await dirPeersB.upsertCloudP2pPeers(
        localDeviceId: 'dev-b',
        devices: cloudDevicesForB,
        nowUtc: DateTime.utc(2026, 12, 3, 12),
      ),
      isTrue,
    );
    expect(dirPeersA.lookupPeer('dev-tampered'), isNull);
    await transportA.refreshTrustedPeers();
    await transportB.refreshTrustedPeers();

    final peerBOnA = dirPeersA.lookupPeer('dev-b')!;
    expect(peerBOnA.paired, isTrue);
    expect(peerBOnA.candidateHosts, ['192.0.2.1', '127.0.0.1']);

    // Multi-host failover succeeds on '127.0.0.1' and probePeer returns true.
    expect(await transportA.probePeer(peerBOnA), isTrue);

    // Proactive PUT /v2/lan/blobs/{sha256} stores verified file on B.
    final pushFile = File('${pathsA.temporary}/push.png');
    await pushFile.writeAsBytes(pngFeed, flush: true);
    expect(
      await transportA.pushBlob(
        peer: peerBOnA,
        sha256: feedHash,
        file: pushFile,
      ),
      isTrue,
    );
    expect(transportB.lookupPushedBlob(feedHash)?.existsSync(), isTrue);

    // #28 PeerFeedHydrator fetches manifest from B, verifies SHA-256, and calls
    // CoreBridge 'import_peer_source_assets' mapped to A's local Unsplash instance.
    final bridge = _FakeBridge();
    final hydrator = PeerFeedHydrator(
      paths: pathsA,
      bridge: bridge,
      listLocalAssets: () => const [],
      onlinePeers: () => [peerBOnA.copyWith(online: true)],
      requestFeedManifest: transportA.requestFeedManifest,
      downloadPeerBlob: transportA.downloadBlob,
    );
    final hydrated = await hydrator.hydrateForInstances([
      const SourceInstance(
        id: 'local-unsplash',
        pluginId: 'org.wallpaper.source.unsplash',
        name: 'Unsplash Local',
        enabled: true,
        useProxy: false,
        config: {},
        contents: [
          SourceContent(
            id: 'editorial',
            name: 'Editorial',
            enabled: true,
            config: {},
          ),
        ],
        configuredSecrets: {},
        folders: [],
      ),
    ]);
    expect(hydrated.imported, 1);
    final importCall = bridge.calls.singleWhere(
      (c) => c['command'] == 'import_peer_source_assets',
    );
    final importedItems = (importCall['items']! as List)
        .cast<Map<String, Object?>>();
    expect(importedItems.single['expected_sha256'], feedHash);
    expect(importedItems.single['source_instance_id'], 'local-unsplash');
    expect(importedItems.single['source_content_id'], 'editorial');

    // #28 PeerFeedHydrator must reject a peer offering a tampered/wrong-hash blob.
    final badHydrator = PeerFeedHydrator(
      paths: pathsA,
      bridge: bridge,
      listLocalAssets: () => const [],
      onlinePeers: () => [peerBOnA.copyWith(online: true)],
      requestFeedManifest:
          ({
            required peer,
            required sourcePluginIds,
            required excludeHashes,
            int limit = 24,
            cancelToken,
          }) async => [
            {
              'sha256': 'f' * 64,
              'bytes': pngFeed.length,
              'source_plugin_id': 'org.wallpaper.source.unsplash',
              'source_item_id': 'tampered-1',
              'title': 'Tampered',
            },
          ],
      downloadPeerBlob:
          ({
            required peer,
            required sha256,
            required sink,
            onProgress,
            cancelToken,
          }) async {
            sink.add(pngFeed);
            return pngFeed.length;
          },
    );
    final rejected = await badHydrator.hydrateForInstances([
      const SourceInstance(
        id: 'local-unsplash',
        pluginId: 'org.wallpaper.source.unsplash',
        name: 'Unsplash Local',
        enabled: true,
        useProxy: false,
        config: {},
        contents: [
          SourceContent(
            id: 'editorial',
            name: 'Editorial',
            enabled: true,
            config: {},
          ),
        ],
        configuredSecrets: {},
        folders: [],
      ),
    ]);
    expect(rejected.imported, 0);
  });

  test('#22 LAN X-Still-Sender-Now-Utc compensates +90s receiver clock skew without false manual_override', () async {
    final dirA = await Directory.systemTemp.createTemp('still-p2p-skew-a-');
    final dirB = await Directory.systemTemp.createTemp('still-p2p-skew-b-');
    addTearDown(() async {
      await dirA.delete(recursive: true);
      await dirB.delete(recursive: true);
    });
    final pathsA = PortablePaths.discover(root: dirA.path);
    final pathsB = PortablePaths.discover(root: dirB.path);
    await pathsA.ensureLayout();
    await pathsB.ensureLayout();

    final idA = await testLanIdentity(pathsA, 'a');
    final idB = await testLanIdentity(pathsB, 'b');

    final realNow = DateTime.utc(2026, 12, 3, 12, 0, 0);
    final bClockNow = realNow.add(const Duration(seconds: 90)); // B is 90s fast
    final bManualApplyAt = realNow
        .subtract(const Duration(seconds: 10))
        .add(
          const Duration(seconds: 90),
        ); // 10s before A sends, stamped with B's fast clock

    final png = _makePng(77);
    final pngFile = File('${pathsA.libraryItems}/skew.png');
    await pngFile.parent.create(recursive: true);
    await pngFile.writeAsBytes(png, flush: true);
    final hash = await computeFileSha256(pngFile);

    final storeA = WallpaperSyncPeerStore(paths: pathsA);
    final storeB = WallpaperSyncPeerStore(paths: pathsB);
    final dirPeersA = WallpaperSyncPeerDirectory(
      store: storeA,
      onChanged: () {},
    );
    final dirPeersB = WallpaperSyncPeerDirectory(
      store: storeB,
      onChanged: () {},
    );
    await dirPeersA.load();
    await dirPeersB.load();

    WallpaperSyncEvent? receivedOnB;
    final transportA = LanTransport(
      localDeviceId: 'dev-a',
      localName: () => 'A',
      localPlatform: 'windows',
      isReceiveEnabled: () => true,
      pairedPeers: () => dirPeersA.lanPeers,
      onPeerPaired: dirPeersA.savePairedPeer,
      onPeerUnpaired: dirPeersA.unpairPeer,
      identityProvider: () async => idA,
      bindLocalIdentity: dirPeersA.bindLocalIdentity,
      store: storeA,
      onEventReceived: (event, _) async => SyncEventReceipt(
        eventId: event.eventId,
        deviceId: 'dev-a',
        transferState: SyncTransferPhase.reusedLocal,
        reusedLocalAsset: true,
        applyState: SyncApplyPhase.applied,
        updatedAtUtc: realNow,
      ),
      resolveBlobFile: (_) async => null,
      clock: () => realNow,
    );
    final transportB = LanTransport(
      localDeviceId: 'dev-b',
      localName: () => 'B',
      localPlatform: 'macos',
      isReceiveEnabled: () => true,
      pairedPeers: () => dirPeersB.lanPeers,
      onPeerPaired: dirPeersB.savePairedPeer,
      onPeerUnpaired: dirPeersB.unpairPeer,
      identityProvider: () async => idB,
      bindLocalIdentity: dirPeersB.bindLocalIdentity,
      store: storeB,
      onEventReceived: (event, _) async {
        receivedOnB = event;
        final afterManual = event.sentAtUtc.isAfter(bManualApplyAt);
        return SyncEventReceipt(
          eventId: event.eventId,
          deviceId: 'dev-b',
          transferState: SyncTransferPhase.receivedVerified,
          reusedLocalAsset: false,
          applyState: afterManual
              ? SyncApplyPhase.applied
              : SyncApplyPhase.skippedManualOverride,
          updatedAtUtc: bClockNow,
        );
      },
      resolveBlobFile: (_) async => null,
      clock: () => bClockNow,
    );
    final portA = await transportA.start(host: '127.0.0.1', port: 0);
    final portB = await transportB.start(host: '127.0.0.1', port: 0);
    addTearDown(() async {
      await transportA.stop();
      await transportB.stop();
    });

    await dirPeersA.upsertCloudP2pPeers(
      localDeviceId: 'dev-a',
      nowUtc: realNow,
      devices: [
        SyncDevice(
          id: 'dev-b',
          name: 'B',
          platform: 'macos',
          clientVersion: '0.1.0',
          lastSeenAt: realNow,
          revoked: false,
          p2pMetadata: {
            'protocolVersion': 2,
            'lanPort': portB,
            'hosts': ['127.0.0.1'],
            'certificatePem': idB.certificatePem,
            'certificateSha256': idB.fingerprint,
          },
        ),
      ],
    );
    await dirPeersB.upsertCloudP2pPeers(
      localDeviceId: 'dev-b',
      nowUtc: realNow,
      devices: [
        SyncDevice(
          id: 'dev-a',
          name: 'A',
          platform: 'windows',
          clientVersion: '0.1.0',
          lastSeenAt: realNow,
          revoked: false,
          p2pMetadata: {
            'protocolVersion': 2,
            'lanPort': portA,
            'hosts': ['127.0.0.1'],
            'certificatePem': idA.certificatePem,
            'certificateSha256': idA.fingerprint,
          },
        ),
      ],
    );
    await transportA.refreshTrustedPeers();
    await transportB.refreshTrustedPeers();

    final receipt = await transportA.sendEvent(
      peer: dirPeersA.lookupPeer('dev-b')!,
      senderNowUtc: realNow,
      event: WallpaperSyncEvent(
        eventId: 'skew-evt-1',
        originDeviceId: 'dev-a',
        sentAtUtc: realNow,
        intent: WallpaperSyncIntent.liveDesktop,
        targetMode: WallpaperSyncTargetMode.allAuthorized,
        items: [
          SyncWallpaperItem(
            sha256: hash,
            bytes: png.length,
            mimeType: 'image/png',
            width: 1,
            height: 1,
            favorite: false,
            metadata: const SyncWallpaperMetadata(
              title: 'Skewed',
              author: 'Ada',
              license: 'CC0',
              sourceLabel: 'LAN',
            ),
          ),
        ],
      ),
    );
    expect(receipt.applyState, SyncApplyPhase.applied);
    expect(receivedOnB?.sentAtUtc, realNow.add(const Duration(seconds: 90)));
  });

  test(
    '#22 outbox treats local_file_requires_lan_or_byos as permanent failure',
    () async {
      var currentState = const WallpaperSyncPersistedState();
      final outbox = WallpaperSyncOutboundOutbox(
        autoSendDebounce: const Duration(milliseconds: 50),
        backoffSchedule: defaultOutboxBackoffSchedule,
        isActive: () => true,
        hasAvailableTransport: () => true,
        listAssets: () => const [],
        state: () => currentState,
        mutateState: (transform) async {
          currentState = transform(currentState);
        },
        sendLiveAsset: ({
          required asset,
          required targetMode,
          required targetDeviceIds,
          required targetGroupIds,
          cancelToken,
          existingOutboxAttempts = 0,
        }) async => const [],
        onChanged: () {},
        clock: DateTime.now,
      );
      addTearDown(outbox.dispose);

      const asset = WallpaperAsset(
        id: 'local-1',
        title: 'Local',
        assetPath: 'missing.png',
        sourceUri: '',
        source: WallpaperSource.local,
        sourceDetail: 'Local',
        width: 1,
        height: 1,
        fileSize: '1 KB',
        author: '',
        license: '',
        palette: [],
      );

      await outbox.reconcileAfterDispatch(
        asset: asset,
        sha256: 'a' * 64,
        targetMode: WallpaperSyncTargetMode.allAuthorized,
        targetDeviceIds: const [],
        targetGroupIds: const [],
        hasOfflinePairedLan: false,
        existingAttempts: 0,
        results: [
          SyncTransferRecord(
            id: 'cloud-1',
            eventId: 'e1',
            targetDeviceId: 'cloud',
            targetLabel: 'Cloud',
            transport: SyncTransportKind.cloud,
            intent: WallpaperSyncIntent.liveDesktop,
            incoming: false,
            itemCount: 1,
            bytesTransferred: 0,
            totalBytes: 10,
            transferPhase: SyncTransferPhase.failed,
            applyPhase: SyncApplyPhase.failed,
            reason: 'local_file_requires_lan_or_byos',
            errorCode: 'local_file_requires_lan_or_byos',
            httpStatus: 413,
            updatedAtUtc: DateTime.utc(2026, 12, 3),
          ),
        ],
      );
      expect(currentState.pendingLiveDesktop, isNull);
    },
  );

  testWidgets(
    '#22 WallpaperSyncPanel deduplicates paired LAN + cloud device into one target chip',
    (tester) async {
      late final Directory dir;
      late final WallpaperSyncController controller;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('still-p2p-ui-');
        final paths = PortablePaths.discover(root: dir.path);
        await paths.ensureLayout();
        final cloud = _GatedCloudAuth(
          devices: [
            SyncDevice(
              id: 'shared-dev',
              name: 'MacBook Pro',
              platform: 'macos',
              clientVersion: '0.1.0',
              lastSeenAt: DateTime.utc(2026, 12, 3),
              revoked: false,
            ),
          ],
        );
        controller = WallpaperSyncController(
          paths: paths,
          deviceId: 'win-dev',
          assets: () => const [],
          currentDesktopAsset: () => null,
          importFile: ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async => throw UnimplementedError(),
          applySyncedDesktop: (
            _, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {},
          setFavorite: (_, _) async {},
          cloudAuth: cloud,
          identityProvider: () => testLanIdentity(paths, 'a'),
          lanBindHost: '127.0.0.1',
          lanBindPort: 0,
          enableLanDiscovery: false,
        );
        await controller.initialize();
        final pem = File('test/fixtures/lan-tls/b.pem').readAsStringSync();
        final idB = await testLanIdentity(paths, 'b');
        await controller.ingestCloudDevices([
          SyncDevice(
            id: 'shared-dev',
            name: 'MacBook Pro',
            platform: 'macos',
            clientVersion: '0.1.0',
            lastSeenAt: DateTime.utc(2026, 12, 3),
            revoked: false,
            p2pMetadata: {
              'protocolVersion': 2,
              'lanPort': 49152,
              'hosts': ['127.0.0.1'],
              'certificatePem': pem,
              'certificateSha256': idB.fingerprint,
            },
          ),
        ]);
        await controller.setTargetMode(WallpaperSyncTargetMode.selectedDevices);
      });
      try {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(
              body: SingleChildScrollView(
                child: WallpaperSyncPanel(controller: controller),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(FilterChip), findsOneWidget);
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

  test('online downloadUrl metadata skips cloud blob upload across modes & supports Bing /th?id=...', () async {
    expect(
      SyncWallpaperMetadata.isDirectDownloadUri(
        'https://www.bing.com/th?id=OHR.Alps_EN-US_UHD.jpg&rf=LaDigue_UHD.jpg',
      ),
      isTrue,
    );
    expect(
      SyncWallpaperMetadata.isDirectDownloadUri('https://www.bing.com/th'),
      isFalse,
    );

    final meta = SyncWallpaperMetadata.fromAsset(
      const WallpaperAsset(
        id: 'nasa-1',
        title: 'Milky Way',
        assetPath: '/tmp/milky.jpg',
        sourceUri: 'https://science.nasa.gov/image-article/milky-way/',
        downloadUrl: 'https://assets.science.nasa.gov/content/dam/science/cds/apod/apod/2026/MilkyWay.jpg',
        source: WallpaperSource('org.wallpaper.source.nasa-apod', 'NASA APOD'),
        sourcePluginId: 'org.wallpaper.source.nasa-apod',
        sourceDetail: 'NASA APOD',
        width: 1920,
        height: 1080,
        fileSize: '2.0 MB',
        author: 'NASA',
        license: 'Public Domain',
        palette: [],
      ),
    );
    expect(meta.sourceUri, 'https://science.nasa.gov/image-article/milky-way/');
    expect(
      meta.effectiveDirectDownloadUri,
      'https://assets.science.nasa.gov/content/dam/science/cds/apod/apod/2026/MilkyWay.jpg',
    );
    final roundtrip = SyncWallpaperMetadata.fromJson(meta.toJson());
    expect(roundtrip.downloadUrl, meta.downloadUrl);
    expect(
      roundtrip.effectiveDirectDownloadUri,
      meta.effectiveDirectDownloadUri,
    );

    final dir = await Directory.systemTemp.createTemp('still-online-skip-');
    addTearDown(() => dir.delete(recursive: true));
    final paths = PortablePaths.discover(root: dir.path);
    await paths.ensureLayout();
    final imgFile = File('${paths.libraryItems}/nasa.png');
    await imgFile.parent.create(recursive: true);
    await imgFile.writeAsBytes(_makePng(12), flush: true);
    final imgHash = await computeFileSha256(imgFile);

    final requests = <String>[];
    WallpaperSyncEvent? publishedEvent;
    final cloudAuth = _RecordingCloudAuth(
      onRequest: (method, path, jsonBody) async {
        requests.add('$method $path');
        if (method == 'POST' && path == '/v1/wallpaper-sync/events') {
          publishedEvent = WallpaperSyncEvent.fromJson({
            'eventId': jsonBody!['eventId'],
            'originDeviceId': 'dev-a',
            'sentAtUtc': jsonBody['sentAtUtc'],
            'intent': jsonBody['intent'],
            'targetMode': jsonBody['targetMode'],
            'targetDeviceIds': jsonBody['targetDeviceIds'],
            'targetGroupIds': jsonBody['targetGroupIds'],
            ...?(jsonBody['payload'] as Map<String, Object?>?),
          });
          return CloudHttpResponse(
            statusCode: 201,
            headers: const {},
            bodyBytes: utf8.encode('{}'),
          );
        }
        throw StateError('Unexpected blob request $method $path');
      },
    );

    final lan = LanTransport(
      localDeviceId: 'dev-a',
      localName: () => 'A',
      localPlatform: 'linux',
      isReceiveEnabled: () => false,
      pairedPeers: () => const [],
      onPeerPaired: (_) async {},
      onPeerUnpaired: (_) async {},
      identityProvider: () => testLanIdentity(paths, 'a'),
      bindLocalIdentity: (_) async {},
      store: WallpaperSyncPeerStore(paths: paths),
      onEventReceived: (_, _) async => throw UnimplementedError(),
      resolveBlobFile: (_) async => null,
    );
    final scope = SyncTaskScope()..open();
    addTearDown(() async {
      scope.cancelCurrent();
      await lan.stop();
    });
    final dispatcher = WallpaperSyncDispatcher(
      localDeviceId: 'dev-a',
      lanTransport: lan,
      cloudTransport: WallpaperSyncCloudTransport(auth: cloudAuth),
      tasks: scope,
      registerToken: (_, _) {},
      unregisterToken: (_) {},
      onTransferUpdate: (_) {},
      onRetrySpec: (_, _) {},
      onError: (_) {},
      resolveOutgoingBlob: (_) async => imgFile,
      rememberOutgoingBlob: (_, _) {},
      clock: () => DateTime.utc(2026, 12, 6),
    );

    final event = WallpaperSyncEvent(
      eventId: 'evt-online-1',
      originDeviceId: 'dev-a',
      sentAtUtc: DateTime.utc(2026, 12, 6),
      intent: WallpaperSyncIntent.liveDesktop,
      targetMode: WallpaperSyncTargetMode.allAuthorized,
      items: [
        SyncWallpaperItem(
          sha256: imgHash,
          bytes: _makePng(12).length,
          mimeType: 'image/png',
          width: 1,
          height: 1,
          favorite: false,
          metadata: meta,
        ),
      ],
    );
    final rec = await dispatcher.dispatchCloud(event);
    expect(rec.transferPhase, SyncTransferPhase.reusedLocal);
    expect(requests, ['POST /v1/wallpaper-sync/events']);
    expect(publishedEvent!.items.single.blobUploaded, isFalse);
  });

  test('413 blob_quota_exceeded preserves code, stops outbox retry, and coalesces failed liveDesktop transfers', () async {
    final dir = await Directory.systemTemp.createTemp('still-413-');
    addTearDown(() => dir.delete(recursive: true));
    final paths = PortablePaths.discover(root: dir.path);
    await paths.ensureLayout();

    final cloudAuth = _RecordingCloudAuth(
      onRequest: (method, path, _) async => CloudHttpResponse(
        statusCode: 413,
        headers: const {},
        bodyBytes: utf8.encode(
          jsonEncode({
            'error': {
              'code': 'blob_quota_exceeded',
              'message':
                  'user wallpaper sync blob quota of 52428800 bytes exceeded',
            },
          }),
        ),
      ),
    );
    final transport = WallpaperSyncCloudTransport(auth: cloudAuth);
    final dummy = File('${paths.temporary}/blob.bin');
    await dummy.create(recursive: true);
    await dummy.writeAsBytes(const [1, 2, 3, 4]);

    await expectLater(
      transport.uploadPresignedBlob(
        sha256: 'a' * 64,
        file: dummy,
        mimeType: 'image/png',
      ),
      throwsA(
        isA<CloudTransportException>()
            .having((e) => e.statusCode, 'statusCode', 413)
            .having((e) => e.serverCode, 'serverCode', 'blob_quota_exceeded')
            .having(
              (e) => e.toString(),
              'toString',
              allOf(
                contains('blob_quota_exceeded'),
                contains('HTTP 413'),
                contains('52428800'),
              ),
            ),
      ),
    );

    var state = const WallpaperSyncPersistedState();
    final outbox = WallpaperSyncOutboundOutbox(
      autoSendDebounce: const Duration(milliseconds: 50),
      backoffSchedule: defaultOutboxBackoffSchedule,
      isActive: () => true,
      hasAvailableTransport: () => true,
      listAssets: () => const [],
      state: () => state,
      mutateState: (transform) async => state = transform(state),
      sendLiveAsset: ({
        required asset,
        required targetMode,
        required targetDeviceIds,
        required targetGroupIds,
        cancelToken,
        existingOutboxAttempts = 0,
      }) async => const [],
      onChanged: () {},
      clock: () => DateTime.utc(2026, 12, 6),
    );
    addTearDown(outbox.dispose);

    const localAsset = WallpaperAsset(
      id: 'local-413',
      title: 'Local',
      assetPath: 'missing.png',
      sourceUri: '',
      source: WallpaperSource.local,
      sourceDetail: 'Local',
      width: 1,
      height: 1,
      fileSize: '4 B',
      author: '',
      license: '',
      palette: <Color>[],
    );

    await outbox.reconcileAfterDispatch(
      asset: localAsset,
      sha256: 'b' * 64,
      targetMode: WallpaperSyncTargetMode.allAuthorized,
      targetDeviceIds: const [],
      targetGroupIds: const [],
      hasOfflinePairedLan: false,
      existingAttempts: 0,
      results: [
        SyncTransferRecord(
          id: 'cloud-err-1',
          eventId: 'e1',
          targetDeviceId: 'cloud',
          targetLabel: 'Still Cloud',
          transport: SyncTransportKind.cloud,
          intent: WallpaperSyncIntent.liveDesktop,
          incoming: false,
          itemCount: 1,
          bytesTransferred: 0,
          totalBytes: 100,
          transferPhase: SyncTransferPhase.failed,
          applyPhase: SyncApplyPhase.failed,
          reason: 'blob_presign_upload_failed (blob_quota_exceeded, HTTP 413): quota exceeded',
          errorCode: 'blob_quota_exceeded',
          httpStatus: 413,
          updatedAtUtc: DateTime.utc(2026, 12, 6),
        ),
      ],
    );
    expect(state.pendingLiveDesktop, isNull);

    final imgFile = File('${paths.libraryItems}/local-413.png');
    await imgFile.parent.create(recursive: true);
    await imgFile.writeAsBytes(_makePng(99), flush: true);
    final imgHash = await computeFileSha256(imgFile);
    final localSendAsset = WallpaperAsset(
      id: 'local-413',
      title: 'Local 413',
      assetPath: imgFile.path,
      sourceUri: '',
      source: WallpaperSource.local,
      sourceDetail: 'Local',
      width: 1,
      height: 1,
      fileSize: '67 B',
      author: '',
      license: '',
      palette: const <Color>[],
      contentHash: imgHash,
    );
    final controller = WallpaperSyncController(
      paths: paths,
      deviceId: 'dev-a',
      assets: () => [localSendAsset],
      currentDesktopAsset: () => localSendAsset,
      importFile: ({
        required filePath,
        required sha256,
        required metadata,
        required favorite,
      }) async => localSendAsset,
      applySyncedDesktop: (
        _, {
        required eventId,
        required sentAtUtc,
        required checkAdmission,
      }) async {},
      setFavorite: (_, _) async {},
      cloudAuth: cloudAuth,
      identityProvider: () => testLanIdentity(paths, 'a'),
      lanBindHost: '127.0.0.1',
      lanBindPort: 0,
      enableLanDiscovery: false,
      cloudPollInterval: const Duration(hours: 1),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.setCloudEnabled(true);

    for (var i = 0; i < 4; i++) {
      await controller.sendCurrentWallpaper(asset: localSendAsset);
    }
    expect(controller.transfers, hasLength(1));
    expect(controller.transfers.single.transferPhase, SyncTransferPhase.failed);
    expect(controller.hasPendingOutbox, isFalse);
  });

  test('controller.syncing stays false during background long-poll and true only during manual sync', () async {
    final dir = await Directory.systemTemp.createTemp('still-idle-sync-');
    addTearDown(() => dir.delete(recursive: true));
    final paths = PortablePaths.discover(root: dir.path);
    await paths.ensureLayout();
    final auth = _GatedCloudAuth();
    final controller = WallpaperSyncController(
      paths: paths,
      deviceId: 'local-dev',
      assets: () => const [],
      currentDesktopAsset: () => null,
      importFile: ({
        required filePath,
        required sha256,
        required metadata,
        required favorite,
      }) async => throw UnimplementedError(),
      applySyncedDesktop: (
        _, {
        required eventId,
        required sentAtUtc,
        required checkAdmission,
      }) async {},
      setFavorite: (_, _) async {},
      cloudAuth: auth,
      identityProvider: () => testLanIdentity(paths, 'a'),
      lanBindHost: '127.0.0.1',
      lanBindPort: 0,
      enableLanDiscovery: false,
      startCloudPollImmediately: true,
    );
    addTearDown(controller.dispose);

    await controller.initialize();
    await controller.setCloudEnabled(true);
    await auth.pollEntered.future;
    expect(controller.syncing, isFalse);

    auth.pollRelease.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.syncing, isFalse);

    // Explicit manual poll (waitSeconds == 0) DOES surface syncing=true briefly.
    final manualAuth = _GatedCloudAuth();
    final manualCtrl = WallpaperSyncController(
      paths: paths,
      deviceId: 'local-dev-manual',
      assets: () => const [],
      currentDesktopAsset: () => null,
      importFile: ({
        required filePath,
        required sha256,
        required metadata,
        required favorite,
      }) async => throw UnimplementedError(),
      applySyncedDesktop: (
        _, {
        required eventId,
        required sentAtUtc,
        required checkAdmission,
      }) async {},
      setFavorite: (_, _) async {},
      cloudAuth: manualAuth,
      identityProvider: () => testLanIdentity(paths, 'a'),
      lanBindHost: '127.0.0.1',
      lanBindPort: 0,
      enableLanDiscovery: false,
      cloudPollInterval: const Duration(hours: 1),
      startCloudPollImmediately: false,
    );
    addTearDown(manualCtrl.dispose);
    await manualCtrl.initialize();
    await manualCtrl.setCloudEnabled(true);
    final manualFuture = manualCtrl.pollCloudNow(waitSeconds: 0);
    await manualAuth.pollEntered.future;
    expect(manualCtrl.syncing, isTrue);
    manualAuth.pollRelease.complete();
    await manualFuture;
    expect(manualCtrl.syncing, isFalse);
  });

  test('#29 cloud transport with blobRelaySupported=true downloads metadata.downloadUrl directly when blobUploaded=false', () async {
    final dir = await Directory.systemTemp.createTemp('still-p2p-direct-url-');
    addTearDown(() => dir.delete(recursive: true));
    final paths = PortablePaths.discover(root: dir.path);
    await paths.ensureLayout();

    final png = _makePng(31);
    final pngFile = File('${paths.temporary}/online-sample.png');
    await pngFile.writeAsBytes(png, flush: true);
    final hash = await computeFileSha256(pngFile);

    const expectedUrl =
        'https://images.unsplash.com/photo-123456?auto=format&fit=crop&w=1920';
    var blobRelayDownloadCalls = 0;
    String? fetchedDirectUrl;
    String? ackedEventId;

    final event = WallpaperSyncEvent(
      eventId: 'online-direct-evt-1',
      originDeviceId: 'sender-dev',
      sentAtUtc: DateTime.utc(2026, 12, 6, 12, 0),
      intent: WallpaperSyncIntent.liveDesktop,
      targetMode: WallpaperSyncTargetMode.allAuthorized,
      items: [
        SyncWallpaperItem(
          sha256: hash,
          bytes: png.length,
          mimeType: 'image/png',
          width: 1,
          height: 1,
          favorite: false,
          metadata: const SyncWallpaperMetadata(
            title: 'Alpine Morning',
            author: 'Photographer',
            license: 'Unsplash License',
            sourceUri: 'https://unsplash.com/photos/alpine-morning',
            downloadUrl: expectedUrl,
            sourcePluginId: 'org.wallpaper.source.unsplash',
            sourceItemId: 'alpine-1',
            sourceLabel: 'Unsplash',
          ),
          blobUploaded: false,
        ),
      ],
    );

    final auth = _RecordingCloudAuth(
      onRequest: (method, path, jsonBody) async {
        if (method == 'GET' && path.startsWith('/v1/wallpaper-sync/events')) {
          return CloudHttpResponse(
            statusCode: 200,
            headers: const <String, String>{},
            bodyBytes: utf8.encode(
              jsonEncode(<String, Object?>{
                'cursor': 10,
                'hasMore': false,
                'events': <Object?>[event.toJson()],
                'rejectedReceipts': <Object?>[],
              }),
            ),
          );
        }
        if (method == 'POST' && path.endsWith('/ack')) {
          ackedEventId = event.eventId;
          return CloudHttpResponse(
            statusCode: 200,
            headers: const <String, String>{},
            bodyBytes: utf8.encode(jsonEncode(<String, Object?>{'ok': true})),
          );
        }
        if (path.contains('/blobs/')) {
          blobRelayDownloadCalls++;
          return CloudHttpResponse(
            statusCode: 404,
            headers: const <String, String>{},
            bodyBytes: utf8.encode(
              jsonEncode(<String, Object?>{
                'error': <String, Object?>{'code': 'blob_not_found'},
              }),
            ),
          );
        }
        return CloudHttpResponse(
          statusCode: 200,
          headers: const <String, String>{},
          bodyBytes: utf8.encode('{}'),
        );
      },
    );

    var state = const WallpaperSyncPersistedState();
    var applied = 0;
    final receiver = WallpaperSyncReceiver(
      paths: paths,
      localDeviceId: 'receiver-dev',
      isPluginEnabled: () => true,
      isReceiveEnabled: () => true,
      isAutoApplyLiveEnabled: () => true,
      listLocalAssets: () => const [],
      lastManualApplyUtc: () => null,
      lastAppliedSyncUtc: () => null,
      hasProcessedEvent: (_) => false,
      markEventProcessed: (_, {appliedSyncAtUtc}) async {},
      importSyncedFile:
          ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async => WallpaperAsset(
            id: 'online-asset-1',
            title: metadata.title,
            assetPath: filePath,
            sourceUri: metadata.sourceUri ?? '',
            downloadUrl: metadata.downloadUrl,
            source: WallpaperSource.local,
            sourceDetail: 'Unsplash',
            width: 1,
            height: 1,
            fileSize: '${png.length} B',
            author: metadata.author,
            license: metadata.license,
            palette: const [],
            contentHash: sha256,
          ),
      applySyncedDesktop:
          (
            _, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {
            checkAdmission();
            applied++;
          },
      setAssetFavorite: (_, _) async {},
    );

    final tasks = SyncTaskScope()..open();
    final transport = WallpaperSyncCloudTransport(auth: auth);
    expect(transport.blobRelaySupported, isTrue);
    final coordinator = WallpaperSyncInboundCoordinator(
      tasks: tasks,
      receiver: receiver,
      cloud: transport,
      state: () => state,
      persistInbox:
          ({required scope, required cursor, required entries}) async {
            state = state.copyWith(
              cloudInboxScope: scope,
              cloudEventCursor: cursor,
              cloudInbox: entries,
            );
          },
      canReceive: () => true,
      registerToken: (_, _) {},
      unregisterToken: (_) {},
      downloadPublicSourceUri:
          ({
            required uriRaw,
            required sink,
            required onProgress,
            required cancelToken,
          }) async {
            fetchedDirectUrl = uriRaw;
            sink.add(png);
            onProgress(png.length, png.length);
          },
    );

    final outcome = await coordinator.pollCloud(waitSeconds: 0);
    expect(outcome.receivedEvents, isTrue);
    expect(fetchedDirectUrl, expectedUrl);
    expect(blobRelayDownloadCalls, 0);
    expect(applied, 1);
    expect(ackedEventId, 'online-direct-evt-1');
  });

  test('#30 mergeDiscoveredPeer and markPeersOffline suppress no-op notifications across heartbeats', () async {
    final dir = await Directory.systemTemp.createTemp('still-p2p-dir-diff-');
    addTearDown(() => dir.delete(recursive: true));
    final paths = PortablePaths.discover(root: dir.path);
    await paths.ensureLayout();

    var notifications = 0;
    final directory = WallpaperSyncPeerDirectory(
      store: WallpaperSyncPeerStore(paths: paths),
      onChanged: () => notifications++,
    );

    final t0 = DateTime.utc(2026, 12, 6, 12, 0, 0);
    LanPeer heartbeat(
      DateTime seenAt, {
      int port = 38123,
      bool receive = true,
    }) => LanPeer(
      deviceId: 'lan-peer-1',
      name: 'Peer One',
      platform: 'linux',
      host: '172.18.0.5',
      hosts: const ['172.18.0.5'],
      httpPort: port,
      paired: false,
      receiveEnabled: receive,
      online: true,
      lastSeenUtc: seenAt,
    );

    // Initial discovery notifies once.
    directory.mergeDiscoveredPeer(heartbeat(t0));
    expect(notifications, 1);
    expect(directory.lookupPeer('lan-peer-1')?.lastSeenUtc, t0);

    // Repeated 10s heartbeats that only update lastSeenUtc must NOT trigger
    // full-app UI notifications, while still keeping lastSeenUtc fresh.
    directory.mergeDiscoveredPeer(
      heartbeat(t0.add(const Duration(seconds: 10))),
    );
    directory.mergeDiscoveredPeer(
      heartbeat(t0.add(const Duration(seconds: 20))),
    );
    expect(notifications, 1);
    expect(
      directory.lookupPeer('lan-peer-1')?.lastSeenUtc,
      t0.add(const Duration(seconds: 20)),
    );

    // Real endpoint change DOES notify.
    directory.mergeDiscoveredPeer(
      heartbeat(t0.add(const Duration(seconds: 30)), port: 38124),
    );
    expect(notifications, 2);

    // Transition online -> offline notifies once; repeat offline is a no-op.
    directory.markPeersOffline(const {'lan-peer-1'});
    expect(notifications, 3);
    expect(directory.lookupPeer('lan-peer-1')?.online, isFalse);
    directory.markPeersOffline(const {'lan-peer-1'});
    expect(notifications, 3);

    // Re-coming online notifies again.
    directory.mergeDiscoveredPeer(
      heartbeat(t0.add(const Duration(seconds: 40)), port: 38124),
    );
    expect(notifications, 4);
    expect(directory.lookupPeer('lan-peer-1')?.online, isTrue);
  });

  test('peer directory purges self-certificate peers on load and cloud upsert and deduplicates certs across device ID changes', () async {
    final dir = await Directory.systemTemp.createTemp('still-self-cert-purge-');
    final peerDir = await Directory.systemTemp.createTemp('still-peer-cert-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
      if (await peerDir.exists()) await peerDir.delete(recursive: true);
    });
    final paths = PortablePaths.discover(root: dir.path);
    final peerPaths = PortablePaths.discover(root: peerDir.path);
    await paths.ensureLayout();
    await peerPaths.ensureLayout();

    final selfIdentity = await testLanIdentity(paths, 'a');
    final peerIdentity = await testLanIdentity(peerPaths, 'b');
    final store = WallpaperSyncPeerStore(paths: paths);
    await store.savePeers([
      LanPeer(
        deviceId: 'legacy-self-v4',
        name: 'My Own Mac (old v4)',
        platform: 'macos',
        host: '10.0.0.10',
        hosts: const ['10.0.0.10'],
        httpPort: 55988,
        paired: true,
        receiveEnabled: true,
        online: false,
        lastSeenUtc: DateTime.utc(2026, 12, 9),
        certificatePem: selfIdentity.certificatePem,
        certificateSha256: selfIdentity.fingerprint,
        needsRepair: false,
      ),
      LanPeer(
        deviceId: 'old-peer-v4',
        name: 'Windows Peer (old v4)',
        platform: 'windows',
        host: '10.0.0.20',
        hosts: const ['10.0.0.20'],
        httpPort: 54172,
        paired: true,
        receiveEnabled: true,
        online: false,
        lastSeenUtc: DateTime.utc(2026, 12, 8),
        certificatePem: peerIdentity.certificatePem,
        certificateSha256: peerIdentity.fingerprint,
        needsRepair: false,
      ),
    ]);

    final directory = WallpaperSyncPeerDirectory(
      store: store,
      onChanged: () {},
    );
    await directory.load();
    await directory.bindLocalIdentity(selfIdentity.fingerprint);

    // Self cert peer is purged on load/bind; unrelated peer stays.
    expect(directory.lookupPeer('legacy-self-v4'), isNull);
    expect(directory.lookupPeer('old-peer-v4'), isNotNull);

    // Upsert cloud devices containing a stale self-cert duplicate and a new canonical peer sharing peerIdentity's cert.
    await directory.upsertCloudP2pPeers(
      localDeviceId: 'canonical-self-v5',
      nowUtc: DateTime.utc(2026, 12, 9, 12),
      devices: [
        SyncDevice(
          id: 'another-self-v4',
          name: 'My Own Mac (dup)',
          platform: 'macos',
          clientVersion: '0.1.5',
          lastSeenAt: DateTime.utc(2026, 12, 9, 11),
          revoked: false,
          p2pMetadata: {
            'protocolVersion': 2,
            'lanPort': 55988,
            'hosts': const ['10.0.0.10'],
            'certificatePem': selfIdentity.certificatePem,
            'certificateSha256': selfIdentity.fingerprint,
          },
        ),
        SyncDevice(
          id: 'canonical-peer-v5',
          name: 'Windows Peer',
          platform: 'windows',
          clientVersion: '0.1.5',
          lastSeenAt: DateTime.utc(2026, 12, 9, 11),
          revoked: false,
          p2pMetadata: {
            'protocolVersion': 2,
            'lanPort': 54172,
            'hosts': const ['10.0.0.20'],
            'certificatePem': peerIdentity.certificatePem,
            'certificateSha256': peerIdentity.fingerprint,
          },
        ),
      ],
    );

    expect(directory.lookupPeer('another-self-v4'), isNull);
    expect(directory.lookupPeer('old-peer-v4'), isNull);
    expect(directory.lookupPeer('canonical-peer-v5'), isNotNull);
    expect(directory.lanPeers, hasLength(1));
  });
}

class _RecordingCloudAuth implements WallpaperSyncCloudAuth {
  _RecordingCloudAuth({required this.onRequest});

  final Future<CloudHttpResponse> Function(
    String method,
    String path,
    Map<String, Object?>? jsonBody,
  )
  onRequest;

  @override
  bool signedIn = true;
  @override
  Uri? cloudBaseUrl = Uri.parse('https://cloud.example');
  @override
  String deviceId = 'dev-a';
  @override
  List<SyncDevice> devices = const [];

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
    void Function(int transferred, int total)? onProgress,
    SyncCancelToken? cancelToken,
  }) => onRequest(method, path, jsonBody);
}
