import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/desktop_wallpaper_snapshot.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';
import 'package:still_desktop/services/wallpaper_operations_service.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';

// Native SQLite/FFI, with a recording display adapter. No user's desktop changes.
class _Desktop
    implements
        WallpaperPlatform,
        DesktopStatePlatform,
        WallpaperExecutionIdentity {
  _Desktop(this.images, this.store);
  final Map<String, String> images;
  final WallpaperTransactionStore store;
  String identity = 'fixture-authorized-driver:config-1';
  int calls = 0;
  int? failOnCall;
  final observedIntents = <Map<String, Object?>>[];
  @override
  Future<String> executionIdentity() async => identity;
  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'fixture',
        desktop: true,
        lockScreen: false,
        perDisplay: true,
        placements: {WallpaperPlacement.fill},
      );
  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [];
  @override
  Future<Map<String, String>> currentDesktopWallpapers() async =>
      Map.of(images);
  @override
  Future<String?> currentLockScreenWallpaper() async => null;
  @override
  Future<void> setLockScreen({required String imagePath}) async =>
      throw UnsupportedError('lock screen');
  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    final pending = await store.listPending();
    if (pending.length != 1 ||
        pending.single.state != WallpaperTransactionState.prepared) {
      throw StateError(
        'Native work started without one durable prepared intent',
      );
    }
    observedIntents.add(pending.single.intent);
    if (++calls == failOnCall) throw StateError('Second screen failed');
    images[displayId!] = imagePath;
  }

  @override
  Future<DesktopWallpaperSnapshot> captureDesktopState() async =>
      DesktopWallpaperSnapshot.native({
        'schemaVersion': 1,
        'adapter': 'fixture',
        'scope': 'per_display',
        'restoration': 'exact',
        'sharedOptions': <String, Object?>{},
        'displays': [
          for (final entry in images.entries)
            {
              'id': entry.key,
              'imagePath': entry.value,
              'options': {'placement': 'fill'},
            },
        ],
      }, driverIdentity: identity);
  @override
  Future<void> restoreDesktopState(DesktopWallpaperSnapshot snapshot) async {
    images.addAll(snapshot.images);
  }
}

void main() {
  final path = Platform.environment['STILL_TEST_CORE_LIBRARY'];
  final skip = path == null || !File(path).existsSync();
  late Directory scratch;
  late NativeCoreBridge core;
  late WallpaperOperationsService operations;
  late WallpaperApplicationService application;
  late WallpaperExecutionQueue actor;
  late _Desktop desktop;
  late String oldPath, newPath, assetId;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('still-operations-native-');
    core = NativeCoreBridge.discover(
      paths: PortablePaths.discover(root: '${scratch.path}/profile'),
      libraryPath: path!,
    );
    await core.openProfileLease();
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==',
    );
    oldPath = (await File('${scratch.path}/old.png').writeAsBytes(bytes)).path;
    newPath = (await File('${scratch.path}/new.png').writeAsBytes(bytes)).path;
    final scanned = await core.request('scan_path', {'path': newPath}) as Map;
    assetId = (scanned['assetIds'] as List).single as String;
    desktop = _Desktop({
      'a': oldPath,
      'b': oldPath,
    }, WallpaperTransactionStore(bridge: core));
    application = WallpaperApplicationService(
      paths: core.paths,
      platform: desktop,
    );
    operations = WallpaperOperationsService(
      application: application,
      core: core,
      onChanged: () {},
    );
    actor = WallpaperExecutionQueue(onChanged: () {});
  });
  tearDown(() async {
    actor.dispose();
    await actor.idle;
    await core.closeUnusedProfileLease();
    await scratch.delete(recursive: true);
  });
  Future<List<DesktopApplicationPlan>> prepare() async => [
    for (final id in ['a', 'b'])
      await application.prepareDesktopPath(
        imagePath: newPath,
        displayId: id,
        placement: WallpaperPlacement.fill,
        useImageProcessing: false,
      ),
  ];
  Future<List> history() async =>
      (await core.request('snapshot') as Map)['history'] as List;

  test(
    'revoked sync admission aborts prepared intent immediately before setter',
    () async {
      final before = await application.captureDesktopState();
      final plans = await prepare();
      await expectLater(
        actor.run(
          WallpaperExecutionKind.remoteSync,
          (lease) => operations.applyDesktop(
            plans: plans,
            before: before,
            assetId: assetId,
            lease: lease,
            checkAdmission: () => throw StateError('sync admission revoked'),
          ),
        ),
        throwsStateError,
      );
      expect(desktop.calls, 0);
      expect(desktop.images, {'a': oldPath, 'b': oldPath});
      expect(await operations.transactions.store.listPending(), isEmpty);
      expect(await history(), isEmpty);
    },
    skip: skip,
  );

  test('every final target is durable before the first native set; history commits once per target', () async {
    final before = await application.captureDesktopState();
    final plans = await prepare();
    await actor.run(
      WallpaperExecutionKind.manualDesktop,
      (lease) => operations.applyDesktop(
        plans: plans,
        before: before,
        assetId: assetId,
        lease: lease,
      ),
    );
    expect(desktop.calls, 2);
    expect(desktop.observedIntents, hasLength(2));
    expect(desktop.observedIntents.first['targets'] as List, hasLength(2));
    expect((await history()).map((row) => (row as Map)['succeeded']), [
      true,
      true,
    ]);
    expect(operations.transactions.hasPending, false);
    expect(await operations.recover(), 0);
    expect(desktop.calls, 2);
    expect(await history(), hasLength(2));
  }, skip: skip);

  test('a later native failure restores exact state and records one failed transaction without replay', () async {
    desktop.failOnCall = 2;
    final before = await application.captureDesktopState();
    final plans = await prepare();
    await expectLater(
      actor.run(
        WallpaperExecutionKind.manualDesktop,
        (lease) => operations.applyDesktop(
          plans: plans,
          before: before,
          assetId: assetId,
          lease: lease,
        ),
      ),
      throwsStateError,
    );
    expect((await application.captureDesktopState()).matches(before), true);
    expect(operations.transactions.hasPending, false);
    expect((await history()).map((row) => (row as Map)['succeeded']), [
      false,
      false,
    ]);
    final id = desktop.observedIntents.first['operation_id']! as String;
    final record = await desktop.store.get(id);
    expect(record!.state, WallpaperTransactionState.failed);
    expect(record.failure!['compensation'], 'verified_restored');
    expect(await operations.recover(), 0);
    expect(desktop.calls, 2);
  }, skip: skip);

  test('changing driver settings invalidates a prepared plan before journaling or setting', () async {
    final before = await application.captureDesktopState();
    final plans = await prepare();
    desktop.identity = 'fixture-authorized-driver:config-2';
    await expectLater(
      actor.run(
        WallpaperExecutionKind.manualDesktop,
        (lease) => operations.applyDesktop(
          plans: plans,
          before: before,
          assetId: assetId,
          lease: lease,
        ),
      ),
      throwsStateError,
    );
    expect(desktop.calls, 0);
    expect(await desktop.store.listPending(), isEmpty);
    expect(await history(), isEmpty);
  }, skip: skip);
}
