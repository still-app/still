import 'dart:async';
import 'dart:io';

import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/desktop_wallpaper_snapshot.dart';
import 'package:still_desktop/platform/platform_driver.dart';
import 'package:still_desktop/platform/platform_driver_manager.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';

class FakeWallpaperApplicationService extends WallpaperApplicationService {
  FakeWallpaperApplicationService({
    required super.paths,
    required super.platform,
    this.appliedProcessingChoices,
  });
  final List<ImageProcessingChoice?>? appliedProcessingChoices;

  @override
  Future<String> materialize(WallpaperAsset asset) async => asset.assetPath;

  @override
  Future<DesktopApplicationPlan> prepareDesktopPath({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
    ImageProcessingChoice? processingChoice,
    WallpaperExecutionLease? execution,
    bool useImageProcessing = true,
    WallpaperPlatform? targetPlatform,
  }) async {
    appliedProcessingChoices?.add(processingChoice);
    return super.prepareDesktopPath(
      imagePath: imagePath,
      placement: placement,
      displayId: displayId,
      processingChoice: processingChoice,
      execution: execution,
      useImageProcessing: useImageProcessing,
      targetPlatform: targetPlatform,
    );
  }
}

class FakeWallpaperPlatform implements WallpaperPlatform {
  const FakeWallpaperPlatform({
    this.perDisplay = true,
    this.desktopSnapshot = const {
      'test-1': '/previous/one.png',
      'test-2': '/previous/two.png',
    },
  });
  final Map<String, String> desktopSnapshot;
  final bool perDisplay;

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      WallpaperPlatformCapabilities(
        adapter: 'test',
        desktop: true,
        lockScreen: true,
        perDisplay: perDisplay,
        placements: {...WallpaperPlacement.values},
      );

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async =>
      desktopSnapshot;

  @override
  Future<String?> currentLockScreenWallpaper() async => '/previous/lock.png';

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'test-1',
      name: 'Test display 1',
      width: 2560,
      height: 1440,
      scale: 1,
      isPrimary: true,
    ),
    DisplayDescriptor(
      id: 'test-2',
      name: 'Test display 2',
      width: 1920,
      height: 1200,
      scale: 1,
      isPrimary: false,
    ),
  ];

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {}

  @override
  Future<void> setLockScreen({required String imagePath}) async {}
}

class RecordingNativePlatform extends FakeWallpaperPlatform {
  RecordingNativePlatform({
    super.desktopSnapshot,
    super.perDisplay,
    this.trackCurrent = false,
  });
  final bool trackCurrent;
  late final _currentImages = Map<String, String>.of(desktopSnapshot);
  final calls = <({String image, String? display})>[];
  Completer<void>? gate;
  bool failNext = false;
  @override
  Future<Map<String, String>> currentDesktopWallpapers() async =>
      trackCurrent ? Map.of(_currentImages) : desktopSnapshot;
  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    calls.add((image: imagePath, display: displayId));
    final pending = gate;
    gate = null;
    if (pending != null) await pending.future;
    if (failNext) {
      failNext = false;
      throw StateError('test_native_failure');
    }
    if (trackCurrent) {
      for (final id in _currentImages.keys.toList()) {
        if (displayId == null || id == displayId)
          _currentImages[id] = imagePath;
      }
    }
  }
}

class NativeAppearancePlatform extends FakeWallpaperPlatform
    implements DesktopStatePlatform {
  final images = {'test-1': '/previous/one.png', 'test-2': '/previous/two.png'};
  int position = 2;
  int restoreCalls = 0;
  bool failNextRestore = false;

  @override
  Future<DesktopWallpaperSnapshot> captureDesktopState() async =>
      DesktopWallpaperSnapshot.native({
        'schemaVersion': 1,
        'adapter': 'test-native',
        'restoration': 'exact',
        'scope': 'all',
        'sharedOptions': {'position': position},
        'displays': [
          for (final entry in images.entries)
            {
              'id': entry.key,
              'imagePath': entry.value,
              'options': <String, Object?>{},
            },
        ],
      }, driverIdentity: 'test-native:trusted-hash');

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    for (final id in images.keys.toList()) {
      if (displayId == null || id == displayId) images[id] = imagePath;
    }
    position = placement.index;
  }

  @override
  Future<void> restoreDesktopState(DesktopWallpaperSnapshot snapshot) async {
    restoreCalls++;
    final raw = snapshot.toNativeJson();
    if (failNextRestore) {
      failNextRestore = false;
      final first = snapshot.images.entries.first;
      images[first.key] = first.value;
      throw StateError('test_partial_native_restore');
    }
    position = (raw['sharedOptions'] as Map)['position'] as int;
    images
      ..clear()
      ..addAll(snapshot.images);
  }
}

class UnsupportedWallpaperPlatform implements WallpaperPlatform {
  const UnsupportedWallpaperPlatform();

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'unsupported-test',
        desktop: false,
        lockScreen: false,
        perDisplay: false,
        placements: {},
        limitation: 'No compatible platform adapter',
      );

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async => const {};

  @override
  Future<String?> currentLockScreenWallpaper() async => null;

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'unsupported-display',
      name: 'Unsupported display',
      width: 1920,
      height: 1080,
      scale: 1,
      isPrimary: true,
    ),
  ];

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) => throw UnsupportedError('desktop');

  @override
  Future<void> setLockScreen({required String imagePath}) =>
      throw UnsupportedError('lock screen');
}

class FakeUiPlatformDriverManager extends PlatformDriverManager {
  FakeUiPlatformDriverManager(PortablePaths paths)
    : manifest = PlatformDriverManifest(
        apiVersion: 1,
        id: 'org.still.test.ui',
        name: 'UI test driver',
        version: '1.0.0',
        platforms: {Platform.operatingSystem},
        desktop: true,
        lockScreen: false,
        perDisplay: true,
        placements: const {WallpaperPlacement.fill},
        commands: const {},
        directory: '${paths.drivers}/org.still.test.ui',
        manifestBytes: const [],
      ),
      super(paths: paths, nativePlatform: const FakeWallpaperPlatform());

  final PlatformDriverManifest manifest;
  bool authorized = false;
  String? selectedId;
  int authorizationCalls = 0;

  @override
  String? get activeDriverId => selectedId;

  @override
  String get selectionMode => selectedId == null ? 'automatic' : 'manual';

  @override
  List<PlatformDriverRecord> get drivers => [
    PlatformDriverRecord(
      packagePath: manifest.directory,
      manifest: manifest,
      authorized: authorized,
      active: selectedId == manifest.id,
    ),
  ];

  @override
  Future<void> initialize() async {}

  @override
  Future<void> refresh() async {}

  @override
  Future<String> fingerprint(String id) async => List.filled(64, 'a').join();

  @override
  Future<void> authorizeAndSelect(
    String id, {
    String? expectedFingerprint,
  }) async {
    authorizationCalls++;
    authorized = true;
    selectedId = id;
  }

  @override
  Future<void> select(String id) async {
    selectedId = id;
  }

  @override
  Future<void> useNative() async {
    selectedId = null;
  }

  @override
  Future<void> revoke(String id) async {
    authorized = false;
    selectedId = null;
  }

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      WallpaperPlatformCapabilities(
        adapter: selectedId ?? 'test',
        desktop: true,
        lockScreen: true,
        perDisplay: true,
        placements: const {WallpaperPlacement.fill},
      );

  @override
  Future<List<DisplayDescriptor>> listDisplays() =>
      const FakeWallpaperPlatform().listDisplays();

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
