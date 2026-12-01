import 'dart:io';

import '../../platform/portable_paths.dart';
import 'models.dart';

/// Maps portable archive categories onto the current physical storage layout.
final class PortableBackupLayout {
  const PortableBackupLayout(this.paths);

  final PortablePaths paths;

  Future<List<(File, String)>> persistentFiles({
    required bool includeCredentials,
  }) async {
    final values = <(File, String)>[];
    for (final category in roots.entries) {
      final root = Directory(category.key).absolute;
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final relative = relativeToRoot(entity.absolute.path, root.path);
        final parts = relative.split('/');
        if (parts.isEmpty || isEphemeralBackupEntry(parts.first)) continue;
        final comparison = Platform.isWindows
            ? relative.toLowerCase()
            : relative;
        if (isDeviceBoundBackupPath(relative)) continue;
        if (comparison.endsWith('.tmp') || isDatabaseArtifact(relative))
          continue;
        final storageClass = paths.mode == 'portable'
            ? legacyStorageClass(parts.first)
            : category.value;
        if (!includeCredentials &&
            storageClass == 'config' &&
            (comparison.startsWith('permissions/sync-session.json') ||
                comparison.startsWith('permissions/sync-device.json') ||
                comparison.startsWith('permissions/wallpaper-sync-peers.json')))
          continue;
        values.add((entity, '$storageClass/$relative'));
      }
    }
    values.sort((left, right) => left.$2.compareTo(right.$2));
    return values;
  }

  // Archive paths describe categories, never machine-specific XDG locations.
  // Portable profiles share one directory while installed profiles use three.
  Map<String, String> get roots => {
    paths.data: 'data',
    if (paths.config != paths.data) paths.config: 'config',
    if (paths.state != paths.data && paths.state != paths.config)
      paths.state: 'state',
  };

  String directoryFor(String storageClass) => switch (storageClass) {
    'config' => paths.config,
    'state' => paths.state,
    'data' => paths.data,
    _ => throw const PortableBackupException('Invalid backup storage category'),
  };
}

const _ephemeralTopLevels = {
  'backups',
  'cache',
  'diagnostics',
  'logs',
  'temp',
  '.still-root.lock',
  '.still-instance.lock',
  '.still-root.epoch',
  '.still-storage.json',
  '.still-profile.json',
  'active-root.json',
};

bool isEphemeralBackupEntry(String name) =>
    _ephemeralTopLevels.contains(
      Platform.isWindows ? name.toLowerCase() : name,
    ) ||
    const {
      '.still-root.lock',
      '.still-instance.lock',
      '.still-root.epoch',
    }.contains(name.toLowerCase()) ||
    name.toLowerCase().startsWith('.still-root.epoch.tmp-') ||
    name.toLowerCase().startsWith('.still-restore-') ||
    name.toLowerCase().startsWith('.still-rollback-');

String legacyStorageClass(String name) {
  final key = name.toLowerCase();
  if (const {'permissions', 'sync', 'plugin-config'}.contains(key) ||
      key == 'settings.json' ||
      key.startsWith('settings.json.') ||
      key == 'automation.json' ||
      key.startsWith('automation.json.'))
    return 'config';
  if (key == 'plugin-state' ||
      key == 'state.json' ||
      key.startsWith('state.json.'))
    return 'state';
  return 'data';
}

bool isDatabaseArtifact(String name) {
  final value = Platform.isWindows ? name.toLowerCase() : name;
  return value == 'wallpaper.db' ||
      value.startsWith('wallpaper.db-') ||
      value.startsWith('wallpaper.db.');
}

Future<void> cleanupBackupStaging(FileSystemEntity entity) async {
  try {
    if (await entity.exists()) {
      await entity.delete(recursive: entity is Directory);
    }
  } on FileSystemException {
    // A completed restore must not be reported as failed (and resume stale
    // in-memory writers) just because disposable staging cleanup was blocked.
    // Material remains in private temp or category-local staging directories.
  }
}

bool isSafeArchivePath(String path) {
  if (path.isEmpty ||
      path.startsWith('/') ||
      path.contains('\\') ||
      path.contains(':')) {
    return false;
  }
  final parts = path.split('/');
  return !parts.any((part) => part.isEmpty || part == '.' || part == '..') &&
      !isEphemeralBackupEntry(parts.first) &&
      !isDeviceBoundBackupPath(path);
}

// Restoring one device's TLS private key on another device would clone its LAN
// identity. This is excluded even when a backup includes account credentials.
bool isDeviceBoundBackupPath(String path) {
  final parts = path.toLowerCase().split('/');
  if (parts.isNotEmpty &&
      const {'config', 'data', 'state'}.contains(parts.first)) {
    parts.removeAt(0);
  }
  return parts.length >= 2 &&
      parts.first == 'permissions' &&
      (parts[1] == 'wallpaper-sync-identity-v2' ||
          parts[1].startsWith('.wallpaper-sync-identity-v2-') ||
          parts[1] == 'wallpaper-sync-pairing-v2.json' ||
          parts[1].startsWith('wallpaper-sync-pairing-v2.json.'));
}

String relativeToRoot(String path, String root) {
  final prefix = root.endsWith(Platform.pathSeparator)
      ? root
      : '$root${Platform.pathSeparator}';
  if (!path.startsWith(prefix)) {
    throw const PortableBackupException('Data path escaped portable root');
  }
  return path.substring(prefix.length).replaceAll(Platform.pathSeparator, '/');
}

String joinRelative(String root, String relative) =>
    [root, ...relative.split('/')].join(Platform.pathSeparator);

bool isDirectChild(String path, String parent) {
  final prefix = parent.endsWith(Platform.pathSeparator)
      ? parent
      : '$parent${Platform.pathSeparator}';
  if (!path.startsWith(prefix)) return false;
  return !path.substring(prefix.length).contains(Platform.pathSeparator);
}

String baseName(String path) =>
    path.split(Platform.pathSeparator).where((part) => part.isNotEmpty).last;
