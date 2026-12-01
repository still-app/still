import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/portable_data_service.dart';

void main() {
  test('installed backup restores cross-filesystem categories and the same SQLite inode', () async {
    if (!Platform.isLinux || !Directory('/dev/shm').existsSync()) {
      markTestSkipped('Requires Linux and a separate tmpfs');
      return;
    }
    final explicitLibrary = Platform.environment['STILL_TEST_CORE_LIBRARY'];
    final library = File(
      explicitLibrary ?? '../../target/debug/libwallpaper_flutter_bridge.so',
    ).absolute;
    if (explicitLibrary == null && !library.existsSync()) {
      markTestSkipped('Build native bridge first');
      return;
    }
    expect(
      library.existsSync(),
      isTrue,
      reason:
          'STILL_TEST_CORE_LIBRARY must identify an existing native library',
    );
    final root = await Directory.systemTemp.createTemp('still-xdg-native-');
    final external = await Directory('/dev/shm')
        .createTemp('still-xdg-native-');
    addTearDown(() async {
      await root.delete(recursive: true);
      await external.delete(recursive: true);
    });
    final paths = PortablePaths.fromStorageLayout({
      'schemaVersion': 1,
      'mode': 'installed',
      'root': '${root.path}/data',
      'data': '${root.path}/data',
      'config': '${external.path}/config',
      'state': '${external.path}/state',
      'cache': '${root.path}/cache',
      'temporary': '${root.path}/cache/temp',
    });
    final bridge = NativeCoreBridge.discover(
      paths: paths,
      libraryPath: library.path,
    );
    await bridge.withExclusiveRootLease(
      () => bridge.request('prepare_storage_profile', {
        'layout': paths.storageLayout,
      }),
    );
    await paths.ensureLayout();
    await bridge.request('set_setting', {
      'key': 'xdg.restore',
      'value': 'original',
    });
    await File(paths.settingsFile).writeAsString('preferences');
    await File(paths.stateFile).writeAsString('state');
    final marker = await File('${paths.root}/.still-storage.json')
        .readAsString();
    final inode = (await Process.run('stat', [
      '-c',
      '%i',
      paths.databaseFile,
    ])).stdout.toString();
    final service = PortableDataService(paths: paths, coreBridge: bridge);
    final backup = await service.createBackup();
    await File(paths.settingsFile).writeAsString('changed preferences');
    await File(paths.stateFile).writeAsString('changed state');
    await bridge.request('set_setting', {
      'key': 'xdg.restore',
      'value': 'changed',
    });
    await service.restoreBackup(backup.path);
    expect(await File(paths.settingsFile).readAsString(), 'preferences');
    expect(await File(paths.stateFile).readAsString(), 'state');
    expect(
      await File('${paths.root}/.still-storage.json').readAsString(),
      marker,
    );
    expect(
      await bridge.request('get_setting', {'key': 'xdg.restore'}),
      'original',
    );
    expect(
      (await Process.run('stat', [
        '-c',
        '%i',
        paths.databaseFile,
      ])).stdout.toString(),
      inode,
    );
  });
}
