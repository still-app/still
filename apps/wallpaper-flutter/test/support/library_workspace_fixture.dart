import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';
import 'package:still_desktop/services/source_manager.dart';

import 'ui_test_core.dart';

const workspaceAssetId = '3a46ba55-0289-4886-97bc-519d26b51d05';

WallpaperAsset workspacePicture({
  String id = workspaceAssetId,
  String file = 'iceland-coast.png',
  String title = 'Local filename',
}) {
  final path = File('test/fixtures/images/$file').absolute.path;
  return WallpaperAsset(
    id: id,
    title: title,
    assetPath: path,
    sourceUri: File(path).uri.toString(),
    source: WallpaperSource.local,
    sourceDetail: 'localLibrary',
    width: 128,
    height: 128,
    fileSize: '',
    author: '',
    license: '',
    palette: const [],
    thumbnailPath: path,
  );
}

class WorkspaceStore
    implements
        LocalLibraryStore,
        LocalLibraryDiagnostics,
        LocalLibraryIdentityMigration,
        RecoverableLocalLibraryWatch {
  List<WallpaperAsset> assets = [workspacePicture()];
  final changes = StreamController<FileSystemEvent>.broadcast();
  Completer<List<WallpaperAsset>>? importing;
  final importStarted = Completer<void>();
  int scans = 0, imports = 0, watches = 0;
  @override
  Map<String, String> migratedAssetIds = {};
  @override
  LocalLibraryScanReport? lastScanReport;
  @override
  LocalLibraryImportReport? lastImportReport;
  @override
  Future<List<WallpaperAsset>> scan() async {
    scans++;
    lastScanReport = LocalLibraryScanReport(
      available: assets.length,
      unreadable: 0,
      completedAt: DateTime.utc(2026),
    );
    return List.of(assets);
  }

  @override
  Future<List<WallpaperAsset>> importFiles(Iterable<String> paths) async {
    imports++;
    if (!importStarted.isCompleted) importStarted.complete();
    if (importing case final gate?) assets = await gate.future;
    lastImportReport = LocalLibraryImportReport(
      requested: paths.length,
      imported: 1,
      duplicates: 0,
      renamed: 0,
      rejected: 0,
      completedAt: DateTime.utc(2026),
    );
    return List.of(assets);
  }

  @override
  Stream<FileSystemEvent> watch() {
    watches++;
    return changes.stream;
  }
}

class WorkspaceCore extends MemoryCoreBridge {
  WorkspaceCore() {
    final local = workspacePicture();
    records = [
      {
        'id': local.id,
        'local_path': local.assetPath,
        'title': 'Source title',
        'description': 'Source story',
        'source_plugin_id': 'source.example',
        'source_page_url': 'https://example.com/photo',
        'width': 2560,
        'height': 1440,
        'metadata': {'source_instance_id': null},
        'attribution': {
          'author': 'Photographer',
          'license': 'Source license',
          'text': 'Source credit',
        },
      },
    ];
  }
  late List<Map<String, Object?>> records;
  List<String> memberships = ['a', 'b'];
  final favorites = <String>{};
  final favoriteCalls = <bool>[];
  Completer<Object?>? favoriteGate;
  Completer<void>? favoriteRestoreGate;
  Completer<void>? favoriteStarted;
  Completer<void>? favoriteReadStarted;
  final overrides = <String, String>{};
  int revision = 0;
  Map<String, Object?> get document => {
    'assetId': workspaceAssetId,
    'revision': '$revision',
    'original': {
      'title': 'Source title',
      'description': 'Source story',
      'author': 'Photographer',
      'license': 'Source license',
      'sourceUri': 'https://example.com/photo',
      'attributionText': 'Source credit',
    },
    'overrides': Map.of(overrides),
  };
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    switch (operation) {
      case 'snapshot':
        return {
          'assets': records,
          'sourceMemberships': [
            for (final id in memberships)
              {'assetId': workspaceAssetId, 'sourceInstanceId': id},
          ],
        };
      case 'import_favorites':
        favorites.addAll((arguments['asset_ids'] as List).cast<String>());
        final result = [
          for (final id in favorites) {'asset_id': id},
        ];
        final gate = favoriteRestoreGate;
        favoriteRestoreGate = null;
        favoriteReadStarted?.complete();
        favoriteReadStarted = null;
        await gate?.future;
        return result;
      case 'set_favorite':
        final value = arguments['favorite'] as bool;
        favoriteCalls.add(value);
        final gate = favoriteGate;
        favoriteGate = null;
        favoriteStarted?.complete();
        favoriteStarted = null;
        await gate?.future;
        final id = arguments['asset_id'] as String;
        if (value) {
          favorites.add(id);
        } else {
          favorites.remove(id);
        }
        return null;
      case 'library_metadata':
        if (arguments['command'] == 'list')
          return overrides.isEmpty ? [] : [document];
        if (arguments['command'] == 'save') {
          expect(arguments['expected_revision'], '$revision');
          for (final entry in (arguments['patch'] as Map).entries) {
            if (entry.value == null) {
              overrides.remove(entry.key);
            } else {
              overrides[entry.key as String] = entry.value as String;
            }
          }
          revision++;
        }
        return document;
    }
    return super.request(operation, arguments);
  }
}

class WorkspaceFixture {
  WorkspaceFixture._(
    this.controller,
    this.core,
    this.store,
    this.sources,
    this.events,
  );
  final LibraryWorkspaceController controller;
  final WorkspaceCore core;
  final WorkspaceStore store;
  final SourceManager sources;
  final List<LibraryChange> events;

  static Future<WorkspaceFixture> create({
    LibrarySavedState restored = const LibrarySavedState(),
    Map<String, String> migrations = const {},
    WorkspaceCore? backend,
  }) async {
    final root = await Directory.systemTemp.createTemp('still-workspace-');
    addTearDown(() => root.delete(recursive: true));
    final core = backend ?? WorkspaceCore();
    final store = WorkspaceStore()..migratedAssetIds = migrations;
    final events = <LibraryChange>[];
    final controller = LibraryWorkspaceController(
      core: core,
      localStore: store,
      libraryItemsPath: root.path,
      metadata: LibraryMetadataService(core),
      contentPolicy: ContentPolicyController(core),
      sourceCatalog: const [WallpaperSource('source.example', 'Example')],
      onChanged: events.add,
    );
    final sources = SourceManager(
      core,
      onLibraryChanged: controller.refreshSources,
    );
    controller.attachSourceManager(sources);
    addTearDown(() async {
      controller.dispose();
      sources.dispose();
      await store.changes.close();
    });
    await controller.initialize(restored: restored);
    return WorkspaceFixture._(controller, core, store, sources, events);
  }
}
