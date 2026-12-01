import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/portable_data_service.dart';

class _Bridge implements CoreBridge, RootLeaseBridge {
  _Bridge({this.encryptedPath});
  final String? encryptedPath;
  @override
  bool get available => true;
  @override
  Future<T> withExclusiveRootLease<T>(Future<T> Function() action) => action();
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (arguments['command'] == 'encrypt') return encryptedPath;
    throw StateError('An invalid archive must not reach SQLite');
  }
}

Future<File> _archive(
  PortablePaths paths,
  List<String> entries, {
  int? count,
  String? checksum,
  List<int> suffix = const [],
}) async {
  final body = utf8.encode('archived replacement');
  return File('${paths.backups}/invalid.stillbackup').writeAsBytes([
    ...utf8.encode(
      '${jsonEncode({'format': 'still-portable-backup', 'version': 2, 'createdAt': '2026-11-24T00:00:00Z', 'fileCount': count ?? entries.length})}\n',
    ),
    for (final path in entries) ...[
      ...utf8.encode(
        '${jsonEncode({'path': path, 'size': body.length, 'sha256': checksum ?? sha256.convert(body).toString()})}\n',
      ),
      ...body,
    ],
    ...utf8.encode('{"end":true}\n'),
    ...suffix,
  ]);
}

void main() {
  late Directory root;
  late PortablePaths paths;
  late PortableDataService service;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('still-archive-validation-');
    paths = PortablePaths.discover(root: root.path);
    await paths.ensureLayout();
    await File(paths.settingsFile).writeAsString('live preferences');
    await File(paths.stateFile).writeAsString('live selection');
    service = PortableDataService(paths: paths, coreBridge: _Bridge());
  });
  tearDown(() => root.delete(recursive: true));

  Future<void> rejectsWithoutReplacing(File archive) async {
    await expectLater(
      service.restoreBackup(archive.path),
      throwsA(isA<PortableBackupException>()),
    );
    expect(await File(paths.settingsFile).readAsString(), 'live preferences');
    expect(await File(paths.stateFile).readAsString(), 'live selection');
    expect(await Directory(paths.temporary).list().toList(), isEmpty);
    expect(
      await root
          .list()
          .where((e) => e.path.contains('.still-rollback-'))
          .toList(),
      isEmpty,
    );
  }

  for (final path in [
    '../state.json',
    'data/../state.json',
    r'data\state.json',
    'data/C:/state.json',
    'data/.still-root.lock',
    'data/wallpaper.db-wal',
    'config/wallpaper.db',
    'unknown/state.json',
    'config/permissions/wallpaper-sync-identity-v2/private-key.pem',
    'data/permissions/wallpaper-sync-identity-v2/certificate.pem',
    'config/permissions/.wallpaper-sync-identity-v2-staging/private-key.pem',
    'config/permissions/wallpaper-sync-pairing-v2.json',
    'config/permissions/wallpaper-sync-pairing-v2.json.bak',
  ]) {
    test('rejects unsafe archive entry $path before replacement', () async {
      await rejectsWithoutReplacing(await _archive(paths, [path]));
    });
  }

  test('rejects duplicate entries before replacement', () async {
    await rejectsWithoutReplacing(
      await _archive(paths, ['state/state.json', 'state/state.json']),
    );
  });
  test('rejects categories colliding in a portable layout', () async {
    await rejectsWithoutReplacing(
      await _archive(paths, ['config/settings.json', 'data/settings.json']),
    );
  });
  test('rejects incomplete or extra manifests and trailing bytes', () async {
    for (final count in [0, 2]) {
      await rejectsWithoutReplacing(
        await _archive(paths, ['state/state.json'], count: count),
      );
    }
    await rejectsWithoutReplacing(
      await _archive(paths, ['state/state.json'], suffix: [1]),
    );
  });
  test('rejects checksums before any metadata replacement', () async {
    await rejectsWithoutReplacing(
      await _archive(paths, ['state/state.json'], checksum: 'invalid'),
    );
  });
  test(
    'native encrypted results must belong to the private temporary root',
    () async {
      final outside = File('${root.path}/unrelated.age');
      await outside.writeAsString('do not move or remove');
      service = PortableDataService(
        paths: paths,
        coreBridge: _Bridge(encryptedPath: outside.path),
      );
      await expectLater(
        service.createBackup(password: 'fake-long-password'),
        throwsA(isA<PortableBackupException>()),
      );
      expect(await outside.readAsString(), 'do not move or remove');
      expect(await Directory(paths.temporary).list().toList(), isEmpty);
      expect(await service.listBackups(), isEmpty);
    },
  );
}
