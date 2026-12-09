import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_auth.dart';
import 'package:still_desktop/features/wallpaper_sync/models.dart';
import 'package:still_desktop/features/wallpaper_sync/receiver.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/sync/models.dart';

final _bytes = <int>[137, 80, 78, 71, 13, 10, 26, 10];
final _hash = sha256Hex(_bytes);
final _sent = DateTime.utc(2026, 11, 26, 10);
WallpaperAsset _asset() => WallpaperAsset(
  id: 'a',
  title: 'a',
  assetPath: 'unused',
  sourceUri: '',
  source: WallpaperSource.local,
  sourceDetail: 'local',
  width: 1,
  height: 1,
  fileSize: '8 B',
  author: '',
  license: '',
  palette: const [],
  contentHash: _hash,
);
WallpaperSyncEvent _event() => WallpaperSyncEvent(
  eventId: 'e1',
  originDeviceId: 'remote',
  sentAtUtc: _sent,
  intent: WallpaperSyncIntent.liveDesktop,
  targetMode: WallpaperSyncTargetMode.allAuthorized,
  items: [
    SyncWallpaperItem(
      sha256: _hash,
      bytes: 8,
      mimeType: 'image/png',
      width: 1,
      height: 1,
      favorite: false,
      metadata: const SyncWallpaperMetadata(
        title: 't',
        author: 'a',
        license: 'l',
        sourceLabel: 'test',
      ),
    ),
  ],
);

class _Cloud implements WallpaperSyncCloudAuth, WallpaperSyncAccountScope {
  @override
  bool signedIn = true;
  @override
  Uri? cloudBaseUrl = Uri.parse('https://unused.invalid');
  @override
  String deviceId = 'local';
  @override
  List<SyncDevice> devices = const [];
  @override
  String wallpaperSyncAccountScope = 'account-A';
  final cursors = <int>[];
  final acks = <Map<String, Object?>>[];
  int downloads = 0, failDownloads = 0, failAcks = 0;
  bool poison = false;
  Completer<void>? pollGate;
  final pollStarted = Completer<void>();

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
    var status = 200;
    Object? body = {};
    if (path.endsWith('/events') && method == 'GET') {
      final cursor = int.parse(query!['cursor']!);
      cursors.add(cursor);
      if (!pollStarted.isCompleted) pollStarted.complete();
      if (pollGate != null) await pollGate!.future;
      body = {
        'cursor': 1,
        'hasMore': false,
        'events': cursor == 0
            ? [
                {..._event().toJson(), if (poison) 'items': <Object?>[]},
              ]
            : <Object?>[],
      };
    } else if (path.contains('/blobs/')) {
      downloads++;
      if (failDownloads-- > 0) {
        status = 503;
      } else {
        responseSink!.add(_bytes);
        body = null;
      }
    } else if (path.endsWith('/ack')) {
      acks.add(jsonBody!);
      if (failAcks-- > 0) status = 503;
    }
    return CloudHttpResponse(
      statusCode: status,
      headers: const {},
      bodyBytes: body == null ? const [] : utf8.encode(jsonEncode(body)),
    );
  }
}

class _Fixture {
  _Fixture(this.root, {this.cloud})
    : paths = PortablePaths.discover(root: root.path);
  final Directory root;
  final PortablePaths paths;
  final _Cloud? cloud;
  bool receive = true, enabled = true;
  DateTime? manual;
  int imports = 0, applies = 0;
  final processed = <String>{};
  void Function()? beforeNative;
  final assets = <WallpaperAsset>[];

  WallpaperSyncController controller() => WallpaperSyncController(
    paths: paths,
    deviceId: 'local',
    assets: () => assets,
    currentDesktopAsset: () => null,
    importFile: import,
    applySyncedDesktop: apply,
    setFavorite: (a, f) async {},
    cloudAuth: cloud,
    enableLanDiscovery: false,
  );

  WallpaperSyncReceiver receiver() => WallpaperSyncReceiver(
    paths: paths,
    localDeviceId: 'local',
    isPluginEnabled: () => enabled,
    isReceiveEnabled: () => receive,
    isAutoApplyLiveEnabled: () => true,
    listLocalAssets: () => assets,
    lastManualApplyUtc: () => manual,
    lastAppliedSyncUtc: () => null,
    hasProcessedEvent: processed.contains,
    markEventProcessed: (id, {appliedSyncAtUtc}) async => processed.add(id),
    importSyncedFile: import,
    applySyncedDesktop: apply,
    setAssetFavorite: (a, f) async {},
  );

  Future<WallpaperAsset> import({
    required String filePath,
    required String sha256,
    required SyncWallpaperMetadata metadata,
    required bool favorite,
  }) async {
    imports++;
    final value = _asset();
    assets.add(value);
    return value;
  }

  Future<void> apply(
    WallpaperAsset a, {
    required String eventId,
    required DateTime sentAtUtc,
    required void Function() checkAdmission,
  }) async {
    beforeNative?.call();
    checkAdmission();
    applies++;
  }

  Future<Map> savedState() async => jsonDecode(
    await File('${paths.sync}/wallpaper-sync-state.json').readAsString(),
  ) as Map;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(
    () async =>
        root = await Directory.systemTemp.createTemp('still-sync-inbound-'),
  );
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test(
    'new manual wallpaper during download supersedes remote before import',
    () async {
      final f = _Fixture(root);
      final receipt = await f.receiver().handleEvent(
        event: _event(),
        transport: SyncTransportKind.cloud,
        sourceLabel: 'fixture',
        downloadBlob: (item, sink, progress, token) async {
          f.manual = _sent.add(const Duration(minutes: 1));
          sink.add(_bytes);
        },
      );
      expect(f.imports, 0);
      expect(f.applies, 0);
      expect(receipt.applyState, SyncApplyPhase.skippedManualOverride);
      expect(f.processed, {'e1'});
    },
  );

  for (final togglePlugin in [false, true]) {
    test(
      'closing ${togglePlugin ? 'plugin' : 'receive'} during download prevents side effects',
      () async {
        final f = _Fixture(root);
        final receipt = await f.receiver().handleEvent(
          event: _event(),
          transport: SyncTransportKind.cloud,
          sourceLabel: 'fixture',
          downloadBlob: (item, sink, progress, token) async {
            if (togglePlugin) {
              f.enabled = false;
            } else {
              f.receive = false;
            }
            sink.add(_bytes);
          },
        );
        expect(f.imports, 0);
        expect(f.applies, 0);
        expect(f.processed, isEmpty);
        expect(receipt.transferState, SyncTransferPhase.cancelled);
      },
    );
  }

  test(
    'same admission is checked when queued native setter actually executes',
    () async {
      final f = _Fixture(root)..beforeNative = null;
      f.beforeNative = () => f.manual = _sent.add(const Duration(minutes: 1));
      final receipt = await f.receiver().handleEvent(
        event: _event(),
        transport: SyncTransportKind.cloud,
        sourceLabel: 'fixture',
        downloadBlob: (item, sink, progress, token) async => sink.add(_bytes),
      );
      expect(f.imports, 1);
      expect(f.applies, 0);
      expect(receipt.applyState, SyncApplyPhase.skippedManualOverride);
    },
  );

  test(
    '503 is durably pending and survives controller restart before retry',
    () async {
      final cloud = _Cloud()..failDownloads = 1;
      final f = _Fixture(root, cloud: cloud);
      final first = f.controller();
      await first.initialize();
      await first.setCloudEnabled(true);
      await first.pollCloudNow();
      expect(cloud.acks, isEmpty);
      expect(cloud.downloads, 1);
      expect((await f.savedState())['cloudEventCursor'], 1);
      expect((await f.savedState())['cloudInbox'], hasLength(1));
      await first.suspend();
      first.dispose();
      final restarted = f.controller();
      await restarted.initialize();
      await restarted.pollCloudNow();
      expect(cloud.downloads, 2);
      expect(f.applies, 1);
      expect(cloud.acks.single['applyState'], 'applied');
      expect((await f.savedState())['cloudInbox'], isEmpty);
      await restarted.suspend();
      restarted.dispose();
    },
  );

  test(
    'ACK failure survives restart and never repeats successful native apply',
    () async {
      final cloud = _Cloud()..failAcks = 1;
      final f = _Fixture(root, cloud: cloud);
      final first = f.controller();
      await first.initialize();
      await first.setCloudEnabled(true);
      await first.pollCloudNow();
      expect(f.applies, 1);
      expect(
        ((await f.savedState())['cloudInbox'] as List)
            .single['receipt']['applyState'],
        'applied',
      );
      await first.suspend();
      first.dispose();
      final restarted = f.controller();
      await restarted.initialize();
      await restarted.pollCloudNow();
      expect(f.applies, 1);
      expect(cloud.downloads, 1);
      expect(cloud.acks, hasLength(2));
      expect(cloud.acks.last['applyState'], 'applied');
      await restarted.suspend();
      restarted.dispose();
    },
  );

  test(
    'suspend waits for pending poll and no late cursor/ACK write escapes',
    () async {
      final cloud = _Cloud()..pollGate = Completer<void>();
      final f = _Fixture(root, cloud: cloud);
      final controller = f.controller();
      await controller.initialize();
      await controller.setCloudEnabled(true);
      final polling = controller.pollCloudNow();
      await cloud.pollStarted.future;
      var suspended = false;
      final stopping = controller.suspend().then((_) => suspended = true);
      await Future<void>.delayed(Duration.zero);
      expect(suspended, false);
      cloud.pollGate!.complete();
      await polling;
      await stopping;
      expect((await f.savedState())['cloudEventCursor'], 0);
      expect(cloud.acks, isEmpty);
      expect(f.applies, 0);
      controller.dispose();
    },
  );

  test(
    'poison event gets a terminal rejection without wedging cursor',
    () async {
      final cloud = _Cloud()..poison = true;
      final f = _Fixture(root, cloud: cloud);
      final controller = f.controller();
      await controller.initialize();
      await controller.setCloudEnabled(true);
      await controller.pollCloudNow();
      await controller.pollCloudNow();
      expect(cloud.downloads, 0);
      expect(f.applies, 0);
      expect(cloud.acks.single['reason'], 'invalid_event_payload');
      expect((await f.savedState())['cloudInbox'], isEmpty);
      expect(cloud.cursors, [0, 1]);
      await controller.suspend();
      controller.dispose();
    },
  );

  test(
    'account changes cannot commit a late poll into the next account inbox',
    () async {
      final cloud = _Cloud()..pollGate = Completer<void>();
      final f = _Fixture(root, cloud: cloud);
      final controller = f.controller();
      await controller.initialize();
      await controller.setCloudEnabled(true);
      final polling = controller.pollCloudNow();
      await cloud.pollStarted.future;
      cloud.wallpaperSyncAccountScope = 'account-B';
      cloud.pollGate!.complete();
      await polling;
      expect((await f.savedState())['cloudEventCursor'], 0);
      expect(f.applies, 0);
      expect(cloud.acks, isEmpty);
      cloud.pollGate = null;
      await controller.pollCloudNow();
      expect((await f.savedState())['cloudInboxScope'], 'account-B');
      expect(cloud.cursors, [0, 0]);
      await controller.suspend();
      controller.dispose();
    },
  );

  test(
    'incoming cloud transfer resolves human-readable peer device name',
    () async {
      final cloud = _Cloud()
        ..devices = [
          SyncDevice(
            id: 'remote',
            name: 'MacBook Pro',
            platform: 'macos',
            clientVersion: '0.1.5',
            lastSeenAt: _sent,
            revoked: false,
          ),
        ];
      final f = _Fixture(root, cloud: cloud);
      final controller = f.controller();
      await controller.initialize();
      await controller.setCloudEnabled(true);
      await controller.pollCloudNow();
      expect(controller.transfers, hasLength(1));
      expect(controller.transfers.single.targetLabel, 'MacBook Pro');
      await controller.suspend();
      controller.dispose();
    },
  );
}
