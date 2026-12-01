import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/image_processing_service.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';

class Screens implements WallpaperPlatform {
  final applied = <String?, String>{};
  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'test',
        desktop: true,
        lockScreen: false,
        perDisplay: true,
        placements: {WallpaperPlacement.fill, WallpaperPlacement.fit},
      );
  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'a',
      name: '4K',
      width: 3840,
      height: 2160,
      scale: 2,
      isPrimary: true,
    ),
    DisplayDescriptor(
      id: 'b',
      name: '2K',
      width: 2560,
      height: 1440,
      scale: 1,
      isPrimary: false,
    ),
  ];
  @override
  Future<Map<String, String>> currentDesktopWallpapers() async => const {};
  @override
  Future<String?> currentLockScreenWallpaper() async => null;
  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    applied[displayId] = imagePath;
  }

  @override
  Future<void> setLockScreen({required String imagePath}) async =>
      throw UnimplementedError();
}

class Renderer implements CoreBridge {
  bool failSecond = false;
  final dimensions = <String>[];
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    if (operation != 'render_image') throw StateError(operation);
    dimensions.add('${args['width']}x${args['height']}');
    if (failSecond && args['width'] == 2560) throw StateError('Render failed');
    return {'path': '/processed/${dimensions.last}.png'};
  }
}

void main() {
  late Directory scratch;
  late Screens primary, draft;
  late Renderer renderer;
  late WallpaperApplicationService service;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('still-desktop-plan-');
    primary = Screens();
    draft = Screens();
    renderer = Renderer();
    final paths = PortablePaths.discover(root: scratch.path);
    service = WallpaperApplicationService(paths: paths, platform: primary)
      ..imageProcessing = (ImageProcessingService(renderer, paths)
        ..plugins = const [
          ImageProcessorPlugin(
            id: 'example.fit',
            name: 'Fit',
            version: '1',
            options: [
              ImageProcessingChoice(
                pluginId: 'example.fit',
                id: 'blur',
                labels: {'en': 'Blur'},
                descriptions: {},
              ),
            ],
          ),
        ]);
  });
  tearDown(() => scratch.delete(recursive: true));

  test('preparation freezes all physical-size outputs without changing the desktop', () async {
    final plan = await service.prepareDesktopPath(
      imagePath: '/original.jpg',
      placement: WallpaperPlacement.fit,
      targetPlatform: draft,
    );
    expect(renderer.dimensions, ['3840x2160', '2560x1440']);
    expect(primary.applied, isEmpty);
    expect(draft.applied, isEmpty);
    expect(plan.targets.clear, throwsUnsupportedError);
    final results = await service.applyDesktopPlan(plan);
    expect(results, {
      'a': '/processed/3840x2160.png',
      'b': '/processed/2560x1440.png',
    });
    expect(draft.applied, results);
    expect(primary.applied, isEmpty);
    expect(
      renderer.dimensions,
      hasLength(2),
      reason: 'Executing a prepared plan must not render again',
    );
  });

  test(
    'a later-screen render failure leaves every native screen unchanged',
    () async {
      renderer.failSecond = true;
      await expectLater(
        service.prepareDesktopPath(
          imagePath: '/original.jpg',
          placement: WallpaperPlacement.fill,
        ),
        throwsStateError,
      );
      expect(primary.applied, isEmpty);
    },
  );
}
