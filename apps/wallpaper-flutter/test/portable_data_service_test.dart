import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/portable_data_service.dart';

class _MetadataTestBridge implements CoreBridge, RootLeaseBridge {
  @override
  bool get available => true;
  @override
  Future<T> withExclusiveRootLease<T>(Future<T> Function() action) => action();
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) => throw StateError('This metadata-only fixture must not call SQLite');
}

void main() {
  late Directory directory;
  late PortablePaths paths;
  late PortableDataService service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('still-portable-data-');
    paths = PortablePaths.discover(root: directory.path);
    service = PortableDataService(
      paths: paths,
      coreBridge: _MetadataTestBridge(),
    );
    await paths.ensureLayout();
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('version one backups restore into current category mapping', () async {
    final bytes = utf8.encode('legacy preferences');
    final archive = File('${paths.backups}/old.stillbackup');
    await archive.writeAsBytes([
      ...utf8.encode(
        '${jsonEncode({'format': 'still-portable-backup', 'version': 1, 'createdAt': DateTime.now().toUtc().toIso8601String(), 'fileCount': 1})}\n',
      ),
      ...utf8.encode(
        '${jsonEncode({'path': 'settings.json', 'size': bytes.length, 'sha256': sha256.convert(bytes).toString()})}\n',
      ),
      ...bytes,
      ...utf8.encode('{"end":true}\n'),
    ]);
    await service.restoreBackup(archive.path);
    expect(await File(paths.settingsFile).readAsString(), 'legacy preferences');
  });

  test('portable backup migrates all categories into installed layout and back', () async {
    await File(paths.settingsFile).writeAsString('preferences');
    await File(paths.stateFile).writeAsString('history-ui');
    await File(paths.automationFile).writeAsString('automation');
    await File('${paths.libraryItems}/image.bin').writeAsString('image');
    final backup = await service.createBackup();
    final installed = PortablePaths.fromStorageLayout({
      'schemaVersion': 1,
      'mode': 'installed',
      'root': '${directory.path}/xdg/data',
      'data': '${directory.path}/xdg/data',
      'config': '${directory.path}/xdg/config',
      'state': '${directory.path}/xdg/state',
      'cache': '${directory.path}/xdg/cache',
      'temporary': '${directory.path}/xdg/cache/temp',
    });
    await installed.ensureLayout();
    final marker = File('${installed.root}/.still-storage.json');
    await marker.writeAsString('fixed-layout');
    final installedStore = PortableDataService(
      paths: installed,
      coreBridge: _MetadataTestBridge(),
    );
    await installedStore.restoreBackup(backup.path);
    expect(await File(installed.settingsFile).readAsString(), 'preferences');
    expect(await File(installed.stateFile).readAsString(), 'history-ui');
    expect(await File(installed.automationFile).readAsString(), 'automation');
    expect(
      await File('${installed.libraryItems}/image.bin').readAsString(),
      'image',
    );
    expect(await marker.readAsString(), 'fixed-layout');
    expect(await File('${installed.data}/settings.json').exists(), false);
    final returned = await installedStore.createBackup();
    // Keep the exported archive outside the replaced portable metadata.
    final external = await File(returned.path).copy(
      '${directory.parent.path}/still-migration-${DateTime.now().microsecondsSinceEpoch}.stillbackup',
    );
    addTearDown(external.delete);
    await service.restoreBackup(external.path);
    expect(await File(paths.settingsFile).readAsString(), 'preferences');
    expect(await File(paths.stateFile).readAsString(), 'history-ui');
    expect(
      await File('${paths.libraryItems}/image.bin').readAsString(),
      'image',
    );
  });

  test('creates a verified backup and excludes ephemeral data', () async {
    await File(paths.settingsFile).writeAsString('settings-v1');
    await File(paths.stateFile).writeAsString('state-v1');
    await File('${paths.libraryItems}${Platform.pathSeparator}image.bin')
        .writeAsBytes(List<int>.generate(4096, (index) => index % 251));
    await File('${paths.permissions}${Platform.pathSeparator}grant.json')
        .writeAsString('remembered');
    await File('${paths.cache}${Platform.pathSeparator}ignored.cache')
        .writeAsString('cache');
    await File('${paths.logs}${Platform.pathSeparator}ignored.log')
        .writeAsString('log');
    final lock = File('${paths.root}${Platform.pathSeparator}.still-root.lock');
    await lock.writeAsString('stable coordination inode');
    final instanceLock = File(
      '${paths.root}${Platform.pathSeparator}.still-instance.lock',
    );
    await instanceLock.writeAsString('stable instance ownership inode');
    final epoch = File(
      '${paths.root}${Platform.pathSeparator}.still-root.epoch',
    );
    final pendingEpoch = File(
      '${paths.root}${Platform.pathSeparator}.STILL-ROOT.EPOCH.TMP-test',
    );
    await epoch.writeAsString('epoch-before');
    await pendingEpoch.writeAsString('pending coordination');
    await File('${paths.exports}${Platform.pathSeparator}account.json')
        .writeAsString('export');

    final backup = await service.createBackup();
    final listed = await service.listBackups();

    expect(await File(backup.path).exists(), isTrue);
    expect(backup.fileCount, 5);
    expect(listed.map((value) => value.path), contains(backup.path));

    await File(paths.settingsFile).writeAsString('updated-settings');
    await File(paths.stateFile).delete();
    await File('${paths.libraryItems}${Platform.pathSeparator}image.bin')
        .writeAsString('changed');
    await File('${paths.root}${Platform.pathSeparator}stale.txt')
        .writeAsString('stale');
    await epoch.writeAsString('epoch-after');
    await service.restoreBackup(backup.path);
    expect(await epoch.readAsString(), 'epoch-after');
    expect(await pendingEpoch.readAsString(), 'pending coordination');
    expect(await lock.readAsString(), 'stable coordination inode');
    expect(
      await instanceLock.readAsString(),
      'stable instance ownership inode',
    );

    expect(await File(paths.settingsFile).readAsString(), 'settings-v1');
    expect(await File(paths.stateFile).readAsString(), 'state-v1');
    expect(
      await File('${paths.libraryItems}${Platform.pathSeparator}image.bin')
          .length(),
      4096,
    );
    expect(
      await File('${paths.permissions}${Platform.pathSeparator}grant.json')
          .readAsString(),
      'remembered',
    );
    expect(
      await File('${paths.exports}${Platform.pathSeparator}account.json')
          .readAsString(),
      'export',
    );
    expect(
      await File('${paths.root}${Platform.pathSeparator}stale.txt').exists(),
      isFalse,
    );
    expect(
      await File('${paths.cache}${Platform.pathSeparator}ignored.cache')
          .exists(),
      isTrue,
      reason: 'cache is deliberately outside backup/restore replacement',
    );
  });

  test(
    'Windows aliases cannot archive raw databases, credentials or live locks',
    () async {
      await File('${paths.root}/WALLPAPER.DB').writeAsString('test database');
      final rootLock = File('${paths.root}/.STILL-ROOT.LOCK');
      final instanceLock = File('${paths.root}/.STILL-INSTANCE.LOCK');
      await rootLock.writeAsString('root owner');
      await instanceLock.writeAsString('instance owner');
      await File('${paths.permissions}/SYNC-SESSION.JSON')
          .writeAsString('fake secret');
      service = PortableDataService(
        paths: paths,
        coreBridge: _RestoreBridge(paths),
      );
      final backup = await service.createBackup();
      expect(
        backup.fileCount,
        1,
        reason: 'Only the canonical SQLite export is included',
      );
      final bytes = await File(backup.path).readAsBytes();
      expect(
        utf8.decode(bytes, allowMalformed: true),
        isNot(contains('fake secret')),
      );
      await service.restoreBackup(backup.path);
      expect(await rootLock.readAsString(), 'root owner');
      expect(await instanceLock.readAsString(), 'instance owner');
    },
    skip: !Platform.isWindows,
  );

  test('rejects a corrupted backup before replacing current data', () async {
    await File(paths.stateFile).writeAsString('known-good');
    final backup = await service.createBackup();
    final archive = File(backup.path);
    final bytes = await archive.readAsBytes();
    bytes[bytes.length - 3] ^= 0xff;
    await archive.writeAsBytes(bytes, flush: true);
    await File(paths.stateFile).writeAsString('current-data');

    await expectLater(
      service.restoreBackup(archive.path),
      throwsA(isA<PortableBackupException>()),
    );
    expect(await File(paths.stateFile).readAsString(), 'current-data');
  });

  test(
    'database restore preserves live DB and sidecar paths until SQLite commits',
    () async {
      final database = File(
        '${paths.root}${Platform.pathSeparator}wallpaper.db',
      );
      await database.writeAsString('saved-database');
      await File(paths.stateFile).writeAsString('saved-state');
      final bridge = _RestoreBridge(paths);
      service = PortableDataService(paths: paths, coreBridge: bridge);
      final backup = await service.createBackup();
      await database.writeAsString('live-database');
      await File(paths.stateFile).writeAsString('live-state');
      final sidecars = [
        for (final suffix in ['-wal', '-shm', '-journal'])
          File('${database.path}$suffix'),
      ];
      for (final file in sidecars) {
        await file.writeAsString('live-sidecar');
      }
      bridge.beforeRestore = () async {
        expect(await database.readAsString(), 'live-database');
        for (final file in sidecars) {
          expect(await file.readAsString(), 'live-sidecar');
        }
        expect(await File(paths.stateFile).readAsString(), 'saved-state');
      };

      await service.restoreBackup(backup.path);
      expect(await database.readAsString(), 'saved-database');
      expect(bridge.commands, [
        'export_database',
        'validate_restore_database',
        'restore_database',
      ]);
      for (final file in sidecars) {
        expect(await file.readAsString(), 'live-sidecar');
      }
    },
  );

  test('busy SQLite restore rolls metadata back and leaves live DB and sidecars in place', () async {
    final database = File('${paths.root}${Platform.pathSeparator}wallpaper.db');
    await database.writeAsString('saved-database');
    await File(paths.stateFile).writeAsString('saved-state');
    final bridge = _RestoreBridge(paths);
    service = PortableDataService(paths: paths, coreBridge: bridge);
    final backup = await service.createBackup();
    await database.writeAsString('live-database');
    await File(paths.stateFile).writeAsString('live-state');
    final sidecar = File('${database.path}-wal');
    await sidecar.writeAsString('live-wal');
    bridge.failRestore = true;
    await expectLater(service.restoreBackup(backup.path), throwsStateError);
    expect(await File(paths.stateFile).readAsString(), 'live-state');
    expect(await database.readAsString(), 'live-database');
    expect(await sidecar.readAsString(), 'live-wal');
    expect(bridge.commands.last, 'restore_database');
  });

  test('failed metadata rollback retains the originals and reports their directory', () async {
    final database = File(paths.databaseFile);
    await database.writeAsString('saved-database');
    await File(paths.stateFile).writeAsString('saved-state');
    final bridge = _RestoreBridge(paths);
    service = PortableDataService(paths: paths, coreBridge: bridge);
    final backup = await service.createBackup();
    await database.writeAsString('live-database');
    await File(paths.stateFile).writeAsString('live-state');
    bridge.failRestore = true;
    bridge.beforeRestore = () async {
      // Emulate an external filesystem change blocking rollback of this file.
      await File(paths.stateFile).delete();
      await Directory(paths.stateFile).create();
    };
    await expectLater(
      service.restoreBackup(backup.path),
      throwsA(
        isA<PortableBackupException>().having(
          (error) => error.message,
          'recovery location',
          contains('.still-rollback-'),
        ),
      ),
    );
    final retained = await Directory(paths.root)
        .list()
        .where(
          (entity) =>
              entity is Directory && entity.path.contains('.still-rollback-'),
        )
        .cast<Directory>()
        .toList();
    expect(retained, hasLength(1));
    expect(
      await File('${retained.single.path}/state.json').readAsString(),
      'live-state',
    );
    expect(await database.readAsString(), 'live-database');
    expect(await Directory(paths.temporary).list().toList(), isEmpty);
  });

  test(
    'database validation or unavailable core fails before metadata replacement',
    () async {
      await File(paths.stateFile).writeAsString('saved-state');
      final metadataOnly = await service.createBackup();
      final database = File(
        '${paths.root}${Platform.pathSeparator}wallpaper.db',
      );
      await database.writeAsString('live-database');
      await File(paths.stateFile).writeAsString('live-state');
      service = PortableDataService(paths: paths);
      await expectLater(
        service.restoreBackup(metadataOnly.path),
        throwsA(isA<CoreBridgeUnavailableException>()),
      );
      expect(await File(paths.stateFile).readAsString(), 'live-state');
      expect(await database.readAsString(), 'live-database');
      final bridge = _RestoreBridge(paths)..failValidation = true;
      service = PortableDataService(paths: paths, coreBridge: bridge);
      await expectLater(
        service.restoreBackup(metadataOnly.path),
        throwsFormatException,
      );
      expect(await File(paths.stateFile).readAsString(), 'live-state');
      expect(bridge.commands, ['validate_restore_database']);
    },
  );

  test(
    'diagnostics remain local and contain the privacy declaration',
    () async {
      final report = await service.writeDiagnostics({
        'privacy': {'credentialsIncluded': false},
        'status': 'ok',
        'portableRoot': paths.root,
        'accessToken': 'must-not-leak',
        'endpoint': 'https://cloud.invalid/pull?client_secret=hunter2&cursor=4',
      });
      final text = await File(report.path).readAsString();
      final document = jsonDecode(text) as Map;

      expect(File(report.path).parent.path, paths.diagnostics);
      expect(document['format'], 'still-diagnostics');
      expect((document['report'] as Map)['status'], 'ok');
      expect(text, isNot(contains(paths.root)));
      expect(text, isNot(contains('must-not-leak')));
      expect(text, isNot(contains('hunter2')));
    },
  );

  test('deletes only direct backup children', () async {
    await File(paths.stateFile).writeAsString('state');
    final backup = await service.createBackup();
    await service.deleteBackup(backup.path);
    expect(await File(backup.path).exists(), isFalse);

    final outside = File(
      '${paths.root}${Platform.pathSeparator}outside.stillbackup',
    );
    await outside.writeAsString('do not delete');
    await expectLater(
      service.deleteBackup(outside.path),
      throwsA(isA<PortableBackupException>()),
    );
    expect(await outside.exists(), isTrue);
  });
}

class _RestoreBridge implements CoreBridge {
  _RestoreBridge(this.paths);
  final PortablePaths paths;
  final commands = <String>[];
  bool failRestore = false, failValidation = false;
  Future<void> Function()? beforeRestore;
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    expect(operation, 'backup');
    final command = arguments['command']! as String;
    commands.add(command);
    final database = File('${paths.root}${Platform.pathSeparator}wallpaper.db');
    switch (command) {
      case 'export_database':
        return (await database.copy(
          '${paths.temporary}${Platform.pathSeparator}export.sqlite',
        )).path;
      case 'validate_restore_database':
        if (failValidation)
          throw const FormatException('Invalid SQLite backup');
        return null;
      case 'restore_database':
        await beforeRestore?.call();
        if (failRestore) throw StateError('database restore is busy');
        final source = arguments['path'] as String?;
        await database.writeAsBytes(
          source == null ? [] : await File(source).readAsBytes(),
        );
        return null;
      default:
        throw UnsupportedError(command);
    }
  }
}
