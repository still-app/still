import 'dart:convert';
import 'dart:io';

import '../services/core_bridge.dart';

import 'private_storage.dart';

class PortablePaths {
  static int _writeProbeSequence = 0;

  PortablePaths._(String root)
    : this._layout(
        root: root,
        config: root,
        data: root,
        cache: _join(root, 'cache'),
        state: root,
        temporary: _join(root, 'temp'),
        mode: 'portable',
      );

  PortablePaths._layout({
    required this.root,
    required this.config,
    required this.data,
    required this.cache,
    required this.state,
    required this.temporary,
    required this.mode,
    this.runtime,
  }) : library = _join(data, 'library'),
       libraryItems = _join(data, 'library', 'items'),
       thumbnails = _join(cache, 'thumbnails'),
       drivers = _join(data, 'drivers'),
       driverData = _join(data, 'driver-data'),
       sync = _join(config, 'sync'),
       permissions = _join(config, 'permissions'),
       backups = _join(data, 'backups'),
       exports = _join(data, 'exports'),
       diagnostics = _join(state, 'diagnostics'),
       logs = _join(state, 'logs'),
       stateFile = _join(state, 'state.json'),
       settingsFile = _join(config, 'settings.json');

  static String _normalizeResolvedPath(String value) {
    if (!Platform.isWindows) return value;
    if (value.startsWith(r'\\?\UNC\')) {
      final unc = r'\\' + value.substring(8);
      return unc.length < 248 ? unc : value;
    }
    if (value.startsWith(r'\\?\')) {
      final stripped = value.substring(4);
      return stripped.length < 248 ? stripped : value;
    }
    return value;
  }

  /// Consume the core's resolved layout; platform defaults live only in Rust.
  factory PortablePaths.fromStorageLayout(Map<String, Object?> value) {
    String path(String key) {
      final raw = value[key];
      if (raw is! String || !Directory(raw).isAbsolute) {
        throw FormatException('Invalid storage directory: $key');
      }
      return _normalizeResolvedPath(raw);
    }

    final mode = value['mode'];
    if (value['schemaVersion'] != 1 ||
        (mode != 'portable' && mode != 'installed')) {
      throw const FormatException('Unsupported storage layout');
    }
    final root = path('root');
    final data = path('data');
    if (root != data) throw const FormatException('Invalid data anchor');
    return PortablePaths._layout(
      root: root,
      config: path('config'),
      data: data,
      cache: path('cache'),
      state: path('state'),
      temporary: path('temporary'),
      mode: mode as String,
      runtime: value['runtime'] == null ? null : path('runtime'),
    );
  }

  /// Explicit roots construct portable fixtures; default discovery belongs to
  /// the shared Rust resolver and never contains a second XDG implementation.
  factory PortablePaths.discover({
    String? executablePath,
    String? root,
    String? operatingSystem,
    Map<String, String>? environment,
    String? libraryPath,
  }) {
    if (root != null) return PortablePaths._(Directory(root).absolute.path);
    final resolution = NativeCoreBridge.resolveStoragePathsSync(
      executablePath: executablePath,
      operatingSystem: operatingSystem,
      environment: environment,
      libraryPath: libraryPath,
    );
    final layout = resolution['layout'];
    if (layout is! Map) throw const FormatException('Missing storage layout');
    return PortablePaths.fromStorageLayout(Map<String, Object?>.from(layout));
  }

  final String root;
  final String config;
  final String data;
  final String state;
  final String mode;
  final String? runtime;
  final String library;
  final String libraryItems;
  final String cache;
  final String thumbnails;
  final String drivers;
  final String driverData;
  final String sync;
  final String permissions;
  final String backups;
  final String exports;
  final String diagnostics;
  final String logs;
  final String temporary;
  final String stateFile;
  final String settingsFile;

  Map<String, Object?> get storageLayout => {
    'schemaVersion': 1,
    'mode': mode,
    'root': root,
    'config': config,
    'data': data,
    'cache': cache,
    'state': state,
    'temporary': temporary,
    'runtime': runtime,
  };

  String get databaseFile => _join(data, 'wallpaper.db');
  String get automationFile => _join(config, 'automation.json');

  String get driverTrustFile => _join(permissions, 'platform-drivers.json');
  String get platformDriverSelectionFile =>
      _join(permissions, 'active-platform-driver.json');
  String get syncConfigurationFile => _join(sync, 'service.json');
  String get syncStateFile => _join(sync, 'state.json');
  String get syncSessionFile => _join(permissions, 'sync-session.json');
  String get syncDeviceFile => _join(permissions, 'sync-device.json');
  String get libraryCatalogFile => _join(library, 'catalog.json');

  Future<void> ensureLayout() async {
    await ensurePrivateDirectory(root, restrictExisting: false);
    for (final path in [
      config,
      state,
      library,
      libraryItems,
      cache,
      thumbnails,
      drivers,
      driverData,
      sync,
      backups,
      exports,
      diagnostics,
      logs,
    ]) {
      await Directory(path).create(recursive: true);
    }
    await protectPrivateTree(permissions);
    await ensurePrivateDirectory(temporary);
    // On Windows, SQLite holds exclusive handles on active DB / WAL / SHM files;
    // calling CreateFile to rewrite DACLs while open raises ERROR_SHARING_VIOLATION.
    // The parent data directory already enforces owner-only permissions on Windows.
    if (!Platform.isWindows) {
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        await protectPrivateFile('$databaseFile$suffix');
      }
    }
    final probe = File(
      _join(temporary, '.write-probe-$pid-${_writeProbeSequence++}'),
    );
    try {
      await probe.writeAsString('still', flush: true);
      await probe.delete();
    } on FileSystemException catch (error) {
      throw PortableDirectoryException(root, error.message);
    }
  }

  Future<bool> containsResolved(String path) async {
    final resolved = await File(path).resolveSymbolicLinks();
    for (final directory in {data, config, cache, state, temporary}) {
      final base = await Directory(directory).resolveSymbolicLinks();
      if (resolved == base ||
          resolved.startsWith('$base${Platform.pathSeparator}')) {
        return true;
      }
    }
    return false;
  }

  static String _join(String first, String second, [String? third]) {
    final separator = Platform.pathSeparator;
    final value = '$first$separator$second';
    return third == null ? value : '$value$separator$third';
  }
}

/// Remember a user-selected root without moving or changing any user data.
Future<void> rememberDataRoot(
  String selectedRoot,
  Iterable<String> alternatives,
) async {
  final directory = Directory(selectedRoot);
  await ensurePrivateDirectory(selectedRoot, restrictExisting: false);
  final resolved = await directory.resolveSymbolicLinks();
  final target = File(PortablePaths._join(directory.path, 'active-root.json'));
  final targetType = await FileSystemEntity.type(
    target.path,
    followLinks: false,
  );
  if (targetType != FileSystemEntityType.notFound &&
      targetType != FileSystemEntityType.file) {
    throw FileSystemException(
      'active-root.json is not a regular file; it was not replaced.',
      target.path,
    );
  }
  final suffix = '$pid-${DateTime.now().microsecondsSinceEpoch}';
  final temporary = File('${target.path}.$suffix.tmp');
  final backup = File('${target.path}.$suffix.bak');
  await temporary.writeAsString(
    '${jsonEncode({'schemaVersion': 1, 'selectedRoot': resolved})}\n',
    flush: true,
  );
  var hadPrevious = false;
  try {
    if (targetType == FileSystemEntityType.file) {
      await target.rename(backup.path);
      hadPrevious = true;
    }
    await temporary.rename(target.path);
    for (final alternative in alternatives) {
      final otherDirectory = Directory(alternative);
      if (!await otherDirectory.exists() ||
          await otherDirectory.resolveSymbolicLinks() == resolved)
        continue;
      final other = File(PortablePaths._join(alternative, 'active-root.json'));
      final type = await FileSystemEntity.type(other.path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        throw FileSystemException(
          'The other active-root.json is a directory; it was not removed.',
          other.path,
        );
      }
      if (type != FileSystemEntityType.notFound) await other.delete();
    }
    if (hadPrevious) await backup.delete();
  } on Object {
    if (hadPrevious && await backup.exists()) {
      if (await target.exists()) await target.delete();
      await backup.rename(target.path);
    } else if (await target.exists()) {
      await target.delete();
    }
    rethrow;
  } finally {
    if (await temporary.exists()) await temporary.delete();
  }
}

class PortableDataRootConflictException implements Exception {
  const PortableDataRootConflictException(
    this.preferredRoot,
    this.legacyRoot, {
    this.reason,
  });

  final String preferredRoot;
  final String legacyRoot;
  final String? reason;

  @override
  String toString() =>
      'Two Still data directories contain persistent data: '
      '$preferredRoot and $legacyRoot. Choose one with STILL_DATA_DIR '
      '(CLI: --portable-root). No data was moved.${reason == null ? '' : ' $reason'}';
}

class PortableDirectoryException implements Exception {
  const PortableDirectoryException(this.path, this.reason);

  final String path;
  final String reason;

  @override
  String toString() => 'Portable directory is not writable: $path ($reason)';
}
