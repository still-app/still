import 'dart:io';

import '../../platform/private_storage.dart';
import '../core_bridge.dart';
import 'archive.dart';
import 'layout.dart';
import 'models.dart';

/// The only metadata replacement/SQLite commit path. Staging is preverified.
final class PortableRestoreTransaction {
  const PortableRestoreTransaction(this.layout, this.coreBridge);

  final PortableBackupLayout layout;
  final CoreBridge coreBridge;

  Future<void> commit(Directory staging, String nonce) async {
    final archivedDatabase = File(
      joinRelative(staging.path, 'data/wallpaper.db'),
    );
    final currentDatabase = File(layout.paths.databaseFile);
    final archivedType = await FileSystemEntity.type(
      archivedDatabase.path,
      followLinks: false,
    );
    final currentType = await FileSystemEntity.type(
      currentDatabase.path,
      followLinks: false,
    );
    for (final type in [archivedType, currentType]) {
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw const PortableBackupException(
          'Restore database must be a regular file, not a symbolic link',
        );
      }
    }
    final restoreDatabase =
        archivedType == FileSystemEntityType.file ||
        currentType == FileSystemEntityType.file;
    final databaseArguments = <String, Object?>{
      'path': archivedType == FileSystemEntityType.file
          ? archivedDatabase.path
          : null,
    };
    if (restoreDatabase) {
      if (!coreBridge.available) {
        throw const PortableBackupException(
          'Rust core bridge is required to restore the database',
        );
      }
      // Validate/migrate an isolated SQLite copy before replacing metadata.
      await coreBridge.request('backup', {
        'command': 'validate_restore_database',
        ...databaseArguments,
      });
    }
    // Every category has local staging and rollback directories: XDG paths may
    // be on different filesystems, where rename from the global temp fails.
    final rollbacks = <Directory>[];
    final staged = <Directory>[];
    final movedCurrent = <(FileSystemEntity, String)>[];
    final installed = <FileSystemEntity>[];
    var rollbackComplete = false;
    try {
      final entries = <String, File>{};
      await for (final entity in staging.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final relative = relativeToRoot(entity.path, staging.path);
        final parts = relative.split('/');
        if (parts.length < 2)
          throw const PortableBackupException('Invalid classified entry');
        final inner = parts.skip(1).join('/');
        if (isDatabaseArtifact(inner)) continue;
        final destination = joinRelative(
          layout.directoryFor(parts.first),
          inner,
        );
        final key = Platform.isWindows
            ? destination.toLowerCase()
            : destination;
        if (entries.containsKey(key))
          throw const PortableBackupException('Backup categories overlap');
        entries[key] = entity;
      }
      // Copy and verify all replacement metadata before moving any current file.
      for (final category in layout.roots.entries) {
        final root = Directory(category.key);
        final replacement = Directory(
          '${root.path}${Platform.pathSeparator}.still-restore-$nonce',
        );
        final rollback = Directory(
          '${root.path}${Platform.pathSeparator}.still-rollback-$nonce',
        );
        await ensurePrivateDirectory(replacement.path);
        staged.add(replacement);
        await ensurePrivateDirectory(rollback.path);
        rollbacks.add(rollback);
        for (final source in entries.values) {
          final relative = relativeToRoot(source.path, staging.path).split('/');
          if (layout.directoryFor(relative.first) != root.path) continue;
          final inner = relative.skip(1).join('/');
          final copy = File(joinRelative(replacement.path, inner));
          await copy.parent.create(recursive: true);
          await source.copy(copy.path);
          if (await hashBackupFile(copy) != await hashBackupFile(source)) {
            throw const PortableBackupException(
              'Restore staging copy verification failed',
            );
          }
        }
        if (root.path == layout.paths.config) {
          await _preserveDeviceIdentity(root, replacement);
        }
      }
      for (var index = 0; index < staged.length; index++) {
        final root = Directory(layout.roots.keys.elementAt(index));
        final replacement = staged[index], rollback = rollbacks[index];
        await for (final entity in root.list(followLinks: false)) {
          final name = baseName(entity.path);
          if (isEphemeralBackupEntry(name) ||
              isDatabaseArtifact(name) ||
              name.startsWith('.still-restore-') ||
              name.startsWith('.still-rollback-'))
            continue;
          final destination = '${rollback.path}${Platform.pathSeparator}$name';
          await entity.rename(destination);
          movedCurrent.add((entity, destination));
        }
        await for (final entity in replacement.list(followLinks: false)) {
          final destination =
              '${root.path}${Platform.pathSeparator}${baseName(entity.path)}';
          installed.add(await entity.rename(destination));
        }
      }
      // Existing category and coordination markers stay in place throughout.
      final installedPaths = installed.map((entity) => entity.path).toSet();
      try {
        await layout.paths.ensureLayout();
      } finally {
        for (final base in layout.roots.keys) {
          await for (final entity in Directory(base).list(followLinks: false)) {
            final name = baseName(entity.path);
            if (!isEphemeralBackupEntry(name) &&
                !isDatabaseArtifact(name) &&
                !name.startsWith('.still-restore-') &&
                !name.startsWith('.still-rollback-') &&
                !installedPaths.contains(entity.path))
              installed.add(entity);
          }
        }
      }
      if (restoreDatabase) {
        // Never rename/unlink the live DB, WAL, SHM or journal. An external
        // writer either uses this same SQLite file or receives a busy error.
        await coreBridge.request('backup', {
          'command': 'restore_database',
          ...databaseArguments,
        });
      }
      rollbackComplete = true;
    } on Object catch (error, stack) {
      try {
        for (final entity in installed.reversed) {
          if (await entity.exists()) {
            await entity.delete(recursive: entity is Directory);
          }
        }
        for (final entry in movedCurrent.reversed) {
          final rollbackEntity = await FileSystemEntity.type(
            entry.$2,
            followLinks: false,
          );
          if (rollbackEntity == FileSystemEntityType.notFound) continue;
          final source = rollbackEntity == FileSystemEntityType.directory
              ? Directory(entry.$2)
              : File(entry.$2);
          await source.rename(entry.$1.path);
        }
        rollbackComplete = true;
      } on Object catch (recoveryError) {
        throw PortableBackupException(
          'Restore failed; original files are retained in ${rollbacks.map((value) => value.path).join(', ')}: $recoveryError',
        );
      }
      Error.throwWithStackTrace(error, stack);
    } finally {
      for (final directory in staged) {
        await cleanupBackupStaging(directory);
      }
      if (rollbackComplete) {
        for (final directory in rollbacks) {
          await cleanupBackupStaging(directory);
        }
      }
    }
  }

  // Keep this device's identity during a local restore. It is never read from
  // the archive; copying within private staging also preserves rollback safety.
  // Pending invitations are deliberately discarded, rather than restored.
  Future<void> _preserveDeviceIdentity(
    Directory root,
    Directory replacement,
  ) async {
    const relative = 'permissions/wallpaper-sync-identity-v2';
    final original = Directory(joinRelative(root.path, relative));
    final type = await FileSystemEntity.type(original.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.directory) {
      throw const PortableBackupException(
        'Device identity must be a private directory',
      );
    }
    final target = Directory(joinRelative(replacement.path, relative));
    await ensurePrivateDirectory(target.path);
    for (final name in ['certificate.pem', 'private-key.pem']) {
      final source = File('${original.path}${Platform.pathSeparator}$name');
      final fileType = await FileSystemEntity.type(
        source.path,
        followLinks: false,
      );
      if (fileType == FileSystemEntityType.notFound) continue;
      if (fileType != FileSystemEntityType.file ||
          await source.length() > 16384) {
        throw const PortableBackupException('Invalid device identity file');
      }
      final copy = File('${target.path}${Platform.pathSeparator}$name');
      createPrivateFileSync(copy.path);
      await copy.writeAsBytes(await source.readAsBytes(), flush: true);
      if (await hashBackupFile(copy) != await hashBackupFile(source)) {
        throw const PortableBackupException(
          'Device identity staging verification failed',
        );
      }
    }
  }
}
