import 'dart:convert';
import 'dart:io';

import '../models/persisted_app_data.dart';
import '../platform/portable_paths.dart';

abstract interface class AppStateRepository {
  Future<PersistedAppState> loadState();

  Future<PersistedAppSettings> loadSettings();

  Future<void> saveState(PersistedAppState state);

  Future<void> saveSettings(PersistedAppSettings settings);
}

class PortableAppStateRepository implements AppStateRepository {
  PortableAppStateRepository({required this.paths});

  static const schemaVersion = 1;

  final PortablePaths paths;
  Future<void> _operationTail = Future<void>.value();

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = _operationTail.then((_) => operation());
    _operationTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  @override
  Future<PersistedAppState> loadState() => _enqueue(
    () => _read(
      File(paths.stateFile),
      PersistedAppState.fromJson,
      const PersistedAppState(),
    ),
  );

  @override
  Future<PersistedAppSettings> loadSettings() => _enqueue(
    () => _read(
      File(paths.settingsFile),
      PersistedAppSettings.fromJson,
      const PersistedAppSettings(),
    ),
  );

  @override
  Future<void> saveState(PersistedAppState state) {
    final data = state.toJson();
    return _enqueue(() => _write(File(paths.stateFile), data));
  }

  @override
  Future<void> saveSettings(PersistedAppSettings settings) {
    final data = settings.toJson();
    return _enqueue(() => _write(File(paths.settingsFile), data));
  }

  Future<T> _read<T>(
    File file,
    T Function(Map<String, Object?> json) decode,
    T fallback,
  ) async {
    await paths.ensureLayout();
    final backup = File('${file.path}.bak');
    if (!await file.exists() && await backup.exists()) {
      await backup.rename(file.path);
    }
    if (!await file.exists()) {
      final entityType = await FileSystemEntity.type(file.path);
      if (entityType == FileSystemEntityType.notFound) return fallback;
      throw FileSystemException('Expected a regular file', file.path);
    }
    try {
      final rawBytes = await file.readAsBytes();
      final root = jsonDecode(utf8.decode(rawBytes));
      if (root is! Map<String, Object?>) {
        throw const FormatException('Root must be a JSON object');
      }
      if (root['schemaVersion'] != schemaVersion) {
        throw const FormatException('Unsupported schema version');
      }
      final payload = root['data'];
      if (payload is! Map<String, Object?>) {
        throw const FormatException('Missing data object');
      }
      final previous = root['portableRoot'];
      return decode(
        _relocatePaths(payload, previous is String ? previous : null)
            as Map<String, Object?>,
      );
    } on FormatException {
      await _quarantine(file);
      return fallback;
    } on TypeError {
      await _quarantine(file);
      return fallback;
    }
  }

  Future<void> _write(File file, Map<String, Object?> data) async {
    await paths.ensureLayout();
    final temporary = File('${file.path}.tmp');
    final backup = File('${file.path}.bak');
    final document = const JsonEncoder.withIndent('  ').convert({
      'schemaVersion': schemaVersion,
      'portableRoot': paths.root,
      'data': data,
    });
    await temporary.writeAsString('$document\n', flush: true);

    var movedOriginal = false;
    try {
      if (await backup.exists()) await backup.delete();
      if (await file.exists()) {
        await file.rename(backup.path);
        movedOriginal = true;
      }
      await temporary.rename(file.path);
      if (await backup.exists()) await backup.delete();
    } on Object {
      if (await temporary.exists()) await temporary.delete();
      if (movedOriginal && !await file.exists() && await backup.exists()) {
        await backup.rename(file.path);
      }
      rethrow;
    }
  }

  Future<void> _quarantine(File file) async {
    if (!await file.exists()) return;
    final timestamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final target = File('${file.path}.corrupt-$timestamp');
    try {
      await file.rename(target.path);
    } on FileSystemException {
      // Preserve the unreadable file when the filesystem does not allow rename.
    }
  }

  Object? _relocatePaths(Object? value, String? previous) {
    if (value is Map<String, Object?>) {
      return value.map(
        (key, item) => MapEntry(key, _relocatePaths(item, previous)),
      );
    }
    if (value is List)
      return value.map((item) => _relocatePaths(item, previous)).toList();
    if (value is! String) return value;
    final uri = Uri.tryParse(value);
    final isFileUri = uri?.scheme == 'file';
    var path = value;
    if (isFileUri) {
      try {
        path = uri!.toFilePath(
          windows:
              RegExp(r'^/[A-Za-z]:/').hasMatch(uri.path) || uri.host.isNotEmpty,
        );
      } on UnsupportedError {
        return value;
      }
    }
    String normalize(String text) => text
        .replaceFirst(RegExp(r'^\\\\\?\\'), '')
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'/+$'), '');
    path = normalize(path);
    var origin = previous == null ? null : normalize(previous);
    // Old backups did not record their origin. Only recover an owned path if
    // the matching file is actually present in the relocated directory.
    if (origin == null) {
      for (final marker in ['/sources/', '/library/items/']) {
        final index = path.lastIndexOf(marker);
        if (index < 0) continue;
        final relative = path.substring(index + 1);
        if (!relative.split('/').contains('..') &&
            File('${paths.root}/$relative').existsSync()) {
          origin = path.substring(0, index);
          break;
        }
      }
    }
    if (origin == null || (path != origin && !path.startsWith('$origin/')))
      return value;
    final relative = path
        .substring(origin.length)
        .replaceFirst(RegExp(r'^/+'), '');
    if (relative.split('/').contains('..')) return value;
    final relocated = File('${paths.root}/$relative').absolute;
    return isFileUri ? relocated.uri.toString() : relocated.path;
  }
}
