import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../platform/portable_paths.dart';
import 'core_bridge.dart';
import 'portable_data/archive.dart';
import 'portable_data/layout.dart';
import 'portable_data/models.dart';
import 'portable_data/restore_transaction.dart';
import 'portable_log_service.dart';

export 'portable_data/models.dart';

class PortableDataService implements PortableDataStore {
  PortableDataService({required this.paths, CoreBridge? coreBridge})
    : coreBridge = coreBridge ?? const UnavailableCoreBridge();

  final PortablePaths paths;
  final CoreBridge coreBridge;

  final _archive = const PortableArchive();
  late final _layout = PortableBackupLayout(paths);

  @override
  Future<List<PortableBackupInfo>> listBackups() async {
    await paths.ensureLayout();
    final directory = Directory(paths.backups);
    final backups = <PortableBackupInfo>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith(PortableArchive.extension))
        continue;
      try {
        backups.add(await _archive.inspect(entity));
      } on Object {
        // Skip files without a supported archive header. Restore verifies bodies.
      }
    }
    backups.sort((left, right) => right.createdAt.compareTo(left.createdAt));
    return backups;
  }

  @override
  Future<PortableBackupInfo> createBackup({
    bool includeCredentials = false,
    String? password,
  }) => withExclusiveRootLease(
    coreBridge,
    () => _createBackup(
      includeCredentials: includeCredentials,
      password: password,
    ),
  );

  Future<PortableBackupInfo> _createBackup({
    bool includeCredentials = false,
    String? password,
  }) async {
    final encrypted = password != null && password.isNotEmpty;
    if (includeCredentials && !encrypted) {
      throw const PortableBackupException(
        'Credentials require a password-encrypted backup',
      );
    }
    if (encrypted && password.length < 12) {
      throw const PortableBackupException(
        'Use a backup password of at least 12 characters',
      );
    }
    await paths.ensureLayout();
    final createdAt = DateTime.now().toUtc();
    final target = File(
      '${paths.backups}${Platform.pathSeparator}still-${_timestamp(createdAt)}${PortableArchive.extension}',
    );
    final archive = File(
      '${paths.temporary}${Platform.pathSeparator}archive-${_nonce()}',
    );
    File? database;
    File? encryptedArchive;
    try {
      final entries = await _layout.persistentFiles(
        includeCredentials: includeCredentials,
      );
      if (await File(paths.databaseFile).exists()) {
        final result = await coreBridge.request('backup', {
          'command': 'export_database',
          'include_credentials': includeCredentials,
        });
        database = await _ownedTemporary(result);
        entries.add((database, 'data/wallpaper.db'));
      }
      await _archive.write(archive, entries, createdAt, includeCredentials);
      if (encrypted) {
        final result = await coreBridge.request('backup', {
          'command': 'encrypt',
          'path': archive.path,
          'password': password,
        });
        encryptedArchive = await _ownedTemporary(result);
        await encryptedArchive.rename(target.path);
      } else {
        await archive.rename(target.path);
      }
      return PortableBackupInfo(
        path: target.path,
        createdAt: createdAt,
        bytes: await target.length(),
        fileCount: entries.length,
        encrypted: encrypted,
      );
    } finally {
      for (final file in [archive, database, encryptedArchive]) {
        if (file != null && await file.exists()) await file.delete();
      }
    }
  }

  Future<File> _ownedTemporary(Object? value) async {
    if (value is! String)
      throw const PortableBackupException('Invalid backup snapshot');
    final file = File(value);
    final parent = await Directory(paths.temporary).resolveSymbolicLinks();
    final resolved = await file.resolveSymbolicLinks();
    if (!resolved.startsWith('$parent${Platform.pathSeparator}')) {
      throw const PortableBackupException(
        'Backup snapshot escaped temporary directory',
      );
    }
    return file;
  }

  static String _nonce() =>
      '${DateTime.now().toUtc().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';

  @override
  Future<void> restoreBackup(String backupPath, {String? password}) =>
      withExclusiveRootLease(
        coreBridge,
        () => _restoreBackup(backupPath, password: password),
      );

  Future<void> _restoreBackup(String backupPath, {String? password}) async {
    await paths.ensureLayout();
    final source = File(backupPath).absolute;
    if (!await source.exists())
      throw const PortableBackupException('Backup file does not exist');
    final metadata = await _archive.inspect(source);
    final nonce = _nonce();
    final staging = Directory(
      '${paths.temporary}${Platform.pathSeparator}restore-$nonce',
    );
    await staging.create(recursive: true);
    File? decrypted;
    try {
      if (metadata.encrypted) {
        if (password == null || password.isEmpty)
          throw const PortableBackupException(
            'A password is required to restore this backup',
          );
        final result = await coreBridge.request('backup', {
          'command': 'decrypt',
          'path': source.path,
          'password': password,
        });
        decrypted = await _ownedTemporary(result);
      }
      await _archive.extractAndVerify(decrypted ?? source, staging);
      await PortableRestoreTransaction(
        _layout,
        coreBridge,
      ).commit(staging, nonce);
    } finally {
      if (decrypted != null) await cleanupBackupStaging(decrypted);
      await cleanupBackupStaging(staging);
    }
  }

  @override
  Future<void> deleteBackup(String backupPath) async {
    final target = File(backupPath).absolute;
    final backupRoot = Directory(paths.backups).absolute.path;
    if (!isDirectChild(target.path, backupRoot) ||
        !target.path.endsWith(PortableArchive.extension)) {
      throw const PortableBackupException('Backup path is outside Still');
    }
    if (await target.exists()) await target.delete();
  }

  @override
  Future<PortableDiagnosticsInfo> writeDiagnostics(
    Map<String, Object?> report,
  ) async {
    await paths.ensureLayout();
    final createdAt = DateTime.now().toUtc();
    final target = File(
      '${paths.diagnostics}${Platform.pathSeparator}'
      'still-diagnostics-${_timestamp(createdAt)}.json',
    );
    final temporary = File('${target.path}.tmp');
    final document = const JsonEncoder.withIndent('  ').convert({
      'format': 'still-diagnostics',
      'version': 1,
      'createdAt': createdAt.toIso8601String(),
      'report': redactDiagnosticValue(report, paths: paths),
    });
    await temporary.writeAsString('$document\n', flush: true);
    await temporary.rename(target.path);
    return PortableDiagnosticsInfo(
      path: target.path,
      createdAt: createdAt,
      bytes: await target.length(),
    );
  }

  static String _timestamp(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}'
      '${value.month.toString().padLeft(2, '0')}'
      '${value.day.toString().padLeft(2, '0')}-'
      '${value.hour.toString().padLeft(2, '0')}'
      '${value.minute.toString().padLeft(2, '0')}'
      '${value.second.toString().padLeft(2, '0')}-'
      '${value.millisecond.toString().padLeft(3, '0')}';
}
