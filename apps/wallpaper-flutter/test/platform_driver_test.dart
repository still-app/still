import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/platform_driver.dart';
import 'package:still_desktop/platform/platform_driver_manager.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';

void main() {
  test('portable paths create every owned directory below one root', () async {
    final temporary = await Directory.systemTemp.createTemp('still-paths-');
    addTearDown(() => temporary.delete(recursive: true));
    final paths = PortablePaths.discover(root: '${temporary.path}/portable');
    await paths.ensureLayout();

    expect(await Directory(paths.library).exists(), isTrue);
    expect(await Directory(paths.drivers).exists(), isTrue);
    expect(await Directory(paths.driverData).exists(), isTrue);
    expect(await Directory(paths.permissions).exists(), isTrue);
    expect(await Directory(paths.backups).exists(), isTrue);
    expect(await Directory(paths.diagnostics).exists(), isTrue);
    expect(await Directory(paths.temporary).exists(), isTrue);
    expect(paths.stateFile.startsWith(paths.root), isTrue);
    expect(paths.settingsFile.startsWith(paths.root), isTrue);
  });

  test(
    'driver authorization is remembered and invalidated by code changes',
    () async {
      if (Platform.isWindows) {
        markTestSkipped('Requires a POSIX shell');
        return;
      }
      final temporary = await Directory.systemTemp.createTemp('still-driver-');
      addTearDown(() => temporary.delete(recursive: true));
      final paths = PortablePaths.discover(root: '${temporary.path}/portable');
      final driverDirectory = Directory(
        '${paths.drivers}/org.still.test.driver',
      );
      await driverDirectory.create(recursive: true);
      final executable = File('${driverDirectory.path}/driver.sh');
      await executable.writeAsString('''#!/bin/sh
if [ "\$1" = "list" ]; then
  printf '[{"id":"test-1","name":"Test display","width":1920,"height":1080,"scale":1,"isPrimary":true}]'
else
  printf '%s|%s|%s' "\$2" "\$3" "\$4" > "\$STILL_PLATFORM_DRIVER_DATA/result.txt"
  printf '%s\n' "\$STILL_PLATFORM_DRIVER_DATA" "\$HOME" "\$USERPROFILE" "\$XDG_CONFIG_HOME" "\$XDG_CACHE_HOME" "\$XDG_DATA_HOME" "\$TMPDIR" "\$TEMP" > "\$STILL_PLATFORM_DRIVER_DATA/environment.txt"
fi
''');
      final helper = File('${driverDirectory.path}/helper.conf');
      await helper.writeAsString('helper-v1');
      final chmod = await Process.run('chmod', ['+x', executable.path]);
      expect(chmod.exitCode, 0);
      final manifestFile = File('${driverDirectory.path}/driver.json');
      await manifestFile.writeAsString(
        jsonEncode({
          'apiVersion': 1,
          'id': 'org.still.test.driver',
          'name': 'Test driver',
          'version': '1.0.0',
          'platforms': [Platform.operatingSystem],
          'capabilities': {
            'desktop': true,
            'lockScreen': false,
            'perDisplay': true,
            'placements': ['fill', 'fit'],
          },
          'commands': {
            'listDisplays': {
              'executable': 'driver.sh',
              'arguments': ['list'],
            },
            'setDesktop': {
              'executable': 'driver.sh',
              'arguments': ['set', '{image}', '{placement}', '{display}'],
            },
          },
        }),
      );

      final manifest = await PlatformDriverManifest.load(manifestFile);
      final trust = PlatformDriverTrustStore(paths);
      final platform = ScriptWallpaperPlatform(
        manifest: manifest,
        trustStore: trust,
      );
      expect(await trust.isAuthorized(manifest), isFalse);
      await expectLater(
        platform.listDisplays(),
        throwsA(isA<PlatformDriverAuthorizationRequired>()),
      );

      await trust.remember(manifest);
      expect(await trust.isAuthorized(manifest), isTrue);
      final trustFile = File(paths.driverTrustFile);
      await trustFile.rename('${trustFile.path}.bak');
      expect(await trust.isAuthorized(manifest), isTrue);
      expect(await trustFile.exists(), isTrue);
      await helper.writeAsString('updated-helper');
      expect(
        await trust.isAuthorized(manifest),
        isFalse,
        reason: 'every package file participates in remembered authorization',
      );
      await trust.remember(manifest);
      final displays = await platform.listDisplays();
      expect(displays.single.id, 'test-1');
      expect(displays.single.width, 1920);

      final image = File('${temporary.path}/wallpaper.png');
      await image.writeAsBytes([1, 2, 3]);
      await platform.setDesktop(
        imagePath: image.path,
        placement: WallpaperPlacement.fit,
        displayId: 'test-1',
      );
      final invocation = await File(
        '${paths.driverData}${Platform.pathSeparator}org.still.test.driver'
        '${Platform.pathSeparator}result.txt',
      ).readAsString();
      expect(invocation, '${image.absolute.path}|fit|test-1');
      final driverData =
          '${paths.driverData}${Platform.pathSeparator}org.still.test.driver';
      final environment = await File(
        '$driverData${Platform.pathSeparator}environment.txt',
      ).readAsLines();
      expect(environment, hasLength(8));
      expect(
        environment.every((value) => value.startsWith(driverData)),
        isTrue,
      );

      await executable.writeAsString(
        '${await executable.readAsString()}\n# changed',
      );
      expect(await trust.isAuthorized(manifest), isFalse);
      await expectLater(
        platform.setDesktop(
          imagePath: image.path,
          placement: WallpaperPlacement.fill,
        ),
        throwsA(isA<PlatformDriverAuthorizationRequired>()),
      );
    },
  );

  test('driver executable cannot escape its portable package', () async {
    final temporary = await Directory.systemTemp.createTemp('still-escape-');
    addTearDown(() => temporary.delete(recursive: true));
    final driverDirectory = Directory('${temporary.path}/driver');
    await driverDirectory.create();
    final outside = File('${temporary.path}/outside');
    await outside.writeAsString('outside');
    final manifestFile = File('${driverDirectory.path}/driver.json');
    await manifestFile.writeAsString(
      jsonEncode({
        'apiVersion': 1,
        'id': 'org.still.test.escape',
        'name': 'Escape driver',
        'version': '1.0.0',
        'platforms': [Platform.operatingSystem],
        'capabilities': {'desktop': true},
        'commands': {
          'setDesktop': {
            'executable': '../outside',
            'arguments': ['{image}'],
          },
        },
      }),
    );

    await expectLater(
      PlatformDriverManifest.load(manifestFile),
      throwsA(isA<PlatformDriverException>()),
    );
  });

  test('manager installs and upgrades a driver folder atomically', () async {
    if (Platform.isWindows) {
      markTestSkipped('Requires a POSIX shell');
      return;
    }
    final temporary = await Directory.systemTemp.createTemp('still-install-');
    addTearDown(() => temporary.delete(recursive: true));
    final paths = PortablePaths.discover(root: '${temporary.path}/portable');
    final source = Directory('${temporary.path}/incoming-driver');
    await source.create();
    final executable = File('${source.path}/driver.sh');
    await executable.writeAsString('''#!/bin/sh
printf '[{"id":"installed","name":"Installed","width":1920,"height":1080,"scale":1,"isPrimary":true}]'
''');
    expect((await Process.run('chmod', ['+x', executable.path])).exitCode, 0);
    await File('${source.path}/helper.conf').writeAsString('v1');
    await File('${source.path}/driver.json').writeAsString(
      jsonEncode({
        'apiVersion': 1,
        'id': 'org.still.test.installed',
        'name': 'Installed driver',
        'version': '1.0.0',
        'platforms': [Platform.operatingSystem],
        'capabilities': {'desktop': false},
        'commands': {
          'listDisplays': {'executable': 'driver.sh', 'arguments': <String>[]},
        },
      }),
    );
    final manager = PlatformDriverManager(
      paths: paths,
      nativePlatform: _FakeNativePlatform(),
    );

    final id = await manager.installFromDirectory(source.path);
    expect(id, 'org.still.test.installed');
    expect(manager.drivers, hasLength(1));
    expect(manager.drivers.single.authorized, isFalse);
    final installedDirectory = Directory(
      '${paths.drivers}${Platform.pathSeparator}$id',
    );
    expect(await installedDirectory.exists(), isTrue);

    await manager.authorizeAndSelect(id);
    expect((await manager.listDisplays()).single.id, 'installed');
    await File('${source.path}/helper.conf').writeAsString('updated');
    await manager.installFromDirectory(source.path);

    expect(manager.activeDriverId, isNull);
    expect(manager.selectionMode, 'manual');
    expect(manager.drivers.single.authorized, isFalse);
    expect(
      await File('${installedDirectory.path}/helper.conf').readAsString(),
      'updated',
    );
  });

  test('manager discovers, remembers and composes a selected driver', () async {
    if (Platform.isWindows) {
      markTestSkipped('Requires a POSIX shell');
      return;
    }
    final temporary = await Directory.systemTemp.createTemp('still-manager-');
    addTearDown(() => temporary.delete(recursive: true));
    final paths = PortablePaths.discover(root: '${temporary.path}/portable');
    final package = Directory('${paths.drivers}/org.still.test.manager');
    await package.create(recursive: true);
    final executable = File('${package.path}/driver.sh');
    await executable.writeAsString('''#!/bin/sh
if [ "\$1" = "list" ]; then
  printf '[{"id":"script-display","name":"Script display","width":3440,"height":1440,"scale":1,"isPrimary":true}]'
else
  printf '%s' "\$2" > "\$STILL_PLATFORM_DRIVER_DATA/result.txt"
fi
''');
    expect((await Process.run('chmod', ['+x', executable.path])).exitCode, 0);
    await File('${package.path}/driver.json').writeAsString(
      jsonEncode({
        'apiVersion': 1,
        'id': 'org.still.test.manager',
        'name': 'Manager driver',
        'version': '1.0.0',
        'platforms': [Platform.operatingSystem],
        'capabilities': {
          'desktop': true,
          'lockScreen': false,
          'perDisplay': true,
          'placements': ['fill'],
        },
        'commands': {
          'listDisplays': {
            'executable': 'driver.sh',
            'arguments': ['list'],
          },
          'setDesktop': {
            'executable': 'driver.sh',
            'arguments': ['set', '{image}', '{display}'],
          },
        },
      }),
    );
    final native = _FakeNativePlatform();
    final manager = PlatformDriverManager(paths: paths, nativePlatform: native);

    await manager.initialize();
    expect(manager.drivers, hasLength(1));
    expect(manager.drivers.single.authorized, isFalse);
    await expectLater(
      manager.select('org.still.test.manager'),
      throwsA(isA<PlatformDriverAuthorizationRequired>()),
    );

    await manager.authorizeAndSelect('org.still.test.manager');
    expect(manager.activeDriverId, 'org.still.test.manager');
    expect(manager.drivers.single.authorized, isTrue);
    final capabilities = await manager.capabilities();
    expect(capabilities.desktop, isTrue);
    expect(capabilities.lockScreen, isTrue);
    expect(capabilities.adapter, 'org.still.test.manager');
    expect((await manager.listDisplays()).single.id, 'script-display');

    final image = File('${temporary.path}/selected.png')
      ..writeAsBytesSync([1, 2, 3]);
    await manager.setDesktop(
      imagePath: image.path,
      placement: WallpaperPlacement.fill,
    );
    expect(
      File(
        '${paths.driverData}${Platform.pathSeparator}org.still.test.manager'
        '${Platform.pathSeparator}result.txt',
      ).readAsStringSync(),
      image.absolute.path,
    );
    await manager.setLockScreen(imagePath: image.path);
    expect(native.lockScreenCalls, 1);

    final restored = PlatformDriverManager(
      paths: paths,
      nativePlatform: native,
    );
    await restored.initialize();
    expect(restored.activeDriverId, 'org.still.test.manager');
    expect(restored.drivers.single.authorized, isTrue);

    final selectionFile = File(paths.platformDriverSelectionFile);
    await selectionFile.rename('${selectionFile.path}.bak');
    final recovered = PlatformDriverManager(
      paths: paths,
      nativePlatform: native,
    );
    await recovered.initialize();
    expect(recovered.activeDriverId, 'org.still.test.manager');
    expect(await selectionFile.exists(), isTrue);

    await executable.writeAsString(
      '${await executable.readAsString()}\n# edit',
    );
    await restored.refresh();
    expect(restored.drivers.single.authorized, isFalse);
    await expectLater(
      restored.setDesktop(
        imagePath: image.path,
        placement: WallpaperPlacement.fill,
      ),
      throwsA(isA<PlatformDriverAuthorizationRequired>()),
    );

    await restored.useNative();
    expect(restored.activeDriverId, isNull);
    expect((await restored.listDisplays()).single.id, 'native-display');
  });

  test('driver output is bounded and the process is terminated', () async {
    if (Platform.isWindows) {
      markTestSkipped('Requires a POSIX shell');
      return;
    }
    final temporary = await Directory.systemTemp.createTemp('still-output-');
    addTearDown(() => temporary.delete(recursive: true));
    final paths = PortablePaths.discover(root: '${temporary.path}/portable');
    final package = Directory('${paths.drivers}/org.still.test.output');
    await package.create(recursive: true);
    final executable = File('${package.path}/driver.sh');
    await executable.writeAsString('''#!/bin/sh
yes x | head -c 1200000
''');
    expect((await Process.run('chmod', ['+x', executable.path])).exitCode, 0);
    final manifestFile = File('${package.path}/driver.json');
    await manifestFile.writeAsString(
      jsonEncode({
        'apiVersion': 1,
        'id': 'org.still.test.output',
        'name': 'Output driver',
        'version': '1.0.0',
        'platforms': [Platform.operatingSystem],
        'capabilities': {'desktop': false},
        'commands': {
          'listDisplays': {'executable': 'driver.sh', 'arguments': <String>[]},
        },
      }),
    );
    final manifest = await PlatformDriverManifest.load(manifestFile);
    final trust = PlatformDriverTrustStore(paths);
    await trust.remember(manifest);
    final platform = ScriptWallpaperPlatform(
      manifest: manifest,
      trustStore: trust,
    );

    await expectLater(
      platform.listDisplays(),
      throwsA(
        isA<PlatformDriverException>().having(
          (error) => error.message,
          'message',
          contains('1024 KiB'),
        ),
      ),
    );
  });

  test('driver capability claims require matching command arguments', () async {
    if (Platform.isWindows) {
      markTestSkipped('Requires a POSIX shell');
      return;
    }
    final temporary = await Directory.systemTemp.createTemp('still-contract-');
    addTearDown(() => temporary.delete(recursive: true));
    final package = Directory('${temporary.path}/driver');
    await package.create();
    final executable = File('${package.path}/driver.sh');
    await executable.writeAsString('#!/bin/sh\nexit 0\n');
    expect((await Process.run('chmod', ['+x', executable.path])).exitCode, 0);
    final manifest = File('${package.path}/driver.json');
    await manifest.writeAsString(
      jsonEncode({
        'apiVersion': 1,
        'id': 'org.still.test.contract',
        'name': 'Invalid capability driver',
        'version': '1.0.0',
        'platforms': [Platform.operatingSystem],
        'capabilities': {
          'desktop': true,
          'perDisplay': true,
          'placements': ['fill', 'fit'],
        },
        'commands': {
          'setDesktop': {
            'executable': 'driver.sh',
            'arguments': ['{image}'],
          },
        },
      }),
    );

    await expectLater(
      PlatformDriverManifest.load(manifest),
      throwsA(
        isA<PlatformDriverException>().having(
          (error) => error.message,
          'message',
          anyOf(contains('{placement}'), contains('{display}')),
        ),
      ),
    );
  });
}

class _FakeNativePlatform implements WallpaperPlatform {
  int lockScreenCalls = 0;

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'native-test',
        desktop: false,
        lockScreen: true,
        perDisplay: false,
        placements: {},
      );

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async => const {};

  @override
  Future<String?> currentLockScreenWallpaper() async => null;

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'native-display',
      name: 'Native display',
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
  }) async {}

  @override
  Future<void> setLockScreen({required String imagePath}) async {
    lockScreenCalls++;
  }
}
