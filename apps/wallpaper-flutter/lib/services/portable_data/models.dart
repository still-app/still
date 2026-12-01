import 'dart:io';

class PortableBackupInfo {
  const PortableBackupInfo({
    required this.path,
    required this.createdAt,
    required this.bytes,
    required this.fileCount,
    this.encrypted = false,
  });

  final String path;
  final DateTime createdAt;
  final int bytes;
  final int fileCount;
  final bool encrypted;

  String get fileName => File(path).uri.pathSegments.last;
}

class PortableDiagnosticsInfo {
  const PortableDiagnosticsInfo({
    required this.path,
    required this.createdAt,
    required this.bytes,
  });

  final String path;
  final DateTime createdAt;
  final int bytes;
}

abstract interface class PortableDataStore {
  Future<List<PortableBackupInfo>> listBackups();

  Future<PortableBackupInfo> createBackup({
    bool includeCredentials = false,
    String? password,
  });

  /// Verifies the complete archive before replacing any persistent data.
  /// Metadata uses a same-filesystem rollback directory. SQLite is restored
  /// transactionally in place so other connections keep the live database.
  Future<void> restoreBackup(String backupPath, {String? password});

  Future<void> deleteBackup(String backupPath);

  Future<PortableDiagnosticsInfo> writeDiagnostics(Map<String, Object?> report);
}

class PortableBackupException implements Exception {
  const PortableBackupException(this.message);

  final String message;

  @override
  String toString() => message;
}
