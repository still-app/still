import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/models/wallpaper_metadata_sanitizer.dart';
import 'package:still_desktop/models/wallpaper_story.dart';
import 'package:still_desktop/services/core_library.dart';

void main() {
  test('filters FITS and dense KEY=VALUE technical metadata dumps', () {
    const fitsHeader =
        'SIMPLE = T / file does conform to FITS standard\n'
        'BITPIX = -32 / number of bits per data pixel\n'
        'NAXIS = 2 / number of data axes\n'
        'NAXIS1 = 4096\n'
        'CRVAL1 = 187.7059\n'
        'TELESCOP= Hubble';
    expect(isTechnicalMetadataDump(fitsHeader), isTrue);
    expect(sanitizeWallpaperDescription(fitsHeader), isNull);

    const prose = 'Golden hour mist over the Dolomites after autumn rain.';
    expect(isTechnicalMetadataDump(prose), isFalse);
    expect(sanitizeWallpaperDescription(prose), prose);
  });

  test('drops duplicate descriptions matching title and cleans coreAsset projection', () {
    expect(
      isDuplicateMetadataText(
        'Aurora Borealis over Tromso!',
        'aurora borealis over tromso',
      ),
      isTrue,
    );
    final asset = coreAsset({
      'id': 'core:test-1',
      'title': 'SIMPLE = T\nBITPIX = 16\nNAXIS = 2\nTELESCOP = JWST',
      'description': 'A crisp alpine lake at dawn.',
      'local_path': r'C:\images\alpine_lake.jpg',
      'width': 3840,
      'height': 2160,
    }, 'Unsplash');
    expect(asset.title, 'alpine_lake.jpg');
    expect(asset.description, 'A crisp alpine lake at dawn.');

    final unixAsset = coreAsset({
      'id': 'core:test-unix',
      'title': 'SIMPLE = T\nBITPIX = 16\nNAXIS = 2\nTELESCOP = JWST',
      'local_path': '/Users/alice/Pictures/fjord.png',
      'width': 3840,
      'height': 2160,
    }, 'Unsplash');
    expect(unixAsset.title, 'fjord.png');

    final duplicateAsset = coreAsset({
      'id': 'core:test-2',
      'title': 'Crimson Ridge',
      'description': 'Crimson Ridge.',
      'local_path': r'C:\images\ridge.jpg',
      'width': 1920,
      'height': 1080,
    }, 'Unsplash');
    expect(duplicateAsset.description, isNull);
    expect(WallpaperStory.fromAsset(duplicateAsset).body, isEmpty);

    const attributedDuplicate = WallpaperAsset(
      id: 'core:test-3',
      title: 'Crimson Ridge',
      assetPath: 'ridge.jpg',
      sourceUri: 'https://example.com/ridge',
      source: WallpaperSource.local,
      sourceDetail: 'Local',
      width: 1920,
      height: 1080,
      fileSize: '1 MB',
      author: '',
      license: '',
      palette: const [],
      description: 'Crimson Ridge (© Photographer)',
    );
    final story = WallpaperStory.fromAsset(attributedDuplicate);
    expect(story.body, isEmpty);
    expect(story.credit, '© Photographer');
  });

  test(
    'never exposes SHA-256 filenames or raw Wallhaven boilerplate metadata',
    () {
      expect(
        isContentHashFilename(
          'ae8301beaa70402d949b23b9de8da8b88a95589a1ff312d5c53dce532ff7c645.jpg',
        ),
        isTrue,
      );
      expect(isContentHashFilename('alpine_lake.jpg'), isFalse);

      final wallhaven = coreAsset({
        'id': 'core:wh-1',
        'source_plugin_id': 'org.wallpaper.source.wallhaven',
        'source_item_id': '1jjo99',
        'title': null,
        'description': 'general',
        'local_path':
            r'C:\data\sources\wh\ae8301beaa70402d949b23b9de8da8b88a95589a1ff312d5c53dce532ff7c645.jpg',
        'width': 3000,
        'height': 2077,
        'tags': ['street', 'rain'],
        'attribution': {'text': 'Source: Wallhaven'},
      }, 'Wallhaven');
      expect(wallhaven.title, 'Wallhaven #1jjo99');
      expect(wallhaven.description, isNull);
      expect(wallhaven.attributionText, isNull);
      expect(wallhaven.tags, ['street', 'rain']);
    },
  );
}
