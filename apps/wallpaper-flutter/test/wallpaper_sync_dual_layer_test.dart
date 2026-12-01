import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/byos_storage.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/dispatcher.dart';
import 'package:still_desktop/features/wallpaper_sync/inbound_coordinator.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/models.dart';
import 'package:still_desktop/features/wallpaper_sync/peer_store.dart';
import 'package:still_desktop/features/wallpaper_sync/receiver.dart';
import 'package:still_desktop/features/wallpaper_sync/task_scope.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/sync/models.dart';

// Minimal valid 1x1 PNG bytes.
final _samplePngBytes = Uint8List.fromList(<int>[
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
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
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
]);

void main() {
  test('R2 presigned E2EE relay encrypts local-only wallpaper, never exposes plaintext to R2, and decrypts on receiver', () async {
    final root = await Directory.systemTemp.createTemp('still-r2-e2ee-');
    addTearDown(() => root.delete(recursive: true));
    final senderPaths = PortablePaths.discover(root: '${root.path}/sender');
    final receiverPaths = PortablePaths.discover(root: '${root.path}/receiver');
    await senderPaths.ensureLayout();
    await receiverPaths.ensureLayout();

    final pngFile = File('${root.path}/local-photo.png')
      ..writeAsBytesSync(_samplePngBytes);
    final plainSha = sha256.convert(_samplePngBytes).toString();

    // Mock R2 object storage HTTP server.
    final r2Objects = <String, Uint8List>{};
    final r2Server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => r2Server.close(force: true));
    r2Server.listen((req) async {
      final key = req.uri.path;
      if (req.method == 'PUT') {
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in req) {
          bytes.add(chunk);
        }
        r2Objects[key] = bytes.takeBytes();
        req.response.statusCode = HttpStatus.ok;
      } else if (req.method == 'GET') {
        final data = r2Objects[key];
        if (data == null) {
          req.response.statusCode = HttpStatus.notFound;
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = data.length;
          req.response.add(data);
        }
      } else {
        req.response.statusCode = HttpStatus.methodNotAllowed;
      }
      await req.response.close();
    });

    final fakeCloud = _FakePresignCloudAuth(
      deviceId: 'sender-pc',
      r2BaseUrl: 'http://127.0.0.1:${r2Server.port}',
      r2Objects: r2Objects,
    );
    final senderTransport = WallpaperSyncCloudTransport(auth: fakeCloud);
    final tasks = SyncTaskScope()..open();
    final lan = _unusedLan(senderPaths, 'sender-pc');

    final dispatcher = WallpaperSyncDispatcher(
      localDeviceId: 'sender-pc',
      lanTransport: lan,
      cloudTransport: senderTransport,
      tasks: tasks,
      registerToken: (_, __) {},
      unregisterToken: (_) {},
      onTransferUpdate: (_) {},
      onRetrySpec: (_, __) {},
      onError: (_) {},
      resolveOutgoingBlob: (_) async => pngFile,
      rememberOutgoingBlob: (_, __) {},
      byosConfigProvider: () =>
          const ByosStorageConfig(e2eePassphrase: 'my-secret-passphrase'),
      tempDirectory: senderPaths.temporary,
      clock: DateTime.now,
    );

    final asset = _localAsset(
      id: 'local-1',
      title: 'Private Photo',
      assetPath: pngFile.path,
      contentHash: plainSha,
      favorite: true,
    );
    final event = await dispatcher.buildEvent(
      assets: [asset],
      intent: WallpaperSyncIntent.collectionCopy,
      targetMode: WallpaperSyncTargetMode.allAuthorized,
      targetDeviceIds: const [],
      targetGroupIds: const [],
    );

    final record = await dispatcher.dispatchCloud(event);
    expect(record.transferPhase, SyncTransferPhase.receivedVerified);
    expect(r2Objects.length, 1);

    // Verify R2 NEVER received plaintext PNG bytes or plaintext SHA-256!
    final storedKey = r2Objects.keys.single;
    final storedCipher = r2Objects.values.single;
    expect(storedKey, isNot(contains(plainSha)));
    expect(
      storedCipher.take(8).toList(),
      isNot(_samplePngBytes.take(8).toList()),
    );
    expect(fakeCloud.publishedEvents, hasLength(1));
    final publishedItem = fakeCloud.publishedEvents.single.items.single;
    expect(publishedItem.blobStorage, 'r2_relay');
    expect(publishedItem.e2ee, isNotNull);
    expect(publishedItem.e2ee!.requiresPassphrase, isTrue);
    expect(publishedItem.e2ee!.keyB64, isNull);

    // Now receiver downloads from R2, decrypts with matching passphrase, and verifies plaintext PNG!
    final receiverCloud = fakeCloud.forDevice('receiver-pc');
    final receiverTransport = WallpaperSyncCloudTransport(auth: receiverCloud);
    final importedBytes = <Uint8List>[];
    var persistedState = const WallpaperSyncPersistedState();
    final receiverTasks = SyncTaskScope()..open();
    final receiver = WallpaperSyncReceiver(
      paths: receiverPaths,
      localDeviceId: 'receiver-pc',
      isPluginEnabled: () => true,
      isReceiveEnabled: () => true,
      isAutoApplyLiveEnabled: () => true,
      listLocalAssets: () => const [],
      lastManualApplyUtc: () => null,
      lastAppliedSyncUtc: () => null,
      hasProcessedEvent: (id) => persistedState.hasProcessedEvent(id),
      markEventProcessed: (id, {appliedSyncAtUtc}) async {
        persistedState = persistedState.recordProcessedEvent(
          id,
          appliedSyncAtUtc: appliedSyncAtUtc,
        );
      },
      importSyncedFile:
          ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async {
            importedBytes.add(await File(filePath).readAsBytes());
            return _localAsset(
              id: 'imported-1',
              title: metadata.title,
              assetPath: filePath,
              contentHash: sha256,
              favorite: favorite,
            );
          },
      applySyncedDesktop: (
        _, {
        required eventId,
        required sentAtUtc,
        required checkAdmission,
      }) async {},
      setAssetFavorite: (_, __) async {},
    );

    final inbound = WallpaperSyncInboundCoordinator(
      tasks: receiverTasks,
      receiver: receiver,
      cloud: receiverTransport,
      state: () => persistedState,
      persistInbox:
          ({required scope, required cursor, required entries}) async {
            persistedState = persistedState.copyWith(
              cloudInboxScope: scope,
              cloudEventCursor: cursor,
              cloudInbox: entries,
            );
          },
      canReceive: () => true,
      registerToken: (_, __) {},
      unregisterToken: (_) {},
      byosConfigProvider: () =>
          const ByosStorageConfig(e2eePassphrase: 'my-secret-passphrase'),
      tempDirectory: receiverPaths.temporary,
    );

    final outcome = await inbound.pollCloud();
    expect(outcome.receivedEvents, isTrue);
    expect(importedBytes, hasLength(1));
    expect(importedBytes.single, _samplePngBytes);
    expect(fakeCloud.ackedEvents, contains(event.eventId));
  });

  test('BYOS WebDAV bypasses R2 relay completely and transfers encrypted local wallpaper', () async {
    final root = await Directory.systemTemp.createTemp('still-byos-e2e-');
    addTearDown(() => root.delete(recursive: true));
    final senderPaths = PortablePaths.discover(root: '${root.path}/sender');
    final receiverPaths = PortablePaths.discover(root: '${root.path}/receiver');
    await senderPaths.ensureLayout();
    await receiverPaths.ensureLayout();

    final pngFile = File('${root.path}/local-byos.png')
      ..writeAsBytesSync(_samplePngBytes);
    final plainSha = sha256.convert(_samplePngBytes).toString();

    final webdavStore = <String, Uint8List>{};
    final webdavServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => webdavServer.close(force: true));
    webdavServer.listen((req) async {
      final path = req.uri.path;
      switch (req.method) {
        case 'MKCOL':
          req.response.statusCode = HttpStatus.created;
        case 'HEAD':
          req.response.statusCode = webdavStore.containsKey(path)
              ? HttpStatus.ok
              : HttpStatus.notFound;
        case 'PUT':
          final b = BytesBuilder(copy: false);
          await for (final c in req) {
            b.add(c);
          }
          webdavStore[path] = b.takeBytes();
          req.response.statusCode = HttpStatus.created;
        case 'GET':
          final d = webdavStore[path];
          if (d == null) {
            req.response.statusCode = HttpStatus.notFound;
          } else {
            req.response.statusCode = HttpStatus.ok;
            req.response.contentLength = d.length;
            req.response.add(d);
          }
        default:
          req.response.statusCode = HttpStatus.ok;
      }
      await req.response.close();
    });

    final byosCfg = ByosStorageConfig(
      kind: ByosStorageKind.webdav,
      endpointUrl: 'http://127.0.0.1:${webdavServer.port}/dav',
      username: 'u',
      secret: 'p',
      prefix: 'still-blobs',
      allowInsecurePrivateNetwork: true,
    );

    final r2Objects = <String, Uint8List>{};
    final fakeCloud = _FakePresignCloudAuth(
      deviceId: 'sender-pc',
      r2BaseUrl: 'http://127.0.0.1:1',
      r2Objects: r2Objects,
    );
    final dispatcher = WallpaperSyncDispatcher(
      localDeviceId: 'sender-pc',
      lanTransport: _unusedLan(senderPaths, 'sender-pc'),
      cloudTransport: WallpaperSyncCloudTransport(auth: fakeCloud),
      tasks: SyncTaskScope()..open(),
      registerToken: (_, __) {},
      unregisterToken: (_) {},
      onTransferUpdate: (_) {},
      onRetrySpec: (_, __) {},
      onError: (_) {},
      resolveOutgoingBlob: (_) async => pngFile,
      rememberOutgoingBlob: (_, __) {},
      byosConfigProvider: () => byosCfg,
      tempDirectory: senderPaths.temporary,
      clock: DateTime.now,
    );

    final event = await dispatcher.buildEvent(
      assets: [
        _localAsset(
          id: 'local-byos',
          title: 'NAS Photo',
          assetPath: pngFile.path,
          contentHash: plainSha,
          favorite: true,
        ),
      ],
      intent: WallpaperSyncIntent.collectionCopy,
      targetMode: WallpaperSyncTargetMode.allAuthorized,
      targetDeviceIds: const [],
      targetGroupIds: const [],
    );

    final record = await dispatcher.dispatchCloud(event);
    expect(record.transferPhase, SyncTransferPhase.receivedVerified);
    // R2 was NOT touched at all; WebDAV received the encrypted blob!
    expect(r2Objects, isEmpty);
    expect(webdavStore.length, 1);
    expect(fakeCloud.publishedEvents.single.items.single.blobStorage, 'byos');

    final importedBytes = <Uint8List>[];
    var persistedState = const WallpaperSyncPersistedState();
    final inbound = WallpaperSyncInboundCoordinator(
      tasks: SyncTaskScope()..open(),
      receiver: WallpaperSyncReceiver(
        paths: receiverPaths,
        localDeviceId: 'receiver-pc',
        isPluginEnabled: () => true,
        isReceiveEnabled: () => true,
        isAutoApplyLiveEnabled: () => true,
        listLocalAssets: () => const [],
        lastManualApplyUtc: () => null,
        lastAppliedSyncUtc: () => null,
        hasProcessedEvent: (id) => persistedState.hasProcessedEvent(id),
        markEventProcessed: (id, {appliedSyncAtUtc}) async {
          persistedState = persistedState.recordProcessedEvent(
            id,
            appliedSyncAtUtc: appliedSyncAtUtc,
          );
        },
        importSyncedFile:
            ({
              required filePath,
              required sha256,
              required metadata,
              required favorite,
            }) async {
              importedBytes.add(await File(filePath).readAsBytes());
              return _localAsset(
                id: 'imported-byos',
                title: metadata.title,
                assetPath: filePath,
                contentHash: sha256,
                favorite: favorite,
              );
            },
        applySyncedDesktop: (
          _, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setAssetFavorite: (_, __) async {},
      ),
      cloud: WallpaperSyncCloudTransport(
        auth: fakeCloud.forDevice('receiver-pc'),
      ),
      state: () => persistedState,
      persistInbox:
          ({required scope, required cursor, required entries}) async {
            persistedState = persistedState.copyWith(
              cloudInboxScope: scope,
              cloudEventCursor: cursor,
              cloudInbox: entries,
            );
          },
      canReceive: () => true,
      registerToken: (_, __) {},
      unregisterToken: (_) {},
      byosConfigProvider: () => byosCfg,
      tempDirectory: receiverPaths.temporary,
    );

    final outcome = await inbound.pollCloud();
    expect(outcome.receivedEvents, isTrue);
    expect(importedBytes.single, _samplePngBytes);
  });
}

WallpaperAsset _localAsset({
  required String id,
  required String title,
  required String assetPath,
  required String contentHash,
  required bool favorite,
}) => WallpaperAsset(
  id: id,
  title: title,
  assetPath: assetPath,
  sourceUri: '',
  source: WallpaperSource.local,
  sourceDetail: 'Local folder',
  width: 1,
  height: 1,
  fileSize: '${_samplePngBytes.length} B',
  author: 'Me',
  license: 'Local',
  palette: const [],
  contentHash: contentHash,
  favorite: favorite,
);

LanTransport _unusedLan(PortablePaths paths, String deviceId) => LanTransport(
  localDeviceId: deviceId,
  localName: () => deviceId,
  localPlatform: 'test',
  isReceiveEnabled: () => false,
  pairedPeers: () => const [],
  onPeerPaired: (_) async {},
  onPeerUnpaired: (_) async {},
  identityProvider: () async => throw UnimplementedError(),
  bindLocalIdentity: (_) async {},
  store: WallpaperSyncPeerStore(paths: paths),
  onEventReceived: (_, __) async => throw UnimplementedError(),
  resolveBlobFile: (_) async => null,
  onAckReceived: (_) async {},
);

class _FakePresignCloudAuth
    implements WallpaperSyncCloudAuth, WallpaperSyncCloudCapabilities {
  _FakePresignCloudAuth({
    required this.deviceId,
    required this.r2BaseUrl,
    required this.r2Objects,
    List<WallpaperSyncEvent>? publishedEvents,
    Set<String>? confirmedShas,
    Set<String>? ackedEvents,
  }) : publishedEvents = publishedEvents ?? [],
       confirmedShas = confirmedShas ?? {},
       ackedEvents = ackedEvents ?? {};

  @override
  final String deviceId;
  final String r2BaseUrl;
  final Map<String, Uint8List> r2Objects;
  final List<WallpaperSyncEvent> publishedEvents;
  final Set<String> confirmedShas;
  final Set<String> ackedEvents;

  _FakePresignCloudAuth forDevice(String otherDevice) => _FakePresignCloudAuth(
    deviceId: otherDevice,
    r2BaseUrl: r2BaseUrl,
    r2Objects: r2Objects,
    publishedEvents: publishedEvents,
    confirmedShas: confirmedShas,
    ackedEvents: ackedEvents,
  );

  @override
  bool get signedIn => true;
  @override
  Uri get cloudBaseUrl => Uri.parse('https://cloud.test');
  @override
  List<SyncDevice> get devices => const [];
  @override
  bool get cloudBlobRelaySupported => true;
  @override
  String get cloudBlobRelayMode => 'r2_presigned';
  @override
  int? get cloudBlobTtlHours => 72;
  @override
  bool get cloudSyncEntitled => true;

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
    if (method == 'POST' && path.endsWith('/presign-upload')) {
      final sha = path.split('/')[4];
      return _json(200, {
        'alreadyExists': confirmedShas.contains(sha),
        'sha256': sha,
        'mimeType': jsonBody!['mimeType'],
        'byteSize': jsonBody['byteSize'],
        'uploadUrl': '$r2BaseUrl/relay/$sha',
        'method': 'PUT',
        'headers': {
          'content-type': jsonBody['mimeType'],
          'content-length': '${jsonBody['byteSize']}',
        },
        'expiresInSeconds': 300,
      });
    }
    if (method == 'POST' && path.endsWith('/confirm')) {
      final sha = path.split('/')[4];
      confirmedShas.add(sha);
      return _json(201, {
        'sha256': sha,
        'mimeType': jsonBody!['mimeType'],
        'byteSize': jsonBody['byteSize'],
      });
    }
    if (method == 'GET' && path.endsWith('/presign-download')) {
      final sha = path.split('/')[4];
      return _json(200, {
        'sha256': sha,
        'downloadUrl': '$r2BaseUrl/relay/$sha',
        'mimeType': 'application/octet-stream',
        'byteSize': r2Objects['/relay/$sha']?.length ?? 0,
        'expiresInSeconds': 300,
      });
    }
    if (method == 'POST' && path == '/v1/wallpaper-sync/events') {
      final event = WallpaperSyncEvent.fromJson(jsonBody!);
      publishedEvents.add(event);
      return _json(200, {
        'sequence': publishedEvents.length,
        'eventId': event.eventId,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      });
    }
    if (method == 'GET' && path == '/v1/wallpaper-sync/events') {
      final cursor = int.tryParse(query?['cursor'] ?? '0') ?? 0;
      final events = [
        for (var i = cursor; i < publishedEvents.length; i++)
          if (publishedEvents[i].originDeviceId != deviceId)
            {
              ...publishedEvents[i].toJson(),
              'sequence': i + 1,
              'payload': {
                'schemaVersion': publishedEvents[i].schemaVersion,
                'items': publishedEvents[i].items
                    .map((item) => item.toJson())
                    .toList(),
              },
            },
      ];
      return _json(200, {
        'events': events,
        'cursor': publishedEvents.length,
        'hasMore': false,
      });
    }
    if (method == 'POST' && path.endsWith('/ack')) {
      final eventId = path.split('/')[4];
      ackedEvents.add(eventId);
      return _json(200, {'eventId': eventId});
    }
    return _json(404, {
      'error': {'code': 'not_found'},
    });
  }

  CloudHttpResponse _json(int status, Map<String, Object?> body) =>
      CloudHttpResponse(
        statusCode: status,
        headers: const {'content-type': 'application/json'},
        bodyBytes: utf8.encode(jsonEncode(body)),
      );
}
