import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/image_exif_reader.dart';
import 'package:still_desktop/services/local_taste_profile.dart';

WallpaperAsset _sampleAsset({
  required String id,
  required String sourceId,
  String? title,
  int width = 3840,
  int height = 2160,
  List<Color> palette = const [Color(0xFF11151B)],
}) => WallpaperAsset(
  id: id,
  title: title ?? id,
  assetPath: '/tmp/$id.jpg',
  sourceUri: 'https://example.com/$id',
  source: WallpaperSource(sourceId, sourceId),
  sourcePluginId: sourceId,
  sourceDetail: sourceId,
  width: width,
  height: height,
  fileSize: '2 MB',
  author: 'Photographer $sourceId',
  license: 'CC0',
  palette: palette,
  tileAspectRatio: width / height,
);

void main() {
  group('LocalTasteProfile', () {
    test(
      'disabled learning neither records signals nor changes retained weights',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'still-taste-disabled-',
        );
        final profile = LocalTasteProfile(
          storagePath: '${dir.path}/taste.json',
        );
        addTearDown(() async {
          await profile.suspend();
          profile.dispose();
          await dir.delete(recursive: true);
        });
        final asset = _sampleAsset(id: 'example', sourceId: 'source.photo');
        profile.recordFavorite(asset, true);
        profile.setEnabled(false);
        final before = profile.toJson().toString();
        profile.recordFavorite(asset, false);
        profile.recordDesktopApply(asset);
        profile.recordHide(asset);
        profile.revertHide(asset);
        expect(profile.toJson().toString(), before);
        await profile.flush();
        final restored = LocalTasteProfile(storagePath: profile.storagePath);
        await restored.load();
        expect(restored.enabled, isFalse);
        expect(restored.signalCount, 1);
        restored.dispose();
      },
    );

    test(
      'suspend drains debounced writes and closes learning until resume',
      () async {
        final dir = await Directory.systemTemp.createTemp('still-taste-drain-');
        final profile = LocalTasteProfile(
          storagePath: '${dir.path}/taste.json',
        );
        addTearDown(() async {
          await profile.suspend();
          profile.dispose();
          await dir.delete(recursive: true);
        });
        final asset = _sampleAsset(id: 'example', sourceId: 'source.photo');
        profile.recordDesktopApply(asset);
        await profile.suspend();
        final file = File(profile.storagePath);
        expect(await file.exists(), isTrue);
        final snapshot = await file.readAsString();
        profile.recordDesktopApply(asset);
        profile.reset();
        profile.setEnabled(false);
        await profile.flush();
        expect(await file.readAsString(), snapshot);
        profile.resume();
        profile.recordDesktopApply(asset);
        await profile.suspend();
        final restored = LocalTasteProfile(storagePath: profile.storagePath);
        await restored.load();
        expect(restored.signalCount, 2);
        restored.dispose();
      },
    );

    test(
      'awaited shutdown preserves learning before notifier disposal',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'still-taste-dispose-',
        );
        addTearDown(() => dir.delete(recursive: true));
        final profile = LocalTasteProfile(
          storagePath: '${dir.path}/taste.json',
        );
        profile.recordHide(
          _sampleAsset(id: 'example', sourceId: 'source.photo'),
        );
        await profile.suspend();
        profile.dispose();
        final restored = LocalTasteProfile(storagePath: profile.storagePath);
        await restored.load();
        expect(restored.signalCount, 1);
        restored.dispose();
      },
    );

    test(
      'learns, reverts hide, tokenizes CJK, and flushes atomically',
      () async {
        final dir = await Directory.systemTemp.createTemp('still_taste_test_');
        addTearDown(() => dir.delete(recursive: true));
        final path = '${dir.path}${Platform.pathSeparator}taste_profile.json';

        final darkLandscape = _sampleAsset(
          id: 'dark-1',
          title: '北欧极光雪山夜景',
          sourceId: 'org.wallpaper.source.unsplash',
          palette: const [Color(0xFF0F131A)],
        );
        final similarCjk = _sampleAsset(
          id: 'dark-2',
          title: '冬季雪山极光',
          sourceId: 'org.wallpaper.source.bing',
          palette: const [Color(0xFF12161E)],
        );
        final brightPortrait = _sampleAsset(
          id: 'bright-1',
          title: 'Bright Studio Wall',
          sourceId: 'org.wallpaper.source.bing',
          width: 1440,
          height: 2560,
          palette: const [Color(0xFFF5F5F0)],
        );

        final profile = LocalTasteProfile(storagePath: path);
        expect(profile.enabled, isTrue);
        expect(profile.signalCount, 0);

        profile.recordFavorite(darkLandscape, true);
        profile.recordDesktopApply(darkLandscape);
        profile.recordHide(brightPortrait);

        expect(profile.signalCount, 3);
        expect(
          profile.score(darkLandscape),
          greaterThan(profile.score(brightPortrait)),
        );
        expect(
          profile.score(similarCjk),
          greaterThan(profile.score(brightPortrait)),
        );

        profile.revertHide(brightPortrait);
        expect(profile.signalCount, 2);
        profile.recordHide(brightPortrait);
        expect(profile.signalCount, 3);

        await profile.flush();
        final reloaded = LocalTasteProfile(storagePath: path);
        await reloaded.load();
        expect(reloaded.signalCount, 3);
        expect(
          reloaded.score(darkLandscape),
          greaterThan(reloaded.score(brightPortrait)),
        );

        reloaded.setEnabled(false);
        expect(reloaded.score(darkLandscape), 0);
        reloaded.setEnabled(true);
        reloaded.reset();
        expect(reloaded.signalCount, 0);
        expect(reloaded.score(darkLandscape), 0);
      },
    );
  });

  group('LocalPhotoExif', () {
    test('parses camera make and model from JPEG APP1 EXIF block', () async {
      final dir = await Directory.systemTemp.createTemp('still_exif_test_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}${Platform.pathSeparator}sample.jpg');

      final tiff = BytesBuilder()
        ..add([0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08])
        ..add([0x00, 0x02])
        ..add([
          0x01,
          0x0F,
          0x00,
          0x02,
          0x00,
          0x00,
          0x00,
          0x06,
          0x00,
          0x00,
          0x00,
          38,
        ])
        ..add([
          0x01,
          0x10,
          0x00,
          0x02,
          0x00,
          0x00,
          0x00,
          0x04,
          0x4D,
          0x31,
          0x31,
          0x00,
        ])
        ..add([0x00, 0x00, 0x00, 0x00])
        ..add('Leica\x00'.codeUnits);

      final tiffBytes = tiff.toBytes();
      final app1Len = 2 + 6 + tiffBytes.length;
      final jpeg = BytesBuilder()
        ..add([0xFF, 0xD8])
        ..add([0xFF, 0xE1, (app1Len >> 8) & 0xFF, app1Len & 0xFF])
        ..add('Exif\x00\x00'.codeUnits)
        ..add(tiffBytes)
        ..add([0xFF, 0xD9]);
      await file.writeAsBytes(jpeg.toBytes());

      final exif = await LocalPhotoExif.readFile(file.path);
      expect(exif, isNotNull);
      expect(exif!.camera, 'Leica M11');
      expect(exif.isEmpty, isFalse);
    });
  });
}
