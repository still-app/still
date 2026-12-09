import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'private_storage_windows.dart';

typedef _MkdirNative = Int32 Function(Pointer<Utf8>, Uint32);
typedef _MacMkdirNative = Int32 Function(Pointer<Utf8>, Uint16);
typedef _ChmodAtNative = Int32 Function(Int32, Pointer<Utf8>, Uint32, Int32);
typedef _MacChmodAtNative = Int32 Function(Int32, Pointer<Utf8>, Uint16, Int32);
typedef _ErrnoNative = Pointer<Int32> Function();

bool get _unix => Platform.isLinux || Platform.isMacOS;

final class _UnixPermissions {
  static final _library = DynamicLibrary.process();
  static final _mkdir = Platform.isMacOS
      ? _library
            .lookupFunction<_MacMkdirNative, int Function(Pointer<Utf8>, int)>(
              'mkdir',
            )
      : _library.lookupFunction<_MkdirNative, int Function(Pointer<Utf8>, int)>(
          'mkdir',
        );
  static final _chmodAt = Platform.isMacOS
      ? _library.lookupFunction<
          _MacChmodAtNative,
          int Function(int, Pointer<Utf8>, int, int)
        >('fchmodat')
      : _library.lookupFunction<
          _ChmodAtNative,
          int Function(int, Pointer<Utf8>, int, int)
        >('fchmodat');
  static final _errno = _library
      .lookupFunction<_ErrnoNative, Pointer<Int32> Function()>(
        Platform.isMacOS ? '__error' : '__errno_location',
      );

  static void call(String path, int Function(Pointer<Utf8>) operation) {
    if (path.contains('\u0000'))
      throw FileSystemException('Invalid private storage path', path);
    final name = path.toNativeUtf8();
    try {
      if (operation(name) != 0) {
        throw FileSystemException(
          'Could not protect private storage',
          path,
          OSError('Permission operation failed', _errno().value),
        );
      }
    } finally {
      malloc.free(name);
    }
  }

  static void mkdir(String path) => call(path, (name) => _mkdir(name, 0x1c0));
  static void protect(String path, int mode) => call(
    path,
    (name) => _chmodAt(
      Platform.isMacOS ? -2 : -100,
      name,
      mode,
      Platform.isMacOS ? 0x20 : 0x100,
    ),
  );
}

/// Newly created directories are private. Existing caller-selected roots and
/// their parents retain their permissions when restrictExisting is false.
void ensurePrivateDirectorySync(String path, {bool restrictExisting = true}) {
  final directory = Directory(path);
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.link &&
      !restrictExisting &&
      directory.existsSync())
    return;
  if (type == FileSystemEntityType.notFound) {
    final parent = directory.parent;
    if (parent.path == directory.path)
      throw FileSystemException('Cannot create private storage root', path);
    ensurePrivateDirectorySync(parent.path, restrictExisting: false);
    try {
      if (_unix) {
        _UnixPermissions.mkdir(path);
      } else if (Platform.isWindows) {
        WindowsPrivateStorage.createDirectory(path);
      } else {
        directory.createSync();
      }
    } on FileSystemException {
      if (FileSystemEntity.typeSync(path, followLinks: false) !=
          FileSystemEntityType.directory)
        rethrow;
    }
  } else if (type != FileSystemEntityType.directory) {
    throw FileSystemException(
      'Private storage must be a directory, not a symbolic link',
      path,
    );
  }
  if (_unix && (restrictExisting || type == FileSystemEntityType.notFound)) {
    _UnixPermissions.protect(path, 0x1c0);
  }
  if (Platform.isWindows &&
      (restrictExisting || type == FileSystemEntityType.notFound)) {
    WindowsPrivateStorage.protect(path, directory: true);
  }
}

Future<void> ensurePrivateDirectory(
  String path, {
  bool restrictExisting = true,
}) async =>
    ensurePrivateDirectorySync(path, restrictExisting: restrictExisting);

/// Uses fchmodat(NO_FOLLOW), never raw open/close on live SQLite files. Such a
/// close would discard locks owned by another SQLite connection in this process.
void protectPrivateFileSync(String path, {bool missingOk = true}) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound && missingOk) return;
  if (type != FileSystemEntityType.file) {
    throw FileSystemException(
      'Private storage must be a regular file, not a symbolic link',
      path,
    );
  }
  if (_unix) {
    try {
      _UnixPermissions.protect(path, 0x180);
    } on FileSystemException catch (error) {
      if (missingOk && error.osError?.errorCode == 2) return;
      rethrow;
    }
  }
  if (Platform.isWindows) {
    WindowsPrivateStorage.protect(path, directory: false, missingOk: missingOk);
  }
}

Future<void> protectPrivateFile(String path, {bool missingOk = true}) async =>
    protectPrivateFileSync(path, missingOk: missingOk);

void protectPrivateTreeSync(String path) {
  ensurePrivateDirectorySync(path);
  for (final entry in Directory(path).listSync(followLinks: false)) {
    if (entry is Directory) {
      protectPrivateTreeSync(entry.path);
    } else {
      protectPrivateFileSync(entry.path, missingOk: false);
    }
  }
}

Future<void> protectPrivateTree(String path) async =>
    protectPrivateTreeSync(path);

/// Use inside an already private managed directory. The empty file is
/// protected before any secret bytes are written.
void createPrivateFileSync(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    if (Platform.isWindows) {
      WindowsPrivateStorage.createFile(path);
    } else {
      File(path).createSync(exclusive: true);
    }
  }
  protectPrivateFileSync(path, missingOk: false);
}

void writePrivateTextSync(String path, String text) {
  createPrivateFileSync(path);
  File(path).writeAsStringSync(text, flush: true);
}

Future<void> writePrivateText(String path, String text) async {
  createPrivateFileSync(path);
  await File(path).writeAsString(text, flush: true);
}

int _atomicWriteSeq = 0;

/// Restores `<path>.bak` if a previous atomic commit moved the target before
/// completing the replacement rename.
Future<void> recoverAtomicFileBackup(String path) async {
  final target = File(path);
  final backup = File('$path.bak');
  if (!await target.exists() && await backup.exists()) {
    await backup.rename(target.path);
  }
}

/// Atomically writes [content] to [path] via a unique sibling `.tmp` file and
/// `.bak` rollback guard, enforcing owner-only permissions when [protect] is
/// enabled.
Future<void> writeAtomicPrivateText(
  String path,
  String content, {
  bool protect = true,
}) async {
  final target = File(path);
  final suffix =
      '$pid-${DateTime.now().microsecondsSinceEpoch}-${_atomicWriteSeq++}';
  final temp = File('$path.$suffix.tmp');
  final backup = File('$path.bak');
  if (protect) {
    await writePrivateText(temp.path, content);
  } else {
    await temp.writeAsString(content, flush: true);
  }
  var hadPrevious = false;
  try {
    if (await target.exists()) {
      if (await backup.exists()) await backup.delete();
      await target.rename(backup.path);
      hadPrevious = true;
    }
    await temp.rename(target.path);
    if (protect) {
      await protectPrivateFile(target.path, missingOk: false);
    }
    if (hadPrevious && await backup.exists()) {
      await backup.delete();
    }
  } on Object {
    if (hadPrevious && await backup.exists()) {
      if (await target.exists()) await target.delete();
      await backup.rename(target.path);
    }
    rethrow;
  } finally {
    if (await temp.exists()) await temp.delete();
  }
}
