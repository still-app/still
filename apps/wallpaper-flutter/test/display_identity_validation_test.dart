import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_session/desktop.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/image_processing_service.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';

class _TestWallpaperPlatform implements WallpaperPlatform {
  _TestWallpaperPlatform(this._displays);

  final List<DisplayDescriptor> _displays;

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'test-adapter',
        desktop: true,
        lockScreen: false,
        perDisplay: true,
        placements: {WallpaperPlacement.fill},
      );

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => _displays;

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async => const {};

  @override
  Future<String?> currentLockScreenWallpaper() async => null;

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {}

  @override
  Future<void> setLockScreen({required String imagePath}) async {}
}

class _FakeImageProcessingService implements ImageProcessingService {
  @override
  List<ImageProcessingChoice> get options => const [
    ImageProcessingChoice(
      pluginId: 'org.wallpaper.processor.image-fit',
      id: 'cover',
      labels: {'en': 'Cover'},
      descriptions: {'en': 'Cover'},
    ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('prepareDesktopPath rejects duplicate display identities', () async {
    final platform = _TestWallpaperPlatform(const [
      DisplayDescriptor(
        id: 'dup-id',
        name: 'Display 1',
        width: 1920,
        height: 1080,
        scale: 1.0,
        isPrimary: true,
      ),
      DisplayDescriptor(
        id: 'dup-id',
        name: 'Display 2',
        width: 1920,
        height: 1080,
        scale: 1.0,
        isPrimary: true,
      ),
    ]);
    final dir = await Directory.systemTemp.createTemp('still-display-id-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final service = WallpaperApplicationService(
      paths: PortablePaths.discover(root: dir.path),
      platform: platform,
    )..imageProcessing = _FakeImageProcessingService();

    await expectLater(
      service.prepareDesktopPath(
        imagePath: '/tmp/wallpaper.jpg',
        placement: WallpaperPlacement.fill,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Invalid or duplicate display identity',
        ),
      ),
    );
  });

  test('prepareDesktopPath rejects empty display identities', () async {
    final platform = _TestWallpaperPlatform(const [
      DisplayDescriptor(
        id: '',
        name: 'Display 1',
        width: 1920,
        height: 1080,
        scale: 1.0,
        isPrimary: true,
      ),
    ]);
    final dir = await Directory.systemTemp.createTemp('still-display-id-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final service = WallpaperApplicationService(
      paths: PortablePaths.discover(root: dir.path),
      platform: platform,
    )..imageProcessing = _FakeImageProcessingService();

    await expectLater(
      service.prepareDesktopPath(
        imagePath: '/tmp/wallpaper.jpg',
        placement: WallpaperPlacement.fill,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Invalid or duplicate display identity',
        ),
      ),
    );
  });

  test('normalizeTransactionDisplayIds removes empty and duplicate IDs preserving order', () {
    expect(
      normalizeTransactionDisplayIds(const ['b', '', 'a', 'b', '', 'c', 'a']),
      const ['b', 'a', 'c'],
    );
  });
}
