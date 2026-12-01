import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_session/displays.dart';
import 'package:still_desktop/features/wallpaper_session/drivers.dart';
import 'package:still_desktop/platform/platform_driver_manager.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';
import 'package:still_desktop/services/wallpaper_operations_service.dart';

import 'support/ui_test_platform.dart';

class DriverManager extends PlatformDriverManager {
  DriverManager({required super.paths})
    : super(
        nativePlatform: const FakeWallpaperPlatform(),
        installBundled: false,
      );
  final calls = <String>[];
  String? active;
  Object? failure;
  @override
  String? get activeDriverId => active;
  @override
  Future<void> initialize() async {
    calls.add('initialize');
    if (failure case final error?) throw error;
  }

  @override
  Future<void> refresh() async {
    calls.add('refresh');
    if (failure case final error?) throw error;
  }

  @override
  Future<void> select(String id) async {
    calls.add('select:$id');
    active = id;
  }

  @override
  Future<void> authorizeAndSelect(
    String id, {
    String? expectedFingerprint,
  }) async {
    calls.add('authorize:$id:$expectedFingerprint');
    active = id;
  }

  @override
  Future<WallpaperPlatformCapabilities> capabilities() =>
      const FakeWallpaperPlatform().capabilities();
  @override
  Future<List<DisplayDescriptor>> listDisplays() =>
      const FakeWallpaperPlatform().listDisplays();
}

class DriverFixture {
  DriverFixture(this.directory) {
    manager = DriverManager(
      paths: PortablePaths.discover(root: directory.path),
    );
    application = WallpaperApplicationService(
      paths: manager.paths,
      platform: manager,
    );
    displays = WallpaperDisplays(
      platform: manager,
      checkpointSettings: (_) async {},
      migrateIdentities: (_) async {},
      invalidateUndo: () {},
    );
    operations = WallpaperOperationsService(
      application: application,
      core: const UnavailableCoreBridge(),
      onChanged: () {},
    );
    drivers = WallpaperDrivers(
      application: application,
      displays: displays,
      manual: manual,
      operations: operations,
      recoverTransactions: () async => 0,
      invalidateUndo: () {
        invalidations++;
      },
      formatError: (error) => 'driver:$error',
    );
  }
  final Directory directory;
  final queue = WallpaperExecutionQueue(onChanged: () {});
  final pauses = <bool>[];
  late final DriverManager manager;
  late final WallpaperApplicationService application;
  late final WallpaperDisplays displays;
  late final WallpaperOperationsService operations;
  late final WallpaperDrivers drivers;
  var invalidations = 0;
  Future<T?> manual<T>(
    WallpaperExecutionKind kind,
    Future<T> Function(WallpaperExecutionLease) action, {
    bool pauseAutomation = true,
  }) {
    pauses.add(pauseAutomation);
    return queue.run(kind, action);
  }

  Future<void> dispose() async {
    await drivers.pending;
    drivers.dispose();
    displays.dispose();
    queue.dispose();
    await directory.delete(recursive: true);
  }
}

void main() {
  Future<DriverFixture> fixture() async {
    final result = DriverFixture(
      await Directory.systemTemp.createTemp('still-driver-owner-'),
    );
    addTearDown(result.dispose);
    return result;
  }

  test('driver selection waits behind the same execution queue and keeps automation enabled', () async {
    final f = await fixture();
    await f.drivers.initialize();
    final gate = Completer<void>();
    final existing = f.queue.run<void>(
      WallpaperExecutionKind.manualDesktop,
      (_) => gate.future,
    );
    final selection = f.drivers.select('chosen');
    expect(f.drivers.view.busy, isTrue);
    expect(f.manager.calls, ['initialize']);
    gate.complete();
    await existing;
    await selection;
    expect(f.manager.calls, ['initialize', 'select:chosen']);
    expect(f.drivers.view.activeDriverId, 'chosen');
    expect(f.drivers.view.busy, isFalse);
    expect(f.pauses, [false]);
    expect(f.invalidations, 1);
    expect(f.displays.view.displayCount, 2);
  });

  test('failed driver initialization is observable and retry can restore readiness', () async {
    final f = await fixture();
    f.manager.failure = StateError('gone');
    await expectLater(f.drivers.initialize(), throwsStateError);
    expect(f.drivers.view.error, contains('gone'));
    expect(f.drivers.view.busy, isFalse);
    f.manager.failure = null;
    await f.drivers.initialize();
    expect(f.drivers.view.error, isNull);
    expect(f.displays.view.capabilities?.desktop, isTrue);
    f.manager.failure = StateError('refresh');
    await f.drivers.refresh();
    expect(f.drivers.view.error, contains('refresh'));
    expect(f.displays.view.displayCount, 2);
    f.manager.failure = null;
    await f.drivers.refresh();
    expect(f.drivers.view.error, isNull);
  });

  test('maintenance drains and cancels a queued driver change before it can alter trust', () async {
    final f = await fixture();
    await f.drivers.initialize();
    final gate = Completer<void>();
    final existing = f.queue.run<void>(
      WallpaperExecutionKind.manualDesktop,
      (_) => gate.future,
    );
    final authorization = f.drivers.authorize(
      'candidate',
      expectedFingerprint: 'reviewed-bytes',
    );
    final drain = f.drivers.suspend();
    gate.complete();
    await existing;
    await authorization;
    await drain;
    expect(f.manager.calls, ['initialize']);
    expect(f.drivers.view.activeDriverId, isNull);
    f.drivers.resume();
    await f.drivers.authorize(
      'candidate',
      expectedFingerprint: 'reviewed-bytes',
    );
    expect(f.manager.calls.last, 'authorize:candidate:reviewed-bytes');
    expect(f.drivers.view.activeDriverId, 'candidate');
  });
}
