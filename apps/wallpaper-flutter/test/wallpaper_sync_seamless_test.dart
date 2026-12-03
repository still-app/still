import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_auth.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_discovery.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/media_io.dart';
import 'package:still_desktop/features/wallpaper_sync/models.dart';
import 'package:still_desktop/features/wallpaper_sync/views/lan_pairing_dialog.dart';
import 'package:still_desktop/features/wallpaper_sync/views/sync_panel.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/download_policy.dart';
import 'package:still_desktop/services/sync/models.dart';

import 'support/lan_tls_fixture.dart';

List<int> _pngBytes(int seed) => <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG header
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
  0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
  0x54, 0x08, 0xD7, 0x63, 0xF8, seed & 0xFF, 0x00, 0x00,
  0x00, 0x02, 0x00, 0x01, 0xE2, 0x21, 0xBC, 0x33,
  0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
  0xAE, 0x42, 0x60, 0x82,
];

Future<WallpaperAsset> _seedPng(
  PortablePaths paths,
  String id,
  int seed, {
  String title = 'Wallpaper',
}) async {
  final file = File('${paths.libraryItems}${Platform.pathSeparator}$id.png');
  await file.parent.create(recursive: true);
  await file.writeAsBytes(_pngBytes(seed), flush: true);
  final hash = await computeFileSha256(file);
  return WallpaperAsset(
    id: id,
    title: title,
    assetPath: file.path,
    sourceUri: 'https://example.com/$id',
    source: WallpaperSource.local,
    sourceDetail: 'Local',
    contentHash: hash,
    width: 1920,
    height: 1080,
    fileSize: '68 B',
    author: 'Tester',
    license: 'CC0',
    palette: const [],
  );
}

class _FakeCloudAuth implements WallpaperSyncCloudAuth {
  _FakeCloudAuth({required this.deviceId, this.serverDateHeader});

  @override
  bool signedIn = true;
  @override
  Uri? cloudBaseUrl = Uri.parse('https://cloud.example.invalid');
  @override
  String deviceId;
  @override
  List<SyncDevice> devices = const [];

  String? serverDateHeader;
  bool failUploads = false;
  int failWith401Count = 0;
  int refreshCount = 0;
  int blobDownloads = 0;
  int blobUploads = 0;
  int pollCount = 0;
  final List<int?> requestedWaitSeconds = [];
  final List<Map<String, Object?>> publishedEvents = [];
  final List<Map<String, Object?>> acks = [];
  final Map<String, List<int>> blobs = {};
  final List<List<Map<String, Object?>>> pollPages = [];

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
  }) async {
    Future<CloudHttpResponse> attempt(bool isRetry) async {
      final respHeaders = <String, String>{
        if (serverDateHeader != null) 'date': serverDateHeader!,
      };
      if (!isRetry && failWith401Count > 0) {
        failWith401Count--;
        // Consume initial stream if provided to mimic real HTTP transport.
        final s = bodyStreamFactory?.call() ?? bodyStream;
        if (s != null) await s.drain<void>();
        return CloudHttpResponse(
          statusCode: HttpStatus.unauthorized,
          headers: respHeaders,
          bodyBytes: utf8.encode(
            jsonEncode({
              'error': {'code': 'unauthorized', 'message': 'token expired'},
            }),
          ),
        );
      }

      if (path.startsWith('/v1/wallpaper-sync/blobs/')) {
        final sha = path.substring('/v1/wallpaper-sync/blobs/'.length);
        if (method == 'HEAD') {
          return CloudHttpResponse(
            statusCode: blobs.containsKey(sha)
                ? HttpStatus.ok
                : HttpStatus.notFound,
            headers: respHeaders,
            bodyBytes: const [],
          );
        }
        if (method == 'PUT') {
          if (failUploads) {
            return CloudHttpResponse(
              statusCode: HttpStatus.serviceUnavailable,
              headers: respHeaders,
              bodyBytes: utf8.encode(
                jsonEncode({
                  'error': {
                    'code': 'unavailable',
                    'message': 'temporary upload outage',
                  },
                }),
              ),
            );
          }
          blobUploads++;
          final stream = bodyStreamFactory?.call() ?? bodyStream!;
          final collected = <int>[];
          await for (final chunk in stream) {
            collected.addAll(chunk);
          }
          blobs[sha] = collected;
          return CloudHttpResponse(
            statusCode: HttpStatus.created,
            headers: respHeaders,
            bodyBytes: const [],
          );
        }
        if (method == 'GET') {
          blobDownloads++;
          final data = blobs[sha];
          if (data == null) {
            return CloudHttpResponse(
              statusCode: HttpStatus.notFound,
              headers: respHeaders,
              bodyBytes: const [],
            );
          }
          responseSink?.add(data);
          return CloudHttpResponse(
            statusCode: HttpStatus.ok,
            headers: respHeaders,
            bodyBytes: responseSink == null ? data : const [],
          );
        }
      }

      if (path == '/v1/wallpaper-sync/events' && method == 'POST') {
        if (failUploads) {
          return CloudHttpResponse(
            statusCode: HttpStatus.serviceUnavailable,
            headers: respHeaders,
            bodyBytes: utf8.encode(
              jsonEncode({
                'error': {'code': 'unavailable', 'message': 'publish outage'},
              }),
            ),
          );
        }
        publishedEvents.add(jsonBody!);
        return CloudHttpResponse(
          statusCode: HttpStatus.accepted,
          headers: respHeaders,
          bodyBytes: utf8.encode(jsonEncode({'accepted': true})),
        );
      }

      if (path == '/v1/wallpaper-sync/events' && method == 'GET') {
        pollCount++;
        final wait = query?['waitSeconds'];
        requestedWaitSeconds.add(wait == null ? null : int.tryParse(wait));
        final cursor = int.tryParse(query?['cursor'] ?? '0') ?? 0;
        final pageIndex = cursor;
        final events = pageIndex < pollPages.length
            ? pollPages[pageIndex]
            : const <Map<String, Object?>>[];
        final nextCursor = pageIndex < pollPages.length
            ? pageIndex + 1
            : pageIndex;
        final hasMore = nextCursor < pollPages.length;
        return CloudHttpResponse(
          statusCode: HttpStatus.ok,
          headers: respHeaders,
          bodyBytes: utf8.encode(
            jsonEncode({
              'cursor': nextCursor,
              'hasMore': hasMore,
              'events': events,
            }),
          ),
        );
      }

      if (path.endsWith('/ack') && method == 'POST') {
        acks.add(jsonBody!);
        return CloudHttpResponse(
          statusCode: HttpStatus.noContent,
          headers: respHeaders,
          bodyBytes: const [],
        );
      }

      return CloudHttpResponse(
        statusCode: HttpStatus.notFound,
        headers: respHeaders,
        bodyBytes: const [],
      );
    }

    var response = await attempt(false);
    if (response.statusCode == HttpStatus.unauthorized &&
        (bodyStream == null || bodyStreamFactory != null)) {
      refreshCount++;
      response = await attempt(true);
    }
    return response;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('seamless wallpaper sync unit tests', () {
    late Directory root;
    late PortablePaths paths;

    setUp(() async {
      HttpOverrides.global = null;
      root = await Directory.systemTemp.createTemp('still-seamless-sync-');
      paths = PortablePaths.discover(root: root.path);
      await paths.ensureLayout();
    });

    tearDown(() async {
      for (var attempt = 0; attempt < 10; attempt++) {
        if (!await root.exists()) return;
        try {
          await root.delete(recursive: true);
          return;
        } on FileSystemException {
          if (attempt == 9) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    test(
      'outbound debounce supersedes rapid changes and deduplicates same SHA',
      () async {
        final cloud = _FakeCloudAuth(deviceId: 'dev-a');
        final assets = <WallpaperAsset>[];
        final a1 = await _seedPng(paths, 'w1', 0x11, title: 'One');
        final a2 = await _seedPng(paths, 'w2', 0x22, title: 'Two');
        final a3 = await _seedPng(paths, 'w3', 0x33, title: 'Three');
        assets.addAll([a1, a2, a3]);

        final controller = WallpaperSyncController(
          paths: paths,
          deviceIdProvider: () => cloud.deviceId,
          assets: () => assets,
          currentDesktopAsset: () => a3,
          importFile: ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async => a3,
          applySyncedDesktop: (
            a, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {},
          setFavorite: (a, f) async {},
          cloudAuth: cloud,
          enableLanDiscovery: false,
          autoSendDebounce: const Duration(milliseconds: 60),
        );
        addTearDown(() async {
          await controller.suspend();
          controller.dispose();
        });
        await controller.initialize();
        await controller.setCloudEnabled(true);

        // Rapid 3 clicks -> only the 3rd wallpaper should actually be uploaded.
        controller.scheduleAutoLiveDesktopSync(a1);
        await Future<void>.delayed(const Duration(milliseconds: 15));
        controller.scheduleAutoLiveDesktopSync(a2);
        await Future<void>.delayed(const Duration(milliseconds: 15));
        controller.scheduleAutoLiveDesktopSync(a3);
        for (
          var attempt = 0;
          attempt < 50 && cloud.publishedEvents.isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        expect(cloud.publishedEvents, hasLength(1));
        final items =
            (cloud.publishedEvents.single['payload'] as Map)['items'] as List;
        expect((items.single as Map)['sha256'], a3.contentHash);

        // Re-scheduling the exact same SHA skips outbound network work completely.
        controller.scheduleAutoLiveDesktopSync(a3);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(cloud.publishedEvents, hasLength(1));
      },
    );

    test('inbound drains hasMore pages, coalesces liveDesktop events without downloading superseded blobs', () async {
      final b1 = _pngBytes(0x41);
      final b2 = _pngBytes(0x42);
      final b3 = _pngBytes(0x43);
      final bFav = _pngBytes(0x44);
      final h1 = sha256Hex(b1);
      final h2 = sha256Hex(b2);
      final h3 = sha256Hex(b3);
      final hFav = sha256Hex(bFav);

      final cloud = _FakeCloudAuth(deviceId: 'dev-b')
        ..blobs[h1] = b1
        ..blobs[h2] = b2
        ..blobs[h3] = b3
        ..blobs[hFav] = bFav;

      Map<String, Object?> mkEvent(
        String id,
        String sha,
        List<int> bytes,
        DateTime sentAt, {
        WallpaperSyncIntent intent = WallpaperSyncIntent.liveDesktop,
      }) => WallpaperSyncEvent(
        eventId: id,
        originDeviceId: 'dev-a',
        sentAtUtc: sentAt,
        intent: intent,
        targetMode: WallpaperSyncTargetMode.allAuthorized,
        items: [
          SyncWallpaperItem(
            sha256: sha,
            bytes: bytes.length,
            mimeType: 'image/png',
            width: 1,
            height: 1,
            favorite: intent == WallpaperSyncIntent.collectionCopy,
            metadata: SyncWallpaperMetadata(
              title: id,
              author: 'A',
              license: 'CC0',
              sourceLabel: 'Test',
            ),
          ),
        ],
      ).toJson();

      final t0 = DateTime.utc(2026, 11, 26, 12, 0, 0);
      // Page 0 has live-1 and live-2; Page 1 (hasMore) has live-3 and fav-1.
      cloud.pollPages.add([
        mkEvent('live-1', h1, b1, t0),
        mkEvent('live-2', h2, b2, t0.add(const Duration(seconds: 5))),
      ]);
      cloud.pollPages.add([
        mkEvent('live-3', h3, b3, t0.add(const Duration(seconds: 10))),
        mkEvent(
          'fav-1',
          hFav,
          bFav,
          t0.add(const Duration(seconds: 12)),
          intent: WallpaperSyncIntent.collectionCopy,
        ),
      ]);

      final assets = <WallpaperAsset>[];
      final appliedIds = <String>[];
      final controller = WallpaperSyncController(
        paths: paths,
        deviceId: 'dev-b',
        assets: () => assets,
        currentDesktopAsset: () => null,
        importFile:
            ({
              required filePath,
              required sha256,
              required metadata,
              required favorite,
            }) async {
              final asset = WallpaperAsset(
                id: 'id-$sha256',
                title: metadata.title,
                assetPath: filePath,
                sourceUri: '',
                source: WallpaperSource.local,
                sourceDetail: 'Local',
                contentHash: sha256,
                width: 1,
                height: 1,
                fileSize: '68 B',
                author: '',
                license: '',
                palette: const [],
                favorite: favorite,
              );
              assets.add(asset);
              return asset;
            },
        applySyncedDesktop:
            (
              asset, {
              required eventId,
              required sentAtUtc,
              required checkAdmission,
            }) async {
              checkAdmission();
              appliedIds.add(eventId);
            },
        setFavorite: (a, f) async {},
        cloudAuth: cloud,
        enableLanDiscovery: false,
      );
      addTearDown(() async {
        await controller.suspend();
        controller.dispose();
      });
      await controller.initialize();
      await controller.setCloudEnabled(true);
      await controller.pollCloudNow(waitSeconds: 20);

      // Drained both pages in a single poll: page 0 used waitSeconds=20, page 1 used immediate drain.
      expect(cloud.pollCount, 2);
      expect(cloud.requestedWaitSeconds, [20, null]);
      // Only live-3 (newest liveDesktop) + fav-1 (collectionCopy) downloaded!
      expect(cloud.blobDownloads, 2);
      // Zero catch-up flashing: only live-3 applied to desktop!
      expect(appliedIds, ['live-3']);
      // All 4 events ACKed; live-1 & live-2 marked skipped_superseded.
      expect(cloud.acks, hasLength(4));
      final ackById = {
        for (final a in cloud.acks) a['eventId'] as String: a['applyState'],
      };
      expect(ackById['live-1'], 'skipped_superseded');
      expect(ackById['live-2'], 'skipped_superseded');
      expect(ackById['live-3'], 'applied');
      expect(ackById['fav-1'], 'not_applicable');
    });

    test('durable pendingLiveDesktop outbox persists across restart and retries to success', () async {
      final cloud = _FakeCloudAuth(deviceId: 'dev-a')..failUploads = true;
      final a1 = await _seedPng(paths, 'outbox-1', 0x51, title: 'Outbox WP');

      final first = WallpaperSyncController(
        paths: paths,
        deviceId: 'dev-a',
        assets: () => [a1],
        currentDesktopAsset: () => a1,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => a1,
        applySyncedDesktop: (
          a, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (a, f) async {},
        cloudAuth: cloud,
        enableLanDiscovery: false,
        outboxBackoffSchedule: const [Duration(hours: 1)],
      );
      await first.initialize();
      await first.setCloudEnabled(true);
      final failed = await first.sendCurrentWallpaper();
      expect(failed.single.transferPhase, SyncTransferPhase.failed);
      expect(first.hasPendingOutbox, isTrue);
      await first.suspend();
      first.dispose();

      // Restart controller with cloud recovered -> outbox flushes automatically!
      cloud.failUploads = false;
      final second = WallpaperSyncController(
        paths: paths,
        deviceId: 'dev-a',
        assets: () => [a1],
        currentDesktopAsset: () => a1,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => a1,
        applySyncedDesktop: (
          a, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (a, f) async {},
        cloudAuth: cloud,
        enableLanDiscovery: false,
      );
      addTearDown(() async {
        await second.suspend();
        second.dispose();
      });
      await second.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(second.hasPendingOutbox, isFalse);
      expect(cloud.publishedEvents, hasLength(1));
    });

    test('401 streamed PUT/GET retries cleanly, nested error message parsed, server clock offset captured, dynamic deviceId tracked', () async {
      final fixedLocal = DateTime.utc(2026, 11, 26, 10, 0, 0);
      final serverTime = fixedLocal.add(const Duration(minutes: 3));
      final cloud = _FakeCloudAuth(
        deviceId: 'dev-old',
        serverDateHeader: HttpDate.format(serverTime),
      )..failWith401Count = 1;

      final transport = WallpaperSyncCloudTransport(
        auth: cloud,
        clock: () => fixedLocal,
      );
      final sample = await _seedPng(paths, 'stream-401', 0x61);
      // Streamed PUT encounters 401 -> refreshes -> reopens bodyStreamFactory and succeeds!
      await transport.uploadBlob(
        sha256: sample.contentHash!,
        file: File(sample.assetPath),
        mimeType: 'image/png',
      );
      expect(cloud.refreshCount, 1);
      expect(cloud.blobUploads, 1);
      expect(transport.serverClockOffset, const Duration(minutes: 3));

      // Streamed GET encounters 401 -> refreshes -> downloads cleanly into IOSink!
      cloud.failWith401Count = 1;
      final outFile = File('${paths.temporary}${Platform.pathSeparator}dl.png');
      final sink = outFile.openWrite();
      try {
        await transport.downloadBlob(sha256: sample.contentHash!, sink: sink);
        await sink.flush();
      } finally {
        await sink.close();
      }
      expect(cloud.refreshCount, 2);
      expect(await outFile.readAsBytes(), _pngBytes(0x61));

      // Nested error format {"error": {"message": "..."}} is extracted cleanly.
      cloud.failUploads = true;
      await expectLater(
        transport.uploadBlob(
          sha256: sample.contentHash!,
          file: File(sample.assetPath),
          mimeType: 'image/png',
        ),
        throwsA(
          isA<CloudTransportException>().having(
            (e) => e.message,
            'message',
            'temporary upload outage',
          ),
        ),
      );

      // Dynamic deviceId updates immediately after device revocation & re-sign-in.
      final controller = WallpaperSyncController(
        paths: paths,
        deviceIdProvider: () => cloud.deviceId,
        assets: () => [sample],
        currentDesktopAsset: () => sample,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => sample,
        applySyncedDesktop: (
          a, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (a, f) async {},
        cloudAuth: cloud,
        enableLanDiscovery: false,
      );
      addTearDown(() async {
        await controller.suspend();
        controller.dispose();
      });
      expect(controller.deviceId, 'dev-old');
      cloud.deviceId = 'dev-new-after-revoke';
      expect(controller.deviceId, 'dev-new-after-revoke');
    });

    test('Wi-Fi-only policy pauses Cloud blob transfers quietly and auto-resumes on Wi-Fi', () async {
      var network = 'cellular';
      final policy = DownloadPolicy(
        wifiOnly: () => true,
        networkType: () async => network,
      );
      final cloud = _FakeCloudAuth(deviceId: 'dev-wifi');
      final a1 = await _seedPng(paths, 'wifi-1', 0x71);

      final controller = WallpaperSyncController(
        paths: paths,
        deviceId: 'dev-wifi',
        assets: () => [a1],
        currentDesktopAsset: () => a1,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => a1,
        applySyncedDesktop: (
          a, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (a, f) async {},
        cloudAuth: cloud,
        downloadPolicy: policy,
        enableLanDiscovery: false,
        outboxBackoffSchedule: const [Duration(hours: 1)],
      );
      addTearDown(() async {
        await controller.suspend();
        controller.dispose();
      });
      await controller.initialize();
      await controller.setCloudEnabled(true);

      final paused = await controller.sendCurrentWallpaper();
      expect(paused.single.transferPhase, SyncTransferPhase.pending);
      expect(paused.single.reason, 'paused_wifi_only');
      expect(controller.pausedForWifi, isTrue);
      expect(controller.lastError, isNull);
      expect(controller.hasPendingOutbox, isTrue);

      // Wi-Fi returns -> policy change auto-resumes and flushes pending outbox!
      network = 'wifi';
      controller.handleNetworkPolicyChanged();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(controller.pausedForWifi, isFalse);
      expect(controller.hasPendingOutbox, isFalse);
      expect(cloud.publishedEvents, hasLength(1));
    });

    test('LAN interface filters exclude link-local and virtual adapters', () {
      expect(isVirtualLanInterfaceName('vEthernet (WSL)'), isTrue);
      expect(isVirtualLanInterfaceName('docker0'), isTrue);
      expect(isVirtualLanInterfaceName('Tailscale'), isTrue);
      expect(isVirtualLanInterfaceName('Wi-Fi'), isFalse);
      expect(isVirtualLanInterfaceName('Ethernet'), isFalse);
      expect(isLinkLocalIpv4(InternetAddress('169.254.12.34')), isTrue);
      expect(isUsableLanIpv4(InternetAddress('169.254.12.34')), isFalse);
      expect(isUsableLanIpv4(InternetAddress('198.18.0.1')), isFalse);
      expect(isUsableLanIpv4(InternetAddress('192.168.1.42')), isTrue);
      expect(isPrivateLanIpv4(InternetAddress('192.168.1.42')), isTrue);
    });
  });

  testWidgets(
    'showLanPairingDialog wires initialPeer and WallpaperSyncPanel handles narrow layout & empty targets',
    (tester) async {
      HttpOverrides.global = null;
      late Directory widgetRoot;
      late _FakePairingController controller;
      late String sampleRequest;
      await tester.runAsync(() async {
        widgetRoot = await Directory.systemTemp.createTemp(
          'still-seamless-ui-',
        );
        final widgetPaths = PortablePaths.discover(root: widgetRoot.path);
        await widgetPaths.ensureLayout();
        final identity = await testLanIdentity(widgetPaths, 'a');
        sampleRequest = LanPairingMessage(
          kind: 'request',
          requestId: 'AAAAAAAAAAAAAAAAAAAAAA',
          peer: LanPeer(
            deviceId: 'ui-dev',
            name: 'UI Device',
            platform: 'windows',
            host: '127.0.0.1',
            httpPort: 48881,
            paired: false,
            receiveEnabled: true,
            online: true,
            lastSeenUtc: DateTime.now().toUtc(),
            certificatePem: identity.certificatePem,
            certificateSha256: identity.fingerprint,
          ),
          expiresAtUtc: DateTime.now().toUtc().add(const Duration(minutes: 4)),
        ).encode();
        controller = _FakePairingController(
          sampleRequest: sampleRequest,
          paths: widgetPaths,
          deviceId: 'ui-dev',
          assets: () => const [],
          currentDesktopAsset: () => null,
          importFile: ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async => throw UnimplementedError(),
          applySyncedDesktop: (
            a, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {},
          setFavorite: (a, f) async {},
          identityProvider: () async => identity,
          lanBindHost: '127.0.0.1',
          enableLanDiscovery: false,
        );
        await controller.initialize();
        await controller.setTargetMode(WallpaperSyncTargetMode.selectedDevices);
      });
      try {
        // 1. Responsive narrow width (< 520) + empty target hints.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: WallpaperSyncPanel(controller: controller),
                ),
              ),
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('wallpaper-sync-empty-targets')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // 2. showLanPairingDialog with initialPeer renders peer header & auto-creates request.
        final peer = LanPeer(
          deviceId: 'peer-1',
          name: 'Living Room Mac',
          platform: 'macos',
          host: '192.168.1.88',
          httpPort: 48888,
          paired: false,
          receiveEnabled: true,
          online: true,
          lastSeenUtc: DateTime.utc(2026, 11, 26),
        );
        final ctx = tester.element(find.byType(WallpaperSyncPanel));
        unawaited(showLanPairingDialog(ctx, controller, initialPeer: peer));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(controller.createRequestCalls, 1);
        expect(find.byKey(const ValueKey('lan-pair-error')), findsNothing);
        expect(
          find.byKey(const ValueKey('lan-pair-initial-peer')),
          findsOneWidget,
        );
        expect(find.text('192.168.1.88:48888'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-pair-copy')), findsOneWidget);

        Navigator.of(ctx).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
      } finally {
        await tester.runAsync(() async {
          await controller.suspend();
          controller.dispose();
          if (await widgetRoot.exists()) {
            await widgetRoot.delete(recursive: true);
          }
        });
      }
    },
  );
}

class _FakePairingController extends WallpaperSyncController {
  _FakePairingController({
    required this.sampleRequest,
    required super.paths,
    required super.deviceId,
    required super.assets,
    required super.currentDesktopAsset,
    required super.importFile,
    required super.applySyncedDesktop,
    required super.setFavorite,
    super.identityProvider,
    super.lanBindHost,
    super.enableLanDiscovery,
  });

  final String sampleRequest;
  int createRequestCalls = 0;

  @override
  Future<String> createLanPairingRequest() async {
    createRequestCalls++;
    return sampleRequest;
  }

  @override
  Future<void> cancelLanPairing(String requestId) async {}
}
