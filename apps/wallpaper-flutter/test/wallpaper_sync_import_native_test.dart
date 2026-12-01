import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/application/wallpaper_sync_auth.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/media_io.dart';
import 'package:still_desktop/features/wallpaper_sync/models.dart';
import 'package:still_desktop/features/wallpaper_sync/receiver.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';

class _SaveFailureBridge implements CoreBridge {
  _SaveFailureBridge(this.native);
  final NativeCoreBridge native;
  bool failSave = false;
  @override
  bool get available => native.available;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) {
    if (failSave &&
        operation == 'library_metadata' &&
        arguments['command'] == 'save') {
      failSave = false;
      return Future.error(StateError('Injected metadata persistence failure'));
    }
    return native.request(operation, arguments);
  }
}

const _metadata = SyncWallpaperMetadata(
  title: 'A real coast',
  description: 'The source story, with its original wording.',
  author: 'Real photographer',
  license: 'CC BY 4.0',
  attributionText: 'Original credit (© Photographer)',
  sourceUri: 'https://example.org/photos/coast',
  sourceLabel: 'A remote source label',
);

void main() {
  final nativePath = Platform.environment['STILL_TEST_CORE_LIBRARY'];
  final skip = nativePath == null || !File(nativePath).existsSync();
  late Directory scratch;
  late PortablePaths paths;
  late NativeCoreBridge native;
  late _SaveFailureBridge core;
  late LibraryWorkspaceController library;
  late File downloaded;
  late String hash;

  setUp(() async {
    scratch = await Directory.systemTemp.createTemp(
      'still-sync-import-native-',
    );
    paths = PortablePaths.discover(root: '${scratch.path}/profile');
    await paths.ensureLayout();
    native = NativeCoreBridge.discover(paths: paths, libraryPath: nativePath!);
    await native.openProfileLease();
    core = _SaveFailureBridge(native);
    library = LibraryWorkspaceController(
      core: core,
      localStore: LocalLibraryRepository(paths: paths),
      libraryItemsPath: paths.libraryItems,
      metadata: LibraryMetadataService(core),
      contentPolicy: ContentPolicyController(core),
    );
    await library.initialize();
    downloaded = await File('test/fixtures/images/iceland-coast.png')
        .copy('${scratch.path}/verified.part');
    hash = await computeFileSha256(downloaded);
  });
  tearDown(() async {
    await library.suspend();
    library.dispose();
    await native.closeUnusedProfileLease();
    await scratch.delete(recursive: true);
  });

  Future<WallpaperAsset> import({SyncWallpaperMetadata metadata = _metadata}) =>
      importSyncedWallpaper(
        library: library,
        temporaryDirectory: paths.temporary,
        filePath: downloaded.path,
        sha256: hash,
        metadata: metadata,
        favorite: true,
      );

  test(
    'production adapter imports verified .part and persists six real fields',
    () async {
      final image = await import();
      expect(image.title, _metadata.title);
      expect(image.description, _metadata.description);
      expect(image.author, _metadata.author);
      expect(image.license, _metadata.license);
      expect(image.attributionText, _metadata.attributionText);
      expect(image.sourceUri, _metadata.sourceUri);
      expect(image.source, WallpaperSource.local);
      expect(image.favorite, isTrue);
      expect(library.asset(image.id)?.favorite, isTrue);
      final favorites = await native.request('import_favorites', {
        'asset_ids': <String>[],
      }) as List;
      expect(
        favorites.cast<Map>().any(
          (row) => row['asset_id'] == image.id && row['deleted_at'] == null,
        ),
        isTrue,
      );
      expect(await computeFileSha256(File(image.assetPath)), hash);
      expect(await downloaded.exists(), isTrue);
      expect(await Directory(paths.temporary).list().toList(), isEmpty);

      final reopened = LibraryMetadataService(native);
      addTearDown(reopened.dispose);
      await reopened.load();
      final persisted = reopened.project(image);
      expect(persisted.title, _metadata.title);
      expect(persisted.description, _metadata.description);
      expect(persisted.author, _metadata.author);
      expect(persisted.license, _metadata.license);
      expect(persisted.attributionText, _metadata.attributionText);
      expect(persisted.sourceUri, _metadata.sourceUri);
    },
    skip: skip,
  );

  test(
    'known hash fills missing text and preserves explicit local edits',
    () async {
      final first = await import(
        metadata: const SyncWallpaperMetadata(
          title: 'First title',
          author: '',
          license: '',
          sourceLabel: 'Remote',
        ),
      );
      final document = await library.metadata.read(first);
      await library.metadata.save(
        first,
        expectedRevision: document.revision,
        patch: {
          LibraryMetadataField.title: 'My local title',
          LibraryMetadataField.description: '',
        },
      );
      final updated = await import();
      expect(updated.id, first.id);
      expect(library.assets, hasLength(1));
      expect(updated.title, 'My local title');
      expect(updated.description, '');
      expect(updated.author, _metadata.author);
      expect(updated.sourceUri, _metadata.sourceUri);
      final stored = await CoreLibraryMetadataRepository(native).read(updated);
      expect(stored.overrides[LibraryMetadataField.title], 'My local title');
      expect(stored.overrides[LibraryMetadataField.description], '');
      expect(stored.overrides[LibraryMetadataField.author], _metadata.author);
    },
    skip: skip,
  );

  test(
    'strict SHA rejects bytes before any import or metadata write',
    () async {
      await expectLater(
        importSyncedWallpaper(
          library: library,
          temporaryDirectory: paths.temporary,
          filePath: downloaded.path,
          sha256: '0' * 64,
          metadata: _metadata,
          favorite: false,
        ),
        throwsFormatException,
      );
      expect(library.assets, isEmpty);
      expect(await CoreLibraryMetadataRepository(native).load(), isEmpty);
    },
    skip: skip,
  );

  test(
    'failed metadata save is not ACKed and known bytes retry without download',
    () async {
      core.failSave = true;
      var downloads = 0;
      final processed = <String>{};
      final receiver = WallpaperSyncReceiver(
        paths: paths,
        localDeviceId: 'local',
        isPluginEnabled: () => true,
        isReceiveEnabled: () => true,
        isAutoApplyLiveEnabled: () => true,
        listLocalAssets: () => library.assets,
        lastManualApplyUtc: () => null,
        lastAppliedSyncUtc: () => null,
        hasProcessedEvent: processed.contains,
        markEventProcessed: (id, {appliedSyncAtUtc}) async => processed.add(id),
        importSyncedFile:
            ({
              required filePath,
              required sha256,
              required metadata,
              required favorite,
            }) => importSyncedWallpaper(
              library: library,
              temporaryDirectory: paths.temporary,
              filePath: filePath,
              sha256: sha256,
              metadata: metadata,
              favorite: favorite,
            ),
        applySyncedDesktop: (
          asset, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async => fail('Collection must not set desktop'),
        setAssetFavorite: (asset, value) async {
          if (!await library.setFavorite(asset.id, value))
            throw StateError('favorite');
        },
      );
      final event = WallpaperSyncEvent(
        eventId: 'metadata-retry',
        originDeviceId: 'remote',
        sentAtUtc: DateTime.now().toUtc(),
        intent: WallpaperSyncIntent.collectionCopy,
        targetMode: WallpaperSyncTargetMode.allAuthorized,
        items: [
          SyncWallpaperItem(
            sha256: hash,
            bytes: await downloaded.length(),
            mimeType: 'image/png',
            width: 128,
            height: 128,
            favorite: true,
            metadata: _metadata,
          ),
        ],
      );
      Future<SyncEventReceipt> receive() => receiver.handleEvent(
        event: event,
        transport: SyncTransportKind.lan,
        sourceLabel: 'Remote',
        downloadBlob: (item, sink, progress, token) async {
          downloads++;
          sink.add(await downloaded.readAsBytes());
        },
      );
      final failed = await receive();
      expect(failed.transferState, SyncTransferPhase.failed);
      expect(processed, isEmpty);
      expect(library.assets, hasLength(1));
      final retried = await receive();
      expect(retried.transferState, SyncTransferPhase.reusedLocal);
      expect(processed, contains(event.eventId));
      expect(downloads, 1);
      final persisted = (await CoreLibraryMetadataRepository(
        native,
      ).load()).single;
      expect(persisted.value(LibraryMetadataField.title), _metadata.title);
      expect(
        persisted.value(LibraryMetadataField.description),
        _metadata.description,
      );
      expect(
        persisted.value(LibraryMetadataField.attributionText),
        _metadata.attributionText,
      );
      expect(
        persisted.value(LibraryMetadataField.sourceUri),
        _metadata.sourceUri,
      );
    },
    skip: skip,
  );
}
