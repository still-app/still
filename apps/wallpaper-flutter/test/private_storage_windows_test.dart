import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/private_storage.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/portable_data_service.dart';
import 'package:still_desktop/services/sync_service.dart';

Future<Map<String, dynamic>> _acl(
  String mode,
  String path, {
  String? target,
}) async {
  final result = await Process.run('powershell.exe', [
    '-NoProfile',
    '-NonInteractive',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    '../../scripts/test-support/private_acl.ps1',
    '-Mode',
    mode,
    '-Path',
    path,
    if (target != null) ...['-Target', target],
  ]);
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return result.stdout.toString().trim().isEmpty
      ? {}
      : jsonDecode(result.stdout.toString()) as Map<String, dynamic>;
}

Future<void> _private(String path) async {
  final actual = await _acl('inspect', path);
  expect(actual['outsider'], 'granted=0;error=5', reason: '$path: $actual');
  expect(actual['protected'], true, reason: '$path: $actual');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = File(
    Platform.environment['STILL_TEST_CORE_LIBRARY'] ??
        '../../target/debug/wallpaper_flutter_bridge.dll',
  ).absolute;
  late Directory scratch;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('still-private-acl-');
  });
  tearDown(() async {
    await scratch.delete(recursive: true);
  });

  test(
    'Windows session, device, new roots and restored fake credentials have private DACLs',
    () async {
      final parent = await _acl('share', scratch.path);
      // Exercise an explicitly selected, already shared root, not only a new root.
      final paths = PortablePaths.discover(root: scratch.path);
      await Directory(paths.permissions).create();
      await File(paths.syncSessionFile).writeAsString('FAKE-LEGACY-SESSION');
      expect(
        (await _acl('inspect', paths.syncSessionFile))['outsider'],
        'granted=1;error=0',
      );
      await paths.ensureLayout();
      await writePrivateText(paths.syncSessionFile, 'FAKE-SESSION');
      PortableOidcSyncService(paths: paths);
      final core = NativeCoreBridge.discover(
        paths: paths,
        libraryPath: library.path,
      );
      await core.request('set_setting', {
        'key': 'network.proxy_password',
        'value': 'FAKE-PASSWORD',
      });
      for (final path in [
        paths.syncSessionFile,
        paths.syncDeviceFile,
        '${paths.root}/wallpaper.db',
        '${paths.root}/.still-root.lock',
      ]) {
        await _private(path);
      }
      final sessionOwner = (await _acl(
        'inspect',
        paths.syncSessionFile,
      ))['owner'];
      final service = PortableDataService(paths: paths, coreBridge: core);
      final backup = await service.createBackup(
        includeCredentials: true,
        password: 'fake-isolated-password',
      );
      await writePrivateText(paths.syncSessionFile, 'FAKE-CHANGED');
      await service.restoreBackup(
        backup.path,
        password: 'fake-isolated-password',
      );
      expect(await File(paths.syncSessionFile).readAsString(), 'FAKE-SESSION');
      expect(
        await core.request('get_setting', {'key': 'network.proxy_password'}),
        'FAKE-PASSWORD',
      );
      for (final path in [
        paths.syncSessionFile,
        paths.syncDeviceFile,
        '${paths.root}/wallpaper.db',
      ]) {
        await _private(path);
      }
      expect(
        (await _acl('inspect', paths.syncSessionFile))['owner'],
        sessionOwner,
      );
      expect((await _acl('inspect', scratch.path))['sddl'], parent['sddl']);
      final fresh = '${scratch.path}/new/nested';
      await ensurePrivateDirectory(fresh, restrictExisting: false);
      await _private(fresh);
      expect((await _acl('inspect', scratch.path))['sddl'], parent['sddl']);
    },
    skip: !Platform.isWindows
        ? 'Windows DACL test'
        : !library.existsSync()
        ? 'Build the native debug bridge to run real ACL tests'
        : false,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'Windows private helpers reject junctions and hardlinks without changing outside ACL',
    () async {
      await _acl('share', scratch.path);
      final outside = await Directory('${scratch.path}/outside').create();
      final file = File('${outside.path}/secret');
      await file.writeAsString('FAKE-OUTSIDE');
      final before = await _acl('inspect', outside.path);
      final fileBefore = await _acl('inspect', file.path);
      final junction = '${scratch.path}/permissions';
      await _acl('junction', junction, target: outside.path);
      expect(
        () => ensurePrivateDirectorySync(junction),
        throwsA(isA<FileSystemException>()),
      );
      expect((await _acl('inspect', outside.path))['sddl'], before['sddl']);
      final alias = '${scratch.path}/linked-secret';
      await _acl('hardlink', alias, target: file.path);
      expect(
        () => protectPrivateFileSync(alias, missingOk: false),
        throwsA(isA<FileSystemException>()),
      );
      expect((await _acl('inspect', file.path))['sddl'], fileBefore['sddl']);
      expect(await file.readAsString(), 'FAKE-OUTSIDE');
      await Directory(junction).delete();
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
