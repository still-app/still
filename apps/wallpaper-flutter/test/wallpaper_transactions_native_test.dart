import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';

void main() {
  final name = Platform.isWindows
      ? 'wallpaper_flutter_bridge.dll'
      : Platform.isMacOS
      ? 'libwallpaper_flutter_bridge.dylib'
      : 'libwallpaper_flutter_bridge.so';
  final library = File(
    Platform.environment['STILL_TEST_CORE_LIBRARY'] ??
        '../../target/debug/$name',
  ).absolute;
  late Directory scratch;
  late NativeCoreBridge core;
  late WallpaperTransactionStore store;
  late Map<String, Object?> intent;

  setUp(() async {
    scratch = await Directory.systemTemp.createTemp(
      'still-wallpaper-journal-native-',
    );
    core = NativeCoreBridge.discover(
      paths: PortablePaths.discover(root: '${scratch.path}/profile'),
      libraryPath: library.path,
    );
    await core.openProfileLease();
    store = WallpaperTransactionStore(bridge: core);
    final image = File('${scratch.path}/prepared image.png');
    await image.writeAsBytes(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/mXPo5QAAAABJRU5ErkJggg==',
      ),
    );
    final scanned =
        await core.request('scan_path', {'path': image.path}) as Map;
    final assetId = (scanned['assetIds']! as List).single as String;
    intent = {
      'operation_id': WallpaperTransactionStore.newOperationId(),
      'kind': 'desktop',
      'asset_id': assetId,
      'driver_identity': 'test-authorized-package:test-configuration',
      'targets': [
        {'image_path': image.path, 'placement': 'fill'},
      ],
      'before_state': {'image': 'before.png', 'placement': 'fill'},
      'expected_state': {'image': image.path, 'placement': 'fill'},
    };
  });
  tearDown(() async {
    await core.closeUnusedProfileLease();
    await scratch.delete(recursive: true);
  });
  final skip = library.existsSync()
      ? false
      : 'Build the native core bridge first';

  Future<ProcessResult?> crash(String phase) async {
    for (final python
        in Platform.isWindows ? ['python', 'python3'] : ['python3', 'python']) {
      try {
        final process = await Process.start(python, [
          File('test/fixtures/wallpaper_transaction_crash.py').absolute.path,
          library.path,
          core.paths.root,
          phase,
        ]);
        process.stdin.write(jsonEncode(intent));
        await process.stdin.close();
        final out = process.stdout.transform(utf8.decoder).join();
        final error = process.stderr.transform(utf8.decoder).join();
        final exit = await process.exitCode;
        return ProcessResult(process.pid, exit, await out, await error);
      } on ProcessException {
        continue;
      }
    }
    markTestSkipped(
      'Python 3 is required for abrupt native process-exit validation',
    );
    return null;
  }

  test('shared profile token supports strict commands and an atomic idempotent history commit', () async {
    expect(core.profileLeaseReady, true);
    final prepared = await store.prepare(intent);
    expect(prepared.state, WallpaperTransactionState.prepared);
    final id = prepared.operationId;
    final appliedAt = DateTime.utc(2030);
    await store.markNativeApplied(id, appliedAt: appliedAt);
    final committed = await store.commit(id);
    expect((await store.commit(id)).historyEventIds, committed.historyEventIds);
    final snapshot = await core.request('snapshot') as Map;
    final history = snapshot['history']! as List;
    expect(history.length, 1);
    expect((history.single as Map)['id'], prepared.historyEventIds.single);
    expect(await store.listPending(), isEmpty);
    final projected = (await store.history()).single;
    expect(projected.id, prepared.historyEventIds.single);
    expect(projected.operationId, id);
    expect(projected.kind, 'desktop');
    expect(projected.assetId, intent['asset_id']);
    expect(projected.succeeded, true);
    await store.clearHistory();
    expect(await store.history(), isEmpty);
    expect((await store.commit(id)).state, WallpaperTransactionState.committed);
    expect(await store.history(), isEmpty);
  }, skip: skip);

  test('abrupt exit after prepare preserves uncertainty and never invents a native acknowledgement', () async {
    final result = await crash('prepared');
    if (result == null) return;
    expect(result.exitCode, 91, reason: result.stderr.toString());
    expect(result.stdout, contains('durable_prepared'));
    final id = intent['operation_id']! as String;
    expect((await store.get(id))!.state, WallpaperTransactionState.prepared);
    final record = await store.reconcile(
      id,
      driverIdentity: intent['driver_identity']! as String,
      observation: {
        'kind': 'image_only',
        'images': {
          'all': ((intent['targets']! as List).single as Map)['image_path'],
        },
        'observed_at': DateTime.now().toUtc().toIso8601String(),
      },
    );
    expect(record.state, WallpaperTransactionState.inDoubt);
    await expectLater(
      store.commit(id),
      throwsA(isA<CoreBridgeRequestException>()),
    );
    expect((await core.request('snapshot') as Map)['history'], isEmpty);
  }, skip: skip);

  test('abrupt exit after durable native acknowledgement needs only one history commit', () async {
    final result = await crash('native_applied');
    if (result == null) return;
    expect(result.exitCode, 92, reason: result.stderr.toString());
    expect(result.stdout, contains('durable_native_applied'));
    final id = intent['operation_id']! as String;
    expect(
      (await store.listPending()).single.state,
      WallpaperTransactionState.nativeApplied,
    );
    final committed = await store.commit(id);
    expect((await store.commit(id)).historyEventIds, committed.historyEventIds);
    expect((await core.request('snapshot') as Map)['history'], hasLength(1));
    expect(await store.listPending(), isEmpty);
  }, skip: skip);

  test('uncertain native failure is durable and explicit confirmation updates the same history event', () async {
    final prepared = await store.prepare(intent);
    final id = prepared.operationId;
    final failedAt = DateTime.utc(2030);
    final failed = await store.recordFailure(
      id,
      failedAt: failedAt,
      errorCode: 'fixture_native_failed',
      compensation: WallpaperTransactionCompensation.unverified,
      diagnostic: {'rollback': 'unknown fixture result'},
    );
    expect(failed.state, WallpaperTransactionState.inDoubt);
    var history = (await core.request('snapshot') as Map)['history']! as List;
    expect(history, hasLength(1));
    expect((history.single as Map)['succeeded'], false);
    await store.resolve(
      id,
      resolution: WallpaperTransactionResolution.confirmedApplied,
      appliedAt: failedAt,
    );
    final committed = await store.commit(id);
    expect(committed.failure?['error_code'], 'fixture_native_failed');
    history = (await core.request('snapshot') as Map)['history']! as List;
    expect(history, hasLength(1));
    expect((history.single as Map)['succeeded'], true);
    expect((history.single as Map)['id'], prepared.historyEventIds.single);
  }, skip: skip);

  test('cancellation before native leaves no historical attempt', () async {
    final prepared = await store.prepare(intent);
    final aborted = await store.abortPrepared(
      prepared.operationId,
      reason: 'fixture cancelled before native',
    );
    expect(aborted.state, WallpaperTransactionState.abandoned);
    expect((await core.request('snapshot') as Map)['history'], isEmpty);
    expect(await store.listPending(), isEmpty);
  }, skip: skip);
}
