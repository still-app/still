import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/native_windows_platform.dart';
import 'package:still_desktop/platform/platform_driver.dart';
import 'package:still_desktop/platform/platform_driver_manager.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/core_bridge.dart';

class _FakeNativeDesktopBridge implements CoreBridge {
  final List<(String, Map<String, Object?>?)> calls = [];
  String lastImage = r'C:\wallpapers\initial.jpg';
  String lastPlacement = 'fill';

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?>? arguments,
  ]) async {
    calls.add((operation, arguments));
    if (operation != 'native_desktop') {
      throw UnsupportedError('Unexpected operation: $operation');
    }
    final command = arguments?['command'];
    return switch (command) {
      'capabilities' => {
        'adapter': 'windows-idesktopwallpaper',
        'desktop': true,
        'lockScreen': false,
        'perDisplay': true,
        'placements': ['fill', 'fit', 'stretch', 'center', 'tile'],
      },
      'list_displays' => [
        {
          'id': r'\\?\DISPLAY#1',
          'name': 'Primary Monitor',
          'width': 2560,
          'height': 1440,
          'scale': 1.25,
          'isPrimary': true,
        },
      ],
      'current_desktop_wallpapers' => {r'\\?\DISPLAY#1': lastImage},
      'capture_desktop_state' => {
        'driverIdentity': NativeWindowsDesktopPlatform.identity,
        'state': {
          'schemaVersion': 1,
          'adapter': 'windows-idesktopwallpaper',
          'restoration': 'exact',
          'scope': 'all',
          'sharedOptions': {
            'position': 4,
            'backgroundColor': 0,
            'enabled': true,
          },
          'displays': [
            {
              'id': r'\\?\DISPLAY#1',
              'imagePath': lastImage,
              'options': const <String, Object?>{},
            },
          ],
        },
      },
      'set_desktop' => () {
        lastImage = arguments?['image']! as String;
        lastPlacement = arguments?['placement']! as String;
        return null;
      }(),
      'restore_desktop_state' => () {
        final snapshot = arguments?['snapshot']! as Map<Object?, Object?>;
        final state = snapshot['state']! as Map<Object?, Object?>;
        final displays = state['displays']! as List<Object?>;
        final first = displays.first! as Map<Object?, Object?>;
        lastImage = first['imagePath']! as String;
        return null;
      }(),
      _ => throw UnsupportedError('Unexpected command: $command'),
    };
  }
}

void main() {
  test('PlatformDriverManager routes automatic and disabled modes natively via CoreBridge', () async {
    final temp = await Directory.systemTemp.createTemp('still-native-win-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = PortablePaths.discover(root: '${temp.path}/portable');
    final bridge = _FakeNativeDesktopBridge();
    final nativePlatform = NativeWindowsDesktopPlatform(bridge);
    final manager = PlatformDriverManager(
      paths: paths,
      nativePlatform: nativePlatform,
      installBundled: false,
      nativeBundledDriverId: 'org.still.platform.windows',
    );

    expect(
      await manager.executionIdentity(),
      NativeWindowsDesktopPlatform.identity,
    );

    final caps = await manager.capabilities();
    expect(caps.adapter, 'windows-idesktopwallpaper');
    expect(caps.desktop, isTrue);
    expect(caps.perDisplay, isTrue);

    final displays = await manager.listDisplays();
    expect(displays.single.id, r'\\?\DISPLAY#1');
    expect(displays.single.width, 2560);

    final before = await manager.captureDesktopState();
    expect(before, isNotNull);
    expect(before!.driverIdentity, NativeWindowsDesktopPlatform.identity);

    final image = File('${temp.path}/wall.png');
    await image.writeAsBytes(const [1, 2, 3, 4]);
    await manager.setDesktop(
      imagePath: image.path,
      placement: WallpaperPlacement.fit,
      displayId: r'\\?\DISPLAY#1',
    );
    expect(bridge.lastImage, image.absolute.path);
    expect(bridge.lastPlacement, 'fit');

    final current = await manager.currentDesktopWallpapers();
    expect(current[r'\\?\DISPLAY#1'], image.absolute.path);

    await manager.restoreDesktopState(before);
    expect(bridge.lastImage, r'C:\wallpapers\initial.jpg');

    await manager.disable();
    final disabledCaps = await manager.capabilities();
    expect(disabledCaps.desktop, isFalse);
    expect(disabledCaps.limitation, 'driver_disabled');
    expect(await manager.listDisplays(), isEmpty);
    await expectLater(
      () => manager.setDesktop(
        imagePath: image.path,
        placement: WallpaperPlacement.fill,
      ),
      throwsA(isA<PlatformDriverException>()),
    );
  });
}
