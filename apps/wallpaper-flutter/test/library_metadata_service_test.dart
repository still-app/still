import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_service.dart';

WallpaperAsset image() => WallpaperAsset(
  id: 'image-1',
  title: 'Source title',
  assetPath: File('test/fixtures/images/iceland-coast.png').absolute.path,
  sourceUri: 'https://example.com/photo',
  source: const WallpaperSource('org.wallpaper.source.unsplash', 'Unsplash'),
  sourcePluginId: 'org.wallpaper.source.unsplash',
  sourceDetail: 'Unsplash',
  width: 1920,
  height: 1080,
  fileSize: '1 MB',
  author: 'Photographer',
  license: 'CC BY',
  description: 'Source story',
  attributionText: 'Original credit',
  contentHash: 'original hash',
  favorite: true,
  palette: const [],
);

LibraryMetadataDocument document({
  Map<LibraryMetadataField, String> overrides = const {},
  String revision = 'r1',
}) => LibraryMetadataDocument(
  assetId: 'image-1',
  revision: revision,
  original: LibraryMetadataValues({
    LibraryMetadataField.title: 'Source title',
    LibraryMetadataField.description: 'Source story',
    LibraryMetadataField.author: 'Photographer',
    LibraryMetadataField.license: 'CC BY',
    LibraryMetadataField.sourceUri: 'https://example.com/photo',
    LibraryMetadataField.attributionText: 'Original credit',
  }),
  overrides: overrides,
);

class Repository implements LibraryMetadataRepository {
  LibraryMetadataDocument stored = document();
  Completer<LibraryMetadataDocument>? saving;
  Object? failure;
  int saves = 0;
  @override
  bool get available => true;
  @override
  Future<List<LibraryMetadataDocument>> load() async => [stored];
  @override
  Future<LibraryMetadataDocument> read(WallpaperAsset asset) async => stored;
  @override
  Future<LibraryMetadataDocument> save(
    WallpaperAsset asset, {
    required String expectedRevision,
    required Map<LibraryMetadataField, String?> patch,
  }) async {
    saves++;
    if (failure case final error?) throw error;
    if (saving case final pending?) return stored = await pending.future;
    return stored = document(
      overrides: {
        for (final v in patch.entries)
          if (v.value != null) v.key: v.value!,
      },
      revision: 'r2',
    );
  }

  @override
  Future<LibraryMetadataDocument> clear(
    WallpaperAsset asset, {
    required String expectedRevision,
  }) async => stored = LibraryMetadataDocument(
    assetId: stored.assetId,
    revision: 'r3',
    original: stored.original,
    overrides: const {},
  );
}

void main() {
  test(
    'fresh source text replaces the baseline without reusing projected edits',
    () async {
      final repository = Repository()
        ..stored = document(
          overrides: {LibraryMetadataField.title: 'Personal title'},
          revision: 'r2',
        );
      final service = LibraryMetadataService(
        const UnavailableCoreBridge(),
        repository: repository,
      );
      addTearDown(service.dispose);
      await service.load();
      final first = service.projectOriginal(image());
      final fresh = image().copyWith(
        title: 'Updated source title',
        description: 'Updated source story',
      );
      final updated = service.projectOriginal(fresh);
      expect(updated.title, 'Personal title');
      expect(updated.description, 'Updated source story');
      // An already projected object is never treated as fresh original text.
      expect(service.project(first).description, 'Updated source story');
      repository.stored = LibraryMetadataDocument(
        assetId: 'image-1',
        revision: 'r2',
        original: LibraryMetadataValues.fromAsset(fresh),
        overrides: repository.stored.overrides,
      );
      final cleared = await service.clear(updated, expectedRevision: 'r2');
      expect(cleared.title, 'Updated source title');
      expect(cleared.description, 'Updated source story');
      expect(service.project(first).title, 'Updated source title');
    },
  );

  test('source refresh during a pending native request wins over its older original', () async {
    final repository = Repository()
      ..saving = Completer<LibraryMetadataDocument>();
    final service = LibraryMetadataService(
      const UnavailableCoreBridge(),
      repository: repository,
    );
    addTearDown(service.dispose);
    service.projectOriginal(image());
    final pending = service.save(
      image(),
      expectedRevision: 'r1',
      patch: {LibraryMetadataField.title: 'Personal'},
    );
    service.projectOriginal(image().copyWith(description: 'New source story'));
    repository.saving!.complete(
      document(
        overrides: {LibraryMetadataField.title: 'Personal'},
        revision: 'r2',
      ),
    );
    final updated = await pending;
    expect(updated.title, 'Personal');
    expect(updated.description, 'New source story');
  });

  test('projection, save and clear preserve physical fields and restore real source values', () async {
    final repository = Repository();
    final service = LibraryMetadataService(
      const UnavailableCoreBridge(),
      repository: repository,
    );
    addTearDown(service.dispose);
    await service.load();
    final original = image();
    final edited = await service.save(
      original,
      expectedRevision: 'r1',
      patch: {
        LibraryMetadataField.title: 'Personal title',
        LibraryMetadataField.description: '',
      },
    );
    expect(edited.title, 'Personal title');
    expect(edited.description, '');
    expect(edited.contentHash, original.contentHash);
    expect(edited.assetPath, original.assetPath);
    expect(edited.width, original.width);
    expect(edited.favorite, isTrue);
    expect(edited.sourcePluginId, original.sourcePluginId);
    // A fresh service reconstructs edits from the same repository on restart.
    final restarted = LibraryMetadataService(
      const UnavailableCoreBridge(),
      repository: repository,
    );
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.project(original).title, 'Personal title');
    final cleared = await restarted.clear(edited, expectedRevision: 'r2');
    expect(cleared.title, 'Source title');
    expect(cleared.description, 'Source story');
    expect(restarted.project(edited).title, 'Source title');
  });

  test('suspend rejects new writes and drains already sent work before maintenance', () async {
    final repository = Repository()
      ..saving = Completer<LibraryMetadataDocument>();
    final service = LibraryMetadataService(
      const UnavailableCoreBridge(),
      repository: repository,
    );
    addTearDown(service.dispose);
    final write = service.save(
      image(),
      expectedRevision: 'r1',
      patch: {LibraryMetadataField.title: 'Edited'},
    );
    var drained = false;
    final suspension = service.suspend().then((_) => drained = true);
    expect(service.available, isFalse);
    expect(drained, isFalse);
    await expectLater(
      service.save(image(), expectedRevision: 'r1', patch: {}),
      throwsStateError,
    );
    expect(repository.saves, 1);
    repository.saving!.complete(
      document(
        overrides: {LibraryMetadataField.title: 'Edited'},
        revision: 'r2',
      ),
    );
    await write;
    await suspension;
    expect(drained, isTrue);
    await service.resume();
    expect(service.available, isTrue);
    expect(service.project(image()).title, 'Edited');
  });

  test('conflicts remain visible and failures propagate without changing the cached projection', () async {
    final repository = Repository()
      ..failure = const LibraryMetadataConflictException(
        'metadata_conflict: changed',
      );
    final service = LibraryMetadataService(
      const UnavailableCoreBridge(),
      repository: repository,
    );
    addTearDown(service.dispose);
    await service.load();
    await expectLater(
      service.save(image(), expectedRevision: 'r1', patch: {}),
      throwsA(isA<LibraryMetadataConflictException>()),
    );
    expect(service.hasConflict('image-1'), isTrue);
    expect(service.errorFor('image-1'), contains('metadata_conflict:'));
    expect(service.project(image()).title, 'Source title');
    expect(service.busy('image-1'), isFalse);
  });
}
