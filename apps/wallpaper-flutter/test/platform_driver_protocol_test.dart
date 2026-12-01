import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/platform_driver.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';

void main() {
  Future<(ScriptWallpaperPlatform, PortablePaths)> fixture({
    required Map<String, Object?> probe,
    bool session = false,
    List<String>? architectures,
  }) async {
    final root = await Directory.systemTemp.createTemp('still-protocol-');
    addTearDown(() => root.delete(recursive: true));
    final paths = PortablePaths.discover(root: '${root.path}/portable');
    final package = Directory('${paths.drivers}/org.example.protocol');
    await package.create(recursive: true);
    final script = File('${package.path}/driver');
    await script.writeAsString('''#!/bin/sh
case "\$1" in
  probe) printf '%s' '${jsonEncode(probe)}' ;;
  currentLockScreenWallpaper) printf 'null' ;;
  listDisplays) printf '[]' ;;
  setDesktop) printf '%s|%s' "\$HOME" "\$STILL_PLATFORM_DRIVER_API" > "\$STILL_PLATFORM_DRIVER_DATA/applied" ;;
esac
''');
    expect((await Process.run('/bin/chmod', ['755', script.path])).exitCode, 0);
    final file = File('${package.path}/driver.json');
    await file.writeAsString(
      jsonEncode({
        'apiVersion': 2,
        'id': 'org.example.protocol',
        'name': 'Protocol test',
        'version': '1.0.0',
        'platforms': [Platform.operatingSystem],
        'architectures':
            architectures ?? [PlatformDriverManifest.currentArchitecture],
        'sessionEnvironment': session,
        'capabilities': {
          'desktop': true,
          'perDisplay': true,
          'lockScreen': false,
          'placements': ['fill', 'fit'],
        },
        'commands': {
          for (final operation in [
            'probe',
            'listDisplays',
            'currentLockScreenWallpaper',
          ])
            operation: {
              'executable': 'driver',
              'arguments': [operation],
            },
          'setDesktop': {
            'executable': 'driver',
            'arguments': ['setDesktop', '{image}', '{placement}', '{display}'],
          },
        },
      }),
    );
    final manifest = await PlatformDriverManifest.load(file);
    final trust = PlatformDriverTrustStore(paths);
    await trust.remember(manifest);
    return (
      ScriptWallpaperPlatform(manifest: manifest, trustStore: trust),
      paths,
    );
  }

  final supported = {
    'adapter': 'test-session',
    'desktop': true,
    'lockScreen': false,
    'perDisplay': false,
    'placements': ['fill'],
  };

  test('runtime capability reduction prevents unsupported mutations and parses JSON null', () async {
    final (driver, paths) = await fixture(
      probe: {...supported, 'desktop': false, 'placements': <String>[]},
    );
    expect((await driver.capabilities()).desktop, isFalse);
    expect(await driver.currentLockScreenWallpaper(), isNull);
    await expectLater(
      driver.setDesktop(
        imagePath: '/unused',
        placement: WallpaperPlacement.fill,
      ),
      throwsA(isA<PlatformDriverException>()),
    );
    expect(
      await File('${paths.driverData}/${driver.manifest.id}/applied').exists(),
      isFalse,
    );
  }, skip: Platform.isWindows ? 'Requires POSIX process fixture' : false);

  test(
    'probe cannot add capabilities absent from its authorized manifest',
    () async {
      final (driver, _) = await fixture(
        probe: {...supported, 'lockScreen': true},
      );
      await expectLater(
        driver.capabilities(),
        throwsA(isA<PlatformDriverException>()),
      );
    },
    skip: Platform.isWindows ? 'Requires POSIX process fixture' : false,
  );

  test('architecture mismatch blocks execution and session access requires declared permission', () async {
    final (incompatible, paths) = await fixture(
      probe: supported,
      architectures: [
        PlatformDriverManifest.currentArchitecture == 'arm' ? 'x64' : 'arm',
      ],
    );
    await expectLater(
      incompatible.capabilities(),
      throwsA(isA<PlatformDriverException>()),
    );
    expect(
      await Directory('${paths.driverData}/${incompatible.manifest.id}')
          .exists(),
      isFalse,
    );
    for (final session in [false, true]) {
      final (driver, paths) = await fixture(probe: supported, session: session);
      await driver.setDesktop(
        imagePath: '/unused',
        placement: WallpaperPlacement.fill,
      );
      final value = await File(
        '${paths.driverData}/${driver.manifest.id}/applied',
      ).readAsString();
      expect(
        value,
        session
            ? '${Platform.environment['HOME']}|2'
            : '${paths.driverData}/${driver.manifest.id}/home|2',
      );
      await expectLater(
        driver.setDesktop(
          imagePath: '/unused',
          placement: WallpaperPlacement.fit,
        ),
        throwsA(isA<PlatformDriverException>()),
      );
    }
  }, skip: Platform.isWindows ? 'Requires POSIX process fixture' : false);
}
