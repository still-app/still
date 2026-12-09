import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/media_io.dart';
import 'package:still_desktop/features/wallpaper_sync/models.dart';
import 'package:still_desktop/features/wallpaper_sync/views/sync_panel.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/sync/models.dart';

import 'support/lan_tls_fixture.dart';

// Minimal valid 1x1 PNG payloads with distinct pixel colors so SHA-256 differs.
List<int> _makePngBytes(int seed) => <int>[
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

class _DeviceHarness {
  _DeviceHarness({
    required this.rootDir,
    required this.paths,
    required this.deviceId,
    required this.name,
    WallpaperSyncCloudAuth? cloudAuth,
    DateTime Function()? clock,
  }) {
    controller = WallpaperSyncController(
      paths: paths,
      deviceId: deviceId,
      deviceName: name,
      assets: () => List.unmodifiable(assets),
      currentDesktopAsset: () => activeDesktop,
      importFile: _importFile,
      applySyncedDesktop: _applyDesktop,
      setFavorite: _setFavorite,
      cloudAuth: cloudAuth,
      identityProvider: () =>
          testLanIdentity(paths, deviceId.endsWith('a') ? 'a' : 'b'),
      lastManualApplyUtc: () => lastManualApplyUtc,
      lanBindHost: '127.0.0.1',
      lanBindPort: 0,
      enableLanDiscovery: false,
      clock: clock,
    );
  }

  final Directory rootDir;
  final PortablePaths paths;
  final String deviceId;
  final String name;
  late final WallpaperSyncController controller;

  final List<WallpaperAsset> assets = [];
  final List<({WallpaperAsset asset, String eventId, DateTime sentAtUtc})>
  appliedLog = [];
  final List<SyncWallpaperMetadata> importedMetadata = [];
  WallpaperAsset? activeDesktop;
  DateTime? lastManualApplyUtc;

  Future<WallpaperAsset> seedPng(
    String id,
    int seed, {
    String title = 'Test Wallpaper',
    String sourceUri = 'https://example.com/photo/1',
    bool favorite = false,
  }) async {
    final file = File('${paths.libraryItems}${Platform.pathSeparator}$id.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(_makePngBytes(seed), flush: true);
    final hash = await computeFileSha256(file);
    final asset = WallpaperAsset(
      id: id,
      title: title,
      assetPath: file.path,
      sourceUri: sourceUri,
      source: const WallpaperSource(
        'org.wallpaper.source.unsplash',
        'Unsplash',
      ),
      sourceDetail: 'Unsplash',
      contentHash: hash,
      width: 3840,
      height: 2160,
      fileSize: '1 KB',
      author: 'Ada Lovelace',
      license: 'CC0',
      description: 'Mountain dawn',
      attributionText: 'Photo by Ada',
      palette: const [],
      favorite: favorite,
    );
    assets.add(asset);
    return asset;
  }

  Future<WallpaperAsset> _importFile({
    required String filePath,
    required String sha256,
    required SyncWallpaperMetadata metadata,
    required bool favorite,
  }) async {
    importedMetadata.add(metadata);
    final existing = assets
        .where((asset) => asset.contentHash == sha256)
        .firstOrNull;
    if (existing != null) return existing;
    final dest = File(
      '${paths.libraryItems}${Platform.pathSeparator}imported-$sha256.png',
    );
    await dest.parent.create(recursive: true);
    await File(filePath).copy(dest.path);
    final asset = WallpaperAsset(
      id: 'asset-${sha256.substring(0, 8)}',
      title: metadata.title,
      assetPath: dest.path,
      sourceUri: metadata.sourceUri ?? '',
      source: WallpaperSource.local,
      sourceDetail: metadata.sourceLabel,
      contentHash: sha256,
      width: 3840,
      height: 2160,
      fileSize: '1 KB',
      author: metadata.author,
      license: metadata.license,
      description: metadata.description,
      attributionText: metadata.attributionText,
      palette: const [],
      favorite: favorite,
    );
    assets.add(asset);
    return asset;
  }

  Future<void> _applyDesktop(
    WallpaperAsset asset, {
    required String eventId,
    required DateTime sentAtUtc,
    required void Function() checkAdmission,
  }) async {
    checkAdmission();
    activeDesktop = asset;
    appliedLog.add((asset: asset, eventId: eventId, sentAtUtc: sentAtUtc));
  }

  Future<void> _setFavorite(WallpaperAsset asset, bool favorite) async {
    final idx = assets.indexWhere((a) => a.id == asset.id);
    if (idx != -1) {
      assets[idx] = assets[idx].copyWith(favorite: favorite);
    }
  }
}

class _MockCloudServer {
  late HttpServer server;
  final Map<String, List<int>> blobs = {};
  final List<Map<String, Object?>> events = [];
  final List<Map<String, Object?>> acks = [];
  final Map<String, Map<String, Object?>> groups = {};
  int headHits = 0;
  int putCount = 0;

  Uri get baseUrl => Uri.parse('http://127.0.0.1:${server.port}');

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() => server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    if (req.headers.value(HttpHeaders.authorizationHeader) != 'Bearer tok-1') {
      req.response.statusCode = HttpStatus.unauthorized;
      await req.response.close();
      return;
    }
    final path = req.uri.path;
    if (path.startsWith('/v1/wallpaper-sync/blobs/')) {
      final hash = path.substring('/v1/wallpaper-sync/blobs/'.length);
      if (req.method == 'HEAD') {
        if (blobs.containsKey(hash)) {
          headHits++;
          req.response.statusCode = HttpStatus.ok;
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
        return;
      }
      if (req.method == 'PUT') {
        putCount++;
        final bytes = await req.fold<BytesBuilder>(
          BytesBuilder(copy: false),
          (b, chunk) => b..add(chunk),
        );
        blobs[hash] = bytes.takeBytes();
        req.response.statusCode = HttpStatus.created;
        await req.response.close();
        return;
      }
      if (req.method == 'GET') {
        final data = blobs[hash];
        if (data == null) {
          req.response.statusCode = HttpStatus.notFound;
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = data.length;
          req.response.add(data);
        }
        await req.response.close();
        return;
      }
    }
    if (path == '/v1/wallpaper-sync/events' && req.method == 'POST') {
      final body = await utf8.decoder.bind(req).join();
      events.add((jsonDecode(body) as Map).cast<String, Object?>());
      req.response.statusCode = HttpStatus.accepted;
      req.response.write(jsonEncode({'accepted': true}));
      await req.response.close();
      return;
    }
    if (path == '/v1/wallpaper-sync/events' && req.method == 'GET') {
      final cursor =
          int.tryParse(req.uri.queryParameters['cursor'] ?? '0') ?? 0;
      final slice = cursor < events.length
          ? events.sublist(cursor)
          : const <Map<String, Object?>>[];
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'cursor': events.length,
          'hasMore': false,
          'events': slice,
        }),
      );
      await req.response.close();
      return;
    }
    if (path.startsWith('/v1/wallpaper-sync/events/') &&
        path.endsWith('/ack')) {
      final body = await utf8.decoder.bind(req).join();
      acks.add((jsonDecode(body) as Map).cast<String, Object?>());
      req.response.statusCode = HttpStatus.noContent;
      await req.response.close();
      return;
    }
    if (path == '/v1/wallpaper-sync/groups' && req.method == 'GET') {
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'groups': groups.values.toList()}));
      await req.response.close();
      return;
    }
    if (path.startsWith('/v1/wallpaper-sync/groups/')) {
      final id = Uri.decodeComponent(
        path.substring('/v1/wallpaper-sync/groups/'.length),
      );
      if (req.method == 'PUT') {
        final body = await utf8.decoder.bind(req).join();
        final map = (jsonDecode(body) as Map).cast<String, Object?>();
        groups[id] = map;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(map));
        await req.response.close();
        return;
      }
      if (req.method == 'DELETE') {
        groups.remove(id);
        req.response.statusCode = HttpStatus.noContent;
        await req.response.close();
        return;
      }
    }
    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }
}

class _TestCloudAuth implements WallpaperSyncCloudAuth {
  _TestCloudAuth({
    required this.cloudBaseUrl,
    required this.deviceId,
    required this.devices,
  });

  @override
  bool signedIn = true;

  @override
  final Uri cloudBaseUrl;

  @override
  final String deviceId;

  @override
  final List<SyncDevice> devices;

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
  }) => executeAuthorizedCloudHttp(
    clientFactory: HttpClient.new,
    baseUrl: cloudBaseUrl,
    bearerToken: 'tok-1',
    method: method,
    path: path,
    query: query,
    headers: headers,
    bodyBytes: bodyBytes,
    jsonBody: jsonBody,
    bodyStream: bodyStream,
    bodyStreamFactory: bodyStreamFactory,
    contentLength: contentLength,
    responseSink: responseSink,
    maxResponseBytes: maxResponseBytes,
    onProgress: onProgress,
    cancelToken: cancelToken,
  );
}

Future<_DeviceHarness> _createHarness(
  String deviceId,
  String name, {
  WallpaperSyncCloudAuth? cloudAuth,
  DateTime Function()? clock,
}) async {
  final dir = await Directory.systemTemp.createTemp('still-wsync-$deviceId-');
  final paths = PortablePaths.discover(root: dir.path);
  await paths.ensureLayout();
  final harness = _DeviceHarness(
    rootDir: dir,
    paths: paths,
    deviceId: deviceId,
    name: name,
    cloudAuth: cloudAuth,
    clock: clock,
  );
  await harness.controller.initialize();
  return harness;
}

void main() {
  setUp(() {
    // Restore real dart:io HttpClient for real localhost loopback tests.
    HttpOverrides.global = null;
  });

  test('safe provenance URI sanitization', () {
    expect(
      SyncWallpaperMetadata.sanitizeHttpUri('file:///C:/secret.png'),
      isNull,
    );
    expect(
      SyncWallpaperMetadata.sanitizeHttpUri('https://user:pass@example.com/a'),
      isNull,
    );
    expect(
      SyncWallpaperMetadata.sanitizeHttpUri('https://unsplash.com/photos/123'),
      'https://unsplash.com/photos/123',
    );
  });

  test('two-controller real loopback LAN pairing, live sync, dedup, conflict, receive-off, and disable', () async {
    var now = DateTime.utc(2026, 11, 25, 12, 0, 0);
    final devA = await _createHarness('dev-a', 'Studio A', clock: () => now);
    final devB = await _createHarness('dev-b', 'Laptop B', clock: () => now);
    addTearDown(() async {
      devA.controller.dispose();
      devB.controller.dispose();
      await devA.rootDir.delete(recursive: true);
      await devB.rootDir.delete(recursive: true);
    });

    await devA.controller.setLanEnabled(true);
    await devB.controller.setLanEnabled(true);
    expect(devA.controller.lanServerRunning, isTrue);
    expect(devB.controller.lanServerRunning, isTrue);
    final portB = devB.controller.lanPort!;

    // Trusted out-of-band request + identity-bound confirmation; traffic is TLS.
    final request = await devA.controller.createLanPairingRequest();
    final confirmation = await devB.controller.acceptLanPairingRequest(request);
    final pairedB = await devA.controller.completeLanPairing(confirmation);
    expect(pairedB.paired, isTrue);
    expect(File(devA.controller.store.peersFilePath).existsSync(), isTrue);
    expect(File(devB.controller.store.peersFilePath).existsSync(), isTrue);
    expect(
      devB.controller.lanPeers.any((p) => p.deviceId == 'dev-a' && p.paired),
      isTrue,
    );

    // 3. Live wallpaper sync over real localhost mTLS with safe metadata preservation.
    final asset1 = await devA.seedPng(
      'wp-1',
      0x22,
      title: 'Alpine Sunrise',
      sourceUri: 'https://unsplash.com/photos/alpine',
    );
    devA.activeDesktop = asset1;
    now = now.add(const Duration(seconds: 5));
    final firstSend = await devA.controller.sendCurrentWallpaper();
    expect(firstSend, hasLength(1));
    expect(firstSend.first.transferPhase, SyncTransferPhase.receivedVerified);
    expect(firstSend.first.applyPhase, SyncApplyPhase.applied);
    expect(devB.appliedLog, hasLength(1));
    expect(devB.activeDesktop?.contentHash, asset1.contentHash);
    expect(devB.importedMetadata.last.title, 'Alpine Sunrise');
    expect(devB.importedMetadata.last.author, 'Ada Lovelace');
    expect(
      devB.importedMetadata.last.sourceUri,
      'https://unsplash.com/photos/alpine',
    );

    // 4. Second send of same wallpaper hits SHA-256 dedup (reusedLocal) and
    // skips redundant native OS desktop apply when already active.
    now = now.add(const Duration(seconds: 5));
    final secondSend = await devA.controller.sendCurrentWallpaper();
    expect(secondSend.first.transferPhase, SyncTransferPhase.reusedLocal);
    expect(secondSend.first.applyPhase, SyncApplyPhase.applied);
    expect(secondSend.first.reason, 'already_active');
    expect(devB.appliedLog, hasLength(1));
    // Reuse still runs the idempotent text persistence contract; no blob fetch.
    expect(devB.importedMetadata, hasLength(2));

    // 5. Latest-timestamp-wins conflict resolution (older timestamp superseded).
    final asset2 = await devA.seedPng('wp-2', 0x55, title: 'Old Event');
    devA.activeDesktop = asset2;
    final staleTime = now.subtract(const Duration(seconds: 10));
    final savedNow = now;
    now = staleTime;
    final staleSend = await devA.controller.sendCurrentWallpaper();
    now = savedNow;
    expect(staleSend.first.applyPhase, SyncApplyPhase.skippedSuperseded);
    expect(devB.activeDesktop?.contentHash, asset1.contentHash);

    // Manual local override newer than incoming sync is preserved.
    devB.lastManualApplyUtc = now.add(const Duration(seconds: 30));
    now = now.add(const Duration(seconds: 10));
    final overrideSend = await devA.controller.sendCurrentWallpaper();
    expect(overrideSend.first.applyPhase, SyncApplyPhase.skippedManualOverride);
    devB.lastManualApplyUtc = null;

    // 6. Receive-off rejects incoming sync.
    await devB.controller.setReceiveEnabled(false);
    now = now.add(const Duration(seconds: 40));
    final rejectedSend = await devA.controller.sendCurrentWallpaper();
    expect(rejectedSend.first.applyPhase, SyncApplyPhase.rejectedDisabled);

    // 7. Disabling master switch closes TLS server while preserving persisted peers.
    await devB.controller.setPluginEnabled(false);
    expect(devB.controller.lanServerRunning, isFalse);
    await expectLater(
      Socket.connect('127.0.0.1', portB),
      throwsA(isA<SocketException>()),
    );
    expect(File(devB.controller.store.peersFilePath).existsSync(), isTrue);
  });

  test(
    'collectionCopy imports favorites without calling applySyncedDesktop',
    () async {
      var now = DateTime.utc(2026, 11, 25, 13, 0, 0);
      final devA = await _createHarness('fav-a', 'Desk A', clock: () => now);
      final devB = await _createHarness('fav-b', 'Desk B', clock: () => now);
      addTearDown(() async {
        devA.controller.dispose();
        devB.controller.dispose();
        await devA.rootDir.delete(recursive: true);
        await devB.rootDir.delete(recursive: true);
      });

      await devA.controller.setLanEnabled(true);
      await devB.controller.setLanEnabled(true);
      final request = await devA.controller.createLanPairingRequest();
      final confirmation = await devB.controller.acceptLanPairingRequest(
        request,
      );
      await devA.controller.completeLanPairing(confirmation);

      final fav1 = await devA.seedPng(
        'fav-1',
        0x77,
        title: 'Fav One',
        sourceUri: 'file:///local/path/should-strip.png',
        favorite: true,
      );
      final fav2 = await devA.seedPng(
        'fav-2',
        0x88,
        title: 'Fav Two',
        favorite: true,
      );

      now = now.add(const Duration(seconds: 2));
      final receipts = await devA.controller.copyFavoritesToTargets([
        fav1,
        fav2,
      ]);
      expect(receipts, hasLength(1));
      expect(receipts.first.transferPhase, SyncTransferPhase.receivedVerified);
      expect(receipts.first.applyPhase, SyncApplyPhase.notApplicable);
      expect(devB.appliedLog, isEmpty);
      expect(devB.assets, hasLength(2));
      expect(devB.assets.every((a) => a.favorite), isTrue);
      expect(devB.importedMetadata.first.sourceUri, isNull);
    },
  );

  test('cloud transport: HEAD dedup, PUT upload, event poll, download, ack, and groups', () async {
    final mockCloud = _MockCloudServer();
    await mockCloud.start();
    addTearDown(mockCloud.close);

    final authA = _TestCloudAuth(
      cloudBaseUrl: mockCloud.baseUrl,
      deviceId: 'cloud-a',
      devices: [
        SyncDevice(
          id: 'cloud-b',
          name: 'Cloud B',
          platform: 'windows',
          clientVersion: '0.1.0',
          lastSeenAt: DateTime.utc(2026, 11, 25),
          revoked: false,
        ),
      ],
    );
    final authB = _TestCloudAuth(
      cloudBaseUrl: mockCloud.baseUrl,
      deviceId: 'cloud-b',
      devices: const [],
    );

    var now = DateTime.utc(2026, 11, 25, 14, 0, 0);
    final devA = await _createHarness(
      'cloud-a',
      'Cloud A',
      cloudAuth: authA,
      clock: () => now,
    );
    final devB = await _createHarness(
      'cloud-b',
      'Cloud B',
      cloudAuth: authB,
      clock: () => now,
    );
    addTearDown(() async {
      devA.controller.dispose();
      devB.controller.dispose();
      await devA.rootDir.delete(recursive: true);
      await devB.rootDir.delete(recursive: true);
    });

    await devA.controller.setCloudEnabled(true);
    await devB.controller.setCloudEnabled(true);

    final asset = await devA.seedPng('cloud-wp', 0xAB, title: 'Nebula');
    devA.activeDesktop = asset;

    // First send: HEAD 404 -> PUT uploads blob -> POST publishes event.
    now = now.add(const Duration(seconds: 5));
    final send1 = await devA.controller.sendCurrentWallpaper();
    expect(send1, hasLength(1));
    expect(send1.first.transport, SyncTransportKind.cloud);
    expect(send1.first.transferPhase, SyncTransferPhase.receivedVerified);
    expect(mockCloud.putCount, 1);
    expect(mockCloud.headHits, 0);

    // Second send of same wallpaper: HEAD 200 -> skips PUT upload (dedup).
    now = now.add(const Duration(seconds: 5));
    final send2 = await devA.controller.sendCurrentWallpaper();
    expect(send2.first.transferPhase, SyncTransferPhase.reusedLocal);
    expect(mockCloud.putCount, 1);
    expect(mockCloud.headHits, 1);

    // Receiver polls, coalesces older liveDesktop event (skipped_superseded),
    // downloads and applies only the newest liveDesktop event, and ACKs both.
    await devB.controller.pollCloudNow();
    expect(devB.appliedLog, hasLength(1));
    expect(devB.activeDesktop?.contentHash, asset.contentHash);
    expect(mockCloud.acks, hasLength(2));
    expect(mockCloud.acks.first['applyState'], 'skipped_superseded');
    expect(mockCloud.acks.last['applyState'], 'applied');

    // Echo loop: sender polling its own published event does not apply it.
    await devA.controller.pollCloudNow();
    expect(devA.appliedLog, isEmpty);

    // Device group CRUD roundtrip.
    await devA.controller.saveGroup(
      const DeviceGroup(id: 'grp-1', name: 'Studio', deviceIds: ['cloud-b']),
    );
    expect(mockCloud.groups.containsKey('grp-1'), isTrue);
    await devA.controller.deleteGroup('grp-1');
    expect(mockCloud.groups.containsKey('grp-1'), isFalse);
  });

  testWidgets(
    'WallpaperSyncPanel renders controls, actions, and disabled state',
    (tester) async {
      final harness = (await tester.runAsync(
        () => _createHarness('ui-a', 'UI Device'),
      ))!;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: WallpaperSyncPanel(controller: harness.controller),
              ),
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('wallpaper-sync-lan-switch')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('wallpaper-sync-cloud-switch')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('sync-live-wallpaper-card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('sync-copy-favorites-card')),
          findsOneWidget,
        );

        await tester.runAsync(() => harness.controller.setPluginEnabled(false));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('wallpaper-sync-disabled')),
          findsOneWidget,
        );
      } finally {
        await tester.runAsync(() async {
          harness.controller.dispose();
          await harness.rootDir.delete(recursive: true);
        });
      }
    },
  );
}
