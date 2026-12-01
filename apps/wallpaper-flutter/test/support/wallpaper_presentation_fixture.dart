import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/app_state_repository.dart';
import 'package:still_desktop/state/still_app_state.dart';

import 'library_workspace_fixture.dart' show workspacePicture;
import 'ui_test_core.dart';
import 'ui_test_persistence.dart';
import 'ui_test_platform.dart';

final presentationA = workspacePicture();
final presentationB = workspacePicture(
  id: 'adc3d635-d637-4769-95bd-6c5331bed120',
  file: 'alpine-stillness.png',
  title: 'Explicitly requested picture',
);
const previewPlugin = 'test.processor.preview';
const naturalChoice = ImageProcessingChoice(
  pluginId: previewPlugin,
  id: 'natural',
  labels: {'en': 'Natural'},
  descriptions: {},
);
const blurChoice = ImageProcessingChoice(
  pluginId: previewPlugin,
  id: 'blur',
  labels: {'en': 'Blur'},
  descriptions: {},
);

class PresentationCore extends MemoryCoreBridge {
  Completer<Object?>? renderGate;
  final renderStarted = Completer<void>();
  final cancelled = <String>[];
  Map<String, Object?> configuration = {
    'execution': 'local',
    'detail_strength': 0.25,
  };
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'image_enhancement') {
      switch (arguments['action']) {
        case 'inspect':
          return {
            'config': Map.of(configuration),
            'available_options': ['natural', 'blur'],
          };
        case 'status':
          return {'stage': 'rendering', 'fraction': 0.55};
        case 'cancel':
          cancelled.add(arguments['plugin_id'] as String);
          if (arguments['plugin_id'] == previewPlugin) {
            if (renderGate case final gate? when !gate.isCompleted) {
              gate.completeError(StateError('preview_cancelled'));
            }
          }
          return null;
      }
    }
    if (operation == 'render_image') {
      imageRenders.add(Map.of(arguments));
      if (!renderStarted.isCompleted) renderStarted.complete();
      if (renderGate case final gate?) return gate.future;
      return {'path': presentationB.assetPath};
    }
    return super.request(operation, arguments);
  }
}

class PresentationPlatform extends RecordingNativePlatform {
  PresentationPlatform()
    : super(
        trackCurrent: true,
        desktopSnapshot: {
          'test-1': presentationA.assetPath,
          'test-2': presentationA.assetPath,
        },
      );
  List<DisplayDescriptor>? availableDisplays;
  final lockCalls = <String>[];
  String lockImage = presentationA.assetPath;
  @override
  Future<List<DisplayDescriptor>> listDisplays() async =>
      availableDisplays ?? await super.listDisplays();
  @override
  Future<String?> currentLockScreenWallpaper() async => lockImage;
  @override
  Future<void> setLockScreen({required String imagePath}) async {
    lockCalls.add(imagePath);
    lockImage = imagePath;
  }
}

class WallpaperPresentationFixture {
  WallpaperPresentationFixture._(
    this.root,
    this.state,
    this.core,
    this.platform,
    this._ownsRoot,
  );
  final Directory root;
  final StillAppState state;
  final PresentationCore core;
  final PresentationPlatform platform;
  final bool _ownsRoot;
  bool _closed = false;
  static Future<WallpaperPresentationFixture> create({
    AppStateRepository? repository,
    Directory? root,
    bool selectA = true,
  }) async {
    final directory =
        root ??
        await Directory.systemTemp.createTemp('still-presentation-binding-');
    final core = PresentationCore();
    final platform = PresentationPlatform();
    final state = StillAppState(
      initialWallpapers: [presentationA, presentationB],
      wallpaperService: FakeWallpaperApplicationService(
        paths: PortablePaths.discover(root: directory.path),
        platform: platform,
      ),
      coreBridge: core,
      localLibraryRepository: const EmptyLocalLibraryStore(),
      stateRepository:
          repository ??
          MemoryAppStateRepository(
            state: PersistedAppState(
              desktopWallpaperIds: {1: presentationA.id, 2: presentationA.id},
              desktopWallpaperIdsByDisplay: {
                'test-1': presentationA.id,
                'test-2': presentationA.id,
              },
              lockScreenWallpaperId: presentationA.id,
            ),
          ),
      coreCacheStore: RecordingCoreCacheStore(),
      portableDataStore: RecordingPortableDataStore(),
      logSink: const MemoryLogSink(),
      startupService: MemoryStartupService(),
    );
    final result = WallpaperPresentationFixture._(
      directory,
      state,
      core,
      platform,
      root == null,
    );
    addTearDown(result.close);
    await state.initialize();
    if (selectA) {
      state.library.select(presentationA.id);
      expect(state.library.view.selected?.id, presentationA.id);
    }
    expect(
      state.wallpaperSession.displays.view.displays.map(
        (display) => display.id,
      ),
      ['test-1', 'test-2'],
    );
    return result;
  }

  Future<void> loadPreviewModes() async {
    core.settings['image_processing.preferences'] = jsonEncode({
      'activated': [previewPlugin],
    });
    await state.wallpaperSession.processing.load(const [
      ImageProcessorPlugin(
        id: previewPlugin,
        name: 'Preview fixture',
        version: '1.0.0',
        options: [naturalChoice, blurChoice],
        enhancement: {'kind': 'local'},
      ),
    ]);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (core.renderGate case final gate? when !gate.isCompleted)
      gate.complete({'path': presentationB.assetPath});
    await state.prepareToQuit();
    state.dispose();
    if (_ownsRoot) await root.delete(recursive: true);
  }
}

Future<void> presentationUntil(bool Function() condition) async {
  final timer = Stopwatch()..start();
  while (!condition() && timer.elapsed < const Duration(seconds: 3)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}
