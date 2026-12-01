import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/private_storage.dart';

int mode(String path) => FileStat.statSync(path).mode & 0xfff;

void main() {
  final posix = Platform.isLinux || Platform.isMacOS;
  late Directory scratch;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('still-private-storage-');
  });
  tearDown(() async {
    await scratch.delete(recursive: true);
  });

  test(
    'new roots are private while existing general parents are preserved',
    () async {
      await Process.run('chmod', ['755', scratch.path]);
      final root = '${scratch.path}/nested/StillData';
      await ensurePrivateDirectory(root, restrictExisting: false);
      expect(mode(root), 0x1c0);
      expect(mode('${scratch.path}/nested'), 0x1c0);
      expect(mode(scratch.path), 0x1ed);
      await Process.run('chmod', ['755', root]);
      await ensurePrivateDirectory(root, restrictExisting: false);
      expect(mode(root), 0x1ed);
    },
    skip: !posix,
  );

  test('layout repairs sensitive trees and sidecars without chmod on an existing root', () async {
    final paths = PortablePaths.discover(root: scratch.path);
    await Process.run('chmod', ['755', scratch.path]);
    await Directory(paths.permissions).create();
    final session = File(paths.syncSessionFile);
    await session.writeAsString('fake credentials');
    await Directory(paths.temporary).create();
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      await File('${paths.root}/wallpaper.db$suffix').writeAsString('fixture');
    }
    await paths.ensureLayout();
    expect(mode(scratch.path), 0x1ed);
    expect(mode(paths.permissions), 0x1c0);
    expect(mode(paths.temporary), 0x1c0);
    expect(mode(session.path), 0x180);
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      expect(mode('${paths.root}/wallpaper.db$suffix'), 0x180);
    }
  }, skip: !posix);

  test(
    'temporary session files are private before secret text is written',
    () async {
      final parent = '${scratch.path}/permissions';
      await ensurePrivateDirectory(parent);
      final temporary = '$parent/session.tmp';
      createPrivateFileSync(temporary);
      expect(mode(temporary), 0x180);
      expect(await File(temporary).length(), 0);
      await writePrivateText(temporary, 'fake credentials');
      expect(mode(temporary), 0x180);
      expect(await File(temporary).readAsString(), 'fake credentials');
    },
    skip: !posix,
  );

  test(
    'symbolic links cannot change external file or directory permissions',
    () async {
      final external = Directory('${scratch.path}/external');
      await external.create();
      final file = File('${external.path}/secret');
      await file.writeAsString('outside');
      await Process.run('chmod', ['755', external.path]);
      await Process.run('chmod', ['644', file.path]);
      final directoryLink = Link('${scratch.path}/permissions');
      final fileLink = Link('${scratch.path}/wallpaper.db');
      await directoryLink.create(external.path);
      await fileLink.create(file.path);
      await expectLater(
        protectPrivateTree(directoryLink.path),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        protectPrivateFile(fileLink.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(mode(external.path), 0x1ed);
      expect(mode(file.path), 0x1a4);
      expect(await file.readAsString(), 'outside');
    },
    skip: !posix,
  );
}
