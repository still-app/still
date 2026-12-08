import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/library_metadata.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/library_projection.dart';

WallpaperAsset _local(
  String id,
  String path, {
  String title = 'Local filename',
  String? instance,
  List<String> memberships = const [],
}) => WallpaperAsset(
  id: id,
  title: title,
  assetPath: path,
  sourceUri: 'file:$path',
  source: WallpaperSource.local,
  sourceDetail: 'localLibrary',
  sourceInstanceId: instance,
  sourceInstanceIds: memberships,
  width: 48,
  height: 48,
  fileSize: '1 KB',
  author: '',
  license: '',
  palette: const [],
  thumbnailPath: '$path.thumb',
  favorite: true,
);

Map<String, Object?> _core(String id, String path, {String? instance}) => {
  'id': id,
  'local_path': path,
  'source_plugin_id': 'source.example',
  'source_page_url': 'https://example.com/photo',
  'title': 'Source title',
  'description': 'The actual source story',
  'tags': ['alpine', 'dawn'],
  'width': 2560,
  'height': 1440,
  'content_hash': 'photo-hash',
  'metadata': {'source_instance_id': instance, 'download.bytes': 1048576},
  'attribution': {
    'author': 'Actual photographer',
    'license': 'Source license',
    'text': 'Original copyright text',
  },
};

LibraryMetadataDocument _document(
  String id,
  Map<LibraryMetadataField, String> overrides,
) => LibraryMetadataDocument(
  assetId: id,
  revision: '1',
  original: LibraryMetadataValues({}),
  overrides: overrides,
);

void main() {
  test('local view identity stays stable while core metadata and rendering state are merged', () {
    final local = _local(
      'local-alias',
      '/photos/a.jpg',
      title: 'Edited-looking local text',
    );
    final raw = _core('core-id', '/photos/a.jpg');
    final originals = <WallpaperAsset>[];
    final projection = LibraryProjection.project(
      localAssets: [local],
      coreRecords: [raw],
      sourceLabels: Map.unmodifiable({'source.example': 'Real source'}),
      sourceMemberships: [
        {'assetId': 'core-id', 'sourceInstanceId': 'folder-b'},
        {'assetId': 'core-id', 'sourceInstanceId': 'folder-a'},
      ],
      projectOriginal: (asset) {
        originals.add(asset);
        return asset;
      },
    );
    final asset = projection.assets.single;
    expect(asset.id, 'local-alias');
    expect(asset.title, 'Source title');
    expect(asset.description, 'The actual source story');
    expect(asset.author, 'Actual photographer');
    expect(asset.license, 'Source license');
    expect(asset.attributionText, 'Original copyright text');
    expect(asset.sourceUri, 'https://example.com/photo');
    expect(asset.width, 2560);
    expect(asset.height, 1440);
    expect(asset.source.label, 'Real source');
    expect(asset.tags, ['alpine', 'dawn']);
    expect(asset.thumbnailPath, local.thumbnailPath);
    expect(asset.favorite, isTrue);
    expect(asset.sourceInstanceId, 'folder-a');
    expect(asset.sourceInstanceIds, ['folder-a', 'folder-b']);
    expect(projection.coreAssetIds, isEmpty);
    expect(originals.single.title, 'Source title');
    expect(raw['title'], 'Source title');
    expect(local.title, 'Edited-looking local text');
    expect(() => asset.sourceInstanceIds.add('bad'), throwsUnsupportedError);
    expect(projection.assets.clear, throwsUnsupportedError);
  });

  test('the displayed local identity owns overrides while core source text remains original', () {
    final originals = <WallpaperAsset>[];
    final projection = LibraryProjection.project(
      localAssets: [
        _local('old-local', '/photos/a.jpg', title: 'Untrusted local title'),
      ],
      coreRecords: [_core('core', '/photos/a.jpg')],
      sourceLabels: const {},
      metadataDocuments: {
        'old-local': _document('old-local', {
          LibraryMetadataField.title: 'Local custom title',
          LibraryMetadataField.description: 'Local custom story',
        }),
        'core': _document('core', {
          LibraryMetadataField.title: 'Canonical custom title',
        }),
      },
      projectOriginal: (asset) {
        originals.add(asset);
        return asset;
      },
    );
    final asset = projection.assets.single;
    expect(asset.title, 'Local custom title');
    expect(asset.description, 'Local custom story');
    expect(asset.author, 'Actual photographer');
    expect(originals.single.title, 'Source title');
    expect(originals.single.description, 'The actual source story');
    expect(asset.sourceUri, 'https://example.com/photo');
  });

  test('an authoritative empty membership table removes stale metadata associations', () {
    final raw = _core('core', '/photos/a.jpg', instance: 'deleted-folder');
    final projection = LibraryProjection.project(
      localAssets: [_local('local', '/photos/a.jpg', instance: 'stale-local')],
      coreRecords: [raw],
      sourceLabels: const {},
      sourceMemberships: const [],
    );
    final asset = projection.assets.single;
    expect(asset.sourceInstanceIds, isEmpty);
    expect(asset.sourceInstanceId, isNull);
    expect(asset.description, 'The actual source story');
    expect((raw['metadata'] as Map)['source_instance_id'], 'deleted-folder');
  });

  test('legacy snapshots preserve source metadata only when the membership field is absent', () {
    final projection = LibraryProjection.project(
      localAssets: [_local('local', '/photos/a.jpg', instance: 'local-folder')],
      coreRecords: [
        _core('core', '/photos/a.jpg', instance: 'source-instance'),
      ],
      sourceLabels: const {},
    );
    expect(projection.assets.single.sourceInstanceId, 'source-instance');
    expect(projection.assets.single.sourceInstanceIds, [
      'local-folder',
      'source-instance',
    ]);
  });

  test(
    'ID and path joins are transitive and merge all authoritative memberships',
    () {
      final projection = LibraryProjection.project(
        localAssets: [_local('core-a', '/photos/local-alias.jpg')],
        coreRecords: [
          _core('core-a', '/photos/a.jpg'),
          _core('core-b', '/photos/local-alias.jpg'),
        ],
        sourceLabels: const {},
        sourceMemberships: [
          {'assetId': 'core-a', 'sourceInstanceId': 'first-folder'},
          {'assetId': 'core-b', 'sourceInstanceId': 'second-folder'},
        ],
      );
      expect(projection.assets.single.id, 'core-a');
      expect(projection.assets.single.sourceInstanceIds, [
        'first-folder',
        'second-folder',
      ]);
      expect(projection.coreAssetIds, isEmpty);
    },
  );

  test('same bytes at different paths stay independent library records', () {
    final projection = LibraryProjection.project(
      localAssets: [_local('only-local', '/photos/local.jpg')],
      coreRecords: [_core('a', '/photos/a.jpg'), _core('b', '/photos/b.jpg')],
      sourceLabels: const {},
    );
    expect(projection.assets.map((asset) => asset.id), [
      'a',
      'b',
      'only-local',
    ]);
    expect(projection.coreAssetIds, {'a', 'b'});
  });

  test('copy and metadata projection preserve full source membership', () {
    final original = _local(
      'id',
      '/photos/local.jpg',
      instance: 'a',
      memberships: ['a', 'b'],
    );
    final copied = original.copyWith(favorite: false);
    final projected = LibraryMetadataValues({
      LibraryMetadataField.title: 'User title',
    }).applyTo(copied);
    expect(projected.sourceInstanceId, 'a');
    expect(projected.sourceInstanceIds, ['a', 'b']);
    expect(projected.favorite, isFalse);
  });

  test('repeated refresh keeps the local editor identity and drops only removed memberships', () {
    final documents = {
      'local-id': _document('local-id', {
        LibraryMetadataField.description: 'My note',
      }),
    };
    final first = LibraryProjection.project(
      localAssets: [_local('local-id', '/photos/a.jpg')],
      coreRecords: [_core('source-id', '/photos/a.jpg')],
      sourceLabels: const {},
      metadataDocuments: documents,
      sourceMemberships: [
        {'assetId': 'source-id', 'sourceInstanceId': 'a'},
        {'assetId': 'source-id', 'sourceInstanceId': 'b'},
      ],
    );
    final originalStories = <String?>[];
    final next = LibraryProjection.project(
      localAssets: first.assets.where(
        (asset) => !first.coreAssetIds.contains(asset.id),
      ),
      coreRecords: [_core('source-id', '/photos/a.jpg')],
      sourceLabels: const {},
      metadataDocuments: documents,
      sourceMemberships: [
        {'assetId': 'source-id', 'sourceInstanceId': 'b'},
      ],
      projectOriginal: (asset) {
        originalStories.add(asset.description);
        return asset;
      },
    );
    expect(next.assets.single.id, 'local-id');
    expect(next.assets.single.sourceInstanceIds, ['b']);
    expect(next.assets.single.description, 'My note');
    expect(next.assets.single.favorite, isTrue);
    expect(next.assets.single.thumbnailPath, '/photos/a.jpg.thumb');
    expect(originalStories, ['The actual source story']);
    expect(next.coreAssetIds, isEmpty);
  });
}
