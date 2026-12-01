import 'dart:async';
import 'dart:io';

import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/app_state_repository.dart';
import 'package:still_desktop/services/core_cache_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';
import 'package:still_desktop/services/portable_data_service.dart';
import 'package:still_desktop/services/portable_log_service.dart';
import 'package:still_desktop/services/startup_service.dart';

class RecordingPortableDataStore implements PortableDataStore {
  List<PortableBackupInfo> backups = [];
  String? restoredPath;
  String? deletedPath;
  int diagnosticsCalls = 0;

  @override
  Future<PortableBackupInfo> createBackup({
    bool includeCredentials = false,
    String? password,
  }) async {
    final backup = PortableBackupInfo(
      path: '/portable/data/backups/still-test.stillbackup',
      createdAt: DateTime.utc(2026, 8, 5, 12, 30),
      bytes: 4096,
      fileCount: 7,
    );
    backups = [backup];
    return backup;
  }

  @override
  Future<void> deleteBackup(String backupPath) async {
    deletedPath = backupPath;
    backups = [];
  }

  @override
  Future<List<PortableBackupInfo>> listBackups() async => backups;

  @override
  Future<void> restoreBackup(String backupPath, {String? password}) async {
    restoredPath = backupPath;
  }

  @override
  Future<PortableDiagnosticsInfo> writeDiagnostics(
    Map<String, Object?> report,
  ) async {
    diagnosticsCalls++;
    return PortableDiagnosticsInfo(
      path: '/portable/data/diagnostics/still-test.json',
      createdAt: DateTime.utc(2026, 8, 5, 12, 31),
      bytes: 1024,
    );
  }
}

class RecordingCoreCacheStore implements CoreCacheStore {
  CoreCacheUsage usage = const CoreCacheUsage(
    bytes: 2 * 1024 * 1024,
    fileCount: 3,
  );
  int clearCalls = 0;

  @override
  Future<CoreCacheMutation> clear() async {
    clearCalls++;
    usage = CoreCacheUsage.empty;
    return const CoreCacheMutation(usage: CoreCacheUsage.empty);
  }

  @override
  Future<CoreCacheMutation> enforceLimit(int maximumBytes) async =>
      CoreCacheMutation(usage: usage);

  @override
  Future<CoreCacheUsage> inspect() async => usage;
}

class EmptyLocalLibraryStore implements LocalLibraryStore {
  const EmptyLocalLibraryStore();

  @override
  Future<List<WallpaperAsset>> importFiles(
    Iterable<String> sourcePaths,
  ) async => const [];

  @override
  Future<List<WallpaperAsset>> scan() async => const [];

  @override
  Stream<FileSystemEvent> watch() => const Stream.empty();
}

class RecordingLocalLibraryStore
    implements LocalLibraryStore, LocalLibraryDiagnostics {
  List<String> importedPaths = const [];

  @override
  LocalLibraryImportReport? lastImportReport;

  @override
  LocalLibraryScanReport? lastScanReport;

  @override
  Future<List<WallpaperAsset>> importFiles(Iterable<String> sourcePaths) async {
    importedPaths = sourcePaths.toList(growable: false);
    lastImportReport = LocalLibraryImportReport(
      requested: importedPaths.length,
      imported: 1,
      duplicates: 1,
      renamed: 1,
      rejected: 0,
      completedAt: DateTime.now().toUtc(),
    );
    return const [];
  }

  @override
  Future<List<WallpaperAsset>> scan() async {
    lastScanReport = LocalLibraryScanReport(
      available: 0,
      unreadable: 0,
      completedAt: DateTime.now().toUtc(),
    );
    return const [];
  }

  @override
  Stream<FileSystemEvent> watch() => const Stream.empty();
}

class MemoryAppStateRepository implements AppStateRepository {
  MemoryAppStateRepository({
    PersistedAppState? state,
    PersistedAppSettings? settings,
  }) : state = state ?? const PersistedAppState(),
       settings = settings ?? const PersistedAppSettings(locale: 'zh');

  PersistedAppState state;
  PersistedAppSettings settings;

  @override
  Future<PersistedAppSettings> loadSettings() async => settings;

  @override
  Future<PersistedAppState> loadState() async => state;

  @override
  Future<void> saveSettings(PersistedAppSettings value) async {
    settings = value;
  }

  @override
  Future<void> saveState(PersistedAppState value) async {
    state = value;
  }
}

class MemoryStartupService implements StartupService {
  bool enabled = false;
  Object? failure;
  int updateCalls = 0;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  Future<void> setEnabled(bool value) async {
    updateCalls++;
    if (failure case final error?) throw error;
    enabled = value;
  }
}

class MemoryLogSink implements StillLogSink {
  const MemoryLogSink();

  @override
  Future<List<Map<String, Object?>>> recent({int limit = 100}) async =>
      const [];

  @override
  Future<void> write({
    required StillLogLevel level,
    required String component,
    required String event,
    String? message,
    Map<String, Object?> data = const {},
  }) async {}
}
