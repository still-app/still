import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_auth.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_client.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_identity.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';

import 'support/lan_tls_fixture.dart';

class _Device {
  _Device(this.root, this.id, this.fixture, this.clock) {
    paths = PortablePaths.discover(root: root.path);
    controller = WallpaperSyncController(
      paths: paths,
      deviceId: id,
      deviceName: 'Device $id',
      assets: () => assets,
      currentDesktopAsset: () => null,
      importFile: ({
        required filePath,
        required sha256,
        required metadata,
        required favorite,
      }) async => throw StateError('Not importing'),
      applySyncedDesktop: (
        asset, {
        required eventId,
        required sentAtUtc,
        required checkAdmission,
      }) async => throw StateError('No actual desktop'),
      setFavorite: (a, favorite) async {},
      identityProvider: () async =>
          identity ??= await testLanIdentity(paths, fixture),
      enableLanDiscovery: false,
      lanBindHost: '127.0.0.1',
      clock: clock,
    );
  }
  final Directory root;
  final String id, fixture;
  final DateTime Function() clock;
  late final PortablePaths paths;
  late final WallpaperSyncController controller;
  LanTlsIdentity? identity;
  final List<WallpaperAsset> assets = [];
  Future<void> start() async {
    await controller.initialize();
    await controller.setLanEnabled(true);
  }

  Future<void> close() async {
    await controller.suspend();
    controller.dispose();
    await root.delete(recursive: true);
  }
}

void main() {
  late DateTime now;
  late _Device a, b, c;
  setUp(() async {
    HttpOverrides.global = null;
    now = DateTime.now().toUtc();
    a = _Device(
      await Directory.systemTemp.createTemp('still-tls-a-'),
      'a',
      'a',
      () => now,
    );
    b = _Device(
      await Directory.systemTemp.createTemp('still-tls-b-'),
      'b',
      'b',
      () => now,
    );
    c = _Device(
      await Directory.systemTemp.createTemp('still-tls-c-'),
      'c',
      'c',
      () => now,
    );
    await a.start();
    await b.start();
    await c.start();
  });
  tearDown(() async {
    await a.close();
    await b.close();
    await c.close();
  });
  Future<String> invitation() async => b.controller.acceptLanPairingRequest(
    await a.controller.createLanPairingRequest(),
  );

  test('anonymous TLS cannot probe media; plaintext HTTP has no fallback', () async {
    final text = await invitation();
    final peer = LanPairingMessage.parse(text, now).peer;
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..badCertificateCallback = (cert, _, _) =>
          sha256Hex(cert.der) == peer.certificateSha256;
    try {
      final request = await client.getUrl(
        Uri.parse(
          'https://127.0.0.1:${b.controller.lanPort}/v2/lan/blobs/${'0' * 64}',
        ),
      );
      final response = await request.close();
      expect(response.statusCode, 403);
      await response.drain<void>();
      await expectLater(() async {
        final plain = await client.getUrl(
          Uri.parse('http://127.0.0.1:${b.controller.lanPort}/v1/lan/hello'),
        );
        await (await plain.close()).drain<void>();
      }(), throwsA(anyOf(isA<HttpException>(), isA<SocketException>())));
    } finally {
      client.close(force: true);
    }
  });

  test('confirmation is bound to requesting certificate; stolen invite cannot authenticate', () async {
    final text = await invitation();
    await expectLater(
      c.controller.completeLanPairing(text),
      throwsA(isA<LanTransportException>()),
    );
    final parsed = LanPairingMessage.parse(text, now);
    final intruder = LanHttpClient(identity: () => c.identity!);
    try {
      await expectLater(
        intruder.jsonRequest(
          peer: parsed.peer,
          method: 'POST',
          path: '/v2/lan/pair/confirm',
          body: {'requestId': parsed.requestId, 'token': parsed.token},
        ),
        throwsA(
          anyOf(
            isA<HandshakeException>(),
            isA<HttpException>(),
            isA<SocketException>(),
          ),
        ),
      );
      expect(b.controller.lanPeers.where((p) => p.paired), isEmpty);
    } finally {
      intruder.abortAll();
    }
  });

  test('wrong server identity cannot terminate a pinned connection', () async {
    final text = await invitation();
    final peer = LanPairingMessage.parse(text, now).peer;
    var requests = 0;
    final fake = await HttpServer.bindSecure(
      '127.0.0.1',
      0,
      c.identity!.context(),
    );
    fake.listen((request) async {
      requests++;
      await request.response.close();
    }, onError: (Object _) {});
    final client = LanHttpClient(identity: () => a.identity!);
    try {
      await expectLater(
        client.jsonRequest(
          peer: peer.copyWith(httpPort: fake.port),
          method: 'GET',
          path: '/v2/lan/pair/status',
        ),
        throwsA(isA<HandshakeException>()),
      );
      expect(requests, 0);
    } finally {
      client.abortAll();
      await fake.close(force: true);
    }
  });

  test(
    'real wallpaper blob handler encrypts bytes across a transparent proxy',
    () async {
      final text = await invitation();
      final peer = await a.controller.completeLanPairing(text);
      const marker = 'PRIVATE_WALLPAPER_PIXELS_5d2d1cbbd3a246c4';
      final pixels = <int>[
        137,
        80,
        78,
        71,
        13,
        10,
        26,
        10,
        ...utf8.encode(marker * 100),
      ];
      final source = await File('${b.root.path}/wallpaper.png')
          .writeAsBytes(pixels);
      final hash = sha256Hex(pixels);
      b.assets.add(
        WallpaperAsset(
          id: 'blob',
          title: 'Private photo',
          assetPath: source.path,
          sourceUri: '',
          source: WallpaperSource.local,
          sourceDetail: 'local',
          width: 1,
          height: 1,
          fileSize: '4 KB',
          author: '',
          license: '',
          palette: const [],
          contentHash: hash,
        ),
      );
      final wire = <int>[];
      final sockets = <Socket>[];
      final proxy = await ServerSocket.bind('127.0.0.1', 0);
      proxy.listen((front) async {
        final back = await Socket.connect('127.0.0.1', b.controller.lanPort!);
        sockets.addAll([front, back]);
        front.listen(
          (bytes) {
            wire.addAll(bytes);
            back.add(bytes);
          },
          onDone: back.destroy,
          onError: (Object _) {},
        );
        back.listen(
          (bytes) {
            wire.addAll(bytes);
            front.add(bytes);
          },
          onDone: () => front.destroy(),
          onError: (Object _) {},
        );
      });
      final client = LanHttpClient(identity: () => a.identity!);
      final received = File('${a.root.path}/received.png');
      final sink = received.openWrite();
      try {
        await client.downloadBlob(
          peer: peer.copyWith(httpPort: proxy.port),
          sha256: hash,
          sink: sink,
        );
        await sink.flush();
        await sink.close();
        expect(await received.readAsBytes(), pixels);
        expect(latin1.decode(wire), isNot(contains(marker)));
        expect(wire.length, greaterThan(pixels.length));
      } finally {
        await sink.close();
        client.abortAll();
        for (final socket in sockets) {
          socket.destroy();
        }
        await proxy.close();
      }
    },
  );

  test('expired and cancelled invitations never grant a peer', () async {
    final first = await invitation();
    now = now.add(const Duration(minutes: 6));
    await expectLater(
      a.controller.completeLanPairing(first),
      throwsFormatException,
    );
    final second = await invitation();
    final parsed = LanPairingMessage.parse(second, now);
    await b.controller.cancelLanPairing(parsed.requestId);
    await expectLater(
      a.controller.completeLanPairing(second),
      throwsA(
        anyOf(
          isA<HandshakeException>(),
          isA<HttpException>(),
          isA<SocketException>(),
        ),
      ),
    );
    expect(b.controller.lanPeers.where((p) => p.paired), isEmpty);
  });

  test('consumed invitation rejects replay; lost success recovers through authenticated status', () async {
    final text = await invitation();
    final parsed = LanPairingMessage.parse(text, now);
    final raw = LanHttpClient(identity: () => a.identity!);
    try {
      final body = {'requestId': parsed.requestId, 'token': parsed.token};
      await raw.jsonRequest(
        peer: parsed.peer,
        method: 'POST',
        path: '/v2/lan/pair/confirm',
        body: body,
      );
      await expectLater(
        raw.jsonRequest(
          peer: parsed.peer,
          method: 'POST',
          path: '/v2/lan/pair/confirm',
          body: body,
        ),
        throwsA(
          isA<LanTransportException>().having(
            (e) => e.code,
            'code',
            'invitation_used',
          ),
        ),
      );
      // A never saw the first response and still has its durable request.
      final recovered = await a.controller.completeLanPairing(text);
      expect(recovered.paired, isTrue);
      expect(
        a.controller.lanPeers.single.certificateSha256,
        b.identity!.fingerprint,
      );
      expect(
        b.controller.lanPeers.single.certificateSha256,
        a.identity!.fingerprint,
      );
    } finally {
      raw.abortAll();
    }
  });

  test(
    'unpair revokes both peers and the old certificate cannot probe images',
    () async {
      final text = await invitation();
      final peer = await a.controller.completeLanPairing(text);
      await a.controller.unpairLanPeer('b');
      expect(a.controller.lanPeers.where((p) => p.paired), isEmpty);
      expect(b.controller.lanPeers.where((p) => p.paired), isEmpty);
      final stale = LanHttpClient(identity: () => a.identity!);
      try {
        await expectLater(
          stale.jsonRequest(
            peer: peer,
            method: 'GET',
            path: '/v2/lan/blobs/${'0' * 64}',
          ),
          throwsA(
            anyOf(
              isA<HandshakeException>(),
              isA<HttpException>(),
              isA<SocketException>(),
              isA<LanTransportException>(),
            ),
          ),
        );
      } finally {
        stale.abortAll();
      }
    },
  );

  test(
    'legacy weak peer migrates to repair state without retaining its secret',
    () async {
      await a.controller.suspend();
      final legacy = {
        'schemaVersion': 1,
        'peers': [
          {
            'deviceId': 'old',
            'name': 'Old laptop',
            'platform': 'windows',
            'host': '127.0.0.1',
            'httpPort': 12345,
            'paired': true,
            'sharedSecret': 'weak-six-digit-derived-value',
            'lastSeenUtc': now.toIso8601String(),
          },
        ],
      };
      await File(a.controller.store.peersFilePath)
          .writeAsString(jsonEncode(legacy));
      await a.controller.resume();
      expect(a.controller.lanPeers.single.paired, isFalse);
      expect(a.controller.lanPeers.single.needsRepair, isTrue);
      expect(a.controller.lanPeers.single.name, 'Old laptop');
      expect(
        await File(a.controller.store.peersFilePath).readAsString(),
        isNot(contains('sharedSecret')),
      );
    },
  );
  test(
    'restored peer metadata without local identity requires re-pairing',
    () async {
      final text = await invitation();
      await a.controller.completeLanPairing(text);
      await a.controller.suspend();
      await File(
        '${a.paths.permissions}/wallpaper-sync-identity-v2/certificate.pem',
      ).delete();
      await a.controller.resume();
      expect(a.controller.lanPeers.single.paired, isFalse);
      expect(a.controller.lanPeers.single.needsRepair, isTrue);
      expect(a.controller.lanPeers.single.name, 'Device b');
    },
  );
  test(
    'maintenance reload cannot reuse a pending invitation excluded by restore',
    () async {
      final text = await invitation();
      await b.controller.suspend();
      await File(b.controller.store.pairingFilePath).delete();
      await b.controller.resume();
      await expectLater(
        a.controller.completeLanPairing(text),
        throwsA(
          anyOf(
            isA<HandshakeException>(),
            isA<HttpException>(),
            isA<SocketException>(),
          ),
        ),
      );
      expect(b.controller.lanPeers.where((p) => p.paired), isEmpty);
    },
  );
}
