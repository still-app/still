import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/portable_data_service.dart';

// Python exposes the native file identifier on Windows as well as POSIX. A
// successful restore must preserve both the lease and the live SQLite inode.
Future<String> _fileIdentity(File file) async {
  for (final executable
      in Platform.isWindows ? ['python', 'python3'] : ['python3', 'python']) {
    try {
      final result = await Process.run(executable, [
        '-c',
        'import os,sys; s=os.stat(sys.argv[1]); print(str(s.st_dev)+":"+str(s.st_ino))',
        file.path,
      ]);
      if (result.exitCode == 0) return result.stdout.toString().trim();
    } on ProcessException {
      continue;
    }
  }
  throw StateError(
    'Python 3 is required to verify native restored file identities',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final name = Platform.isWindows
      ? 'wallpaper_flutter_bridge.dll'
      : Platform.isMacOS
      ? 'libwallpaper_flutter_bridge.dylib'
      : 'libwallpaper_flutter_bridge.so';
  final library = File(
    Platform.environment['STILL_TEST_CORE_LIBRARY'] ??
        '${Directory.current.parent.parent.path}${Platform.pathSeparator}target${Platform.pathSeparator}debug${Platform.pathSeparator}$name',
  );
  late Directory scratch;
  late PortablePaths paths;
  late NativeCoreBridge core;
  late NativeCoreBridge otherClient;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('still-root-lease-native-');
    paths = PortablePaths.discover(
      root: '${scratch.path}${Platform.pathSeparator}fresh-root',
    );
    core = NativeCoreBridge.discover(paths: paths, libraryPath: library.path);
    otherClient = NativeCoreBridge.discover(
      paths: paths,
      libraryPath: library.path,
    );
  });
  tearDown(() async {
    await scratch.delete(recursive: true);
  });

  test('parallel workers capture only request data and retain the shared profile capability', () async {
    await core.openProfileLease();
    try {
      await core.request('set_setting', {'key': 'parallel', 'value': 'saved'});
      final results = await Future.wait([
        for (var worker = 0; worker < 8; worker++)
          core.request('get_setting', {'key': 'parallel'}),
      ]);
      expect(results, everyElement('saved'));
      expect(core.profileLeaseReady, true);
    } finally {
      await core.closeUnusedProfileLease();
    }
  }, skip: !library.existsSync() ? 'Build the native bridge first' : false);

  test('GUI profile protects Dart writes and safely hands off its lease for maintenance', () async {
    await core.openProfileLease();
    try {
      final file = File(
        '${paths.root}${Platform.pathSeparator}profile-metadata.json',
      );
      await file.writeAsString('before');
      await expectLater(
        otherClient.withExclusiveRootLease(() async {}),
        throwsA(isA<CoreBridgeRequestException>()),
      );
      await core.withProfileMaintenance(() async {
        await core.withExclusiveRootLease(() async {
          await core.request('set_setting', {
            'key': 'profile.test',
            'value': 'saved',
          });
          await file.writeAsString('after');
        });
      });
      expect(core.profileLeaseReady, true);
      expect(
        await core.request('get_setting', {'key': 'profile.test'}),
        'saved',
      );
      expect(await file.readAsString(), 'after');
    } finally {
      await core.closeUnusedProfileLease();
    }
    await otherClient.withExclusiveRootLease(() async {});
  });

  test(
    'exclusive lease spans worker isolates and nested scopes and releases after an exception',
    () async {
      expect(await Directory(paths.root).exists(), false);
      await expectLater(
        core.withExclusiveRootLease(() async {
          expect(await Directory(paths.root).exists(), true);
          await core.request('set_setting', {
            'key': 'lease.regression',
            'value': 'saved',
          });
          await core.withExclusiveRootLease(() async {
            expect(
              await core.request('get_setting', {'key': 'lease.regression'}),
              'saved',
            );
          });
          await expectLater(
            otherClient.request('ping'),
            throwsA(
              predicate<Object>(
                (error) => error.toString().contains('lease_token'),
              ),
            ),
          );
          throw StateError('intentional action failure');
        }),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'intentional action failure',
          ),
        ),
      );
      expect(
        await otherClient.request('get_setting', {'key': 'lease.regression'}),
        'saved',
      );
      expect(
        await File('${paths.root}${Platform.pathSeparator}.still-root.lock')
            .exists(),
        true,
      );
    },
    skip: !library.existsSync()
        ? 'Build wallpaper-flutter-bridge before the native lease regression'
        : false,
  );

  test(
    'standalone and nested backups preserve live lock and database identities through restore',
    () async {
      final service = PortableDataService(paths: paths, coreBridge: core);
      expect(await Directory(paths.root).exists(), false);
      final empty = await service.createBackup();
      final lock = File(
        '${paths.root}${Platform.pathSeparator}.still-root.lock',
      );
      final database = File(
        '${paths.root}${Platform.pathSeparator}wallpaper.db',
      );
      expect(await lock.length(), 0);
      expect(
        await database.exists(),
        false,
        reason: 'Acquiring a fresh lease must not initialize SQLite',
      );
      final lockIdentity = await _fileIdentity(lock);
      await core.request('set_setting', {
        'key': 'lease.regression',
        'value': 'saved',
      });
      await File(paths.stateFile).writeAsString('saved metadata');
      final databaseIdentity = await _fileIdentity(database);
      await core.withExclusiveRootLease(() async {
        final backup = await service.createBackup();
        await core.request('set_setting', {
          'key': 'lease.regression',
          'value': 'changed',
        });
        await File(paths.stateFile).writeAsString('changed metadata');
        await service.restoreBackup(backup.path);
        expect(
          await core.request('get_setting', {'key': 'lease.regression'}),
          'saved',
        );
        expect(await File(paths.stateFile).readAsString(), 'saved metadata');
        expect(await _fileIdentity(lock), lockIdentity);
        expect(await _fileIdentity(database), databaseIdentity);
        await expectLater(
          otherClient.request('ping'),
          throwsA(
            predicate<Object>(
              (error) => error.toString().contains('lease_token'),
            ),
          ),
        );
      });
      expect(
        await otherClient.request('get_setting', {'key': 'lease.regression'}),
        'saved',
      );
      await service.restoreBackup(empty.path);
      expect(
        await core.request('get_setting', {'key': 'lease.regression'}),
        null,
      );
      expect(await _fileIdentity(lock), lockIdentity);
      expect(await _fileIdentity(database), databaseIdentity);
    },
    skip: !library.existsSync()
        ? 'Build wallpaper-flutter-bridge before the native lease regression'
        : false,
  );
}
