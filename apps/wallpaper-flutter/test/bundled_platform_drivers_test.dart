import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/platform_driver_manager.dart';
import 'package:still_desktop/platform/portable_paths.dart';

class _PackageAssets extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(await File(key).readAsBytes());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('offline system bundle selects compatible code and preserves explicit trust decisions', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-bundled-drivers-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: '${directory.path}/portable');
    PlatformDriverManager manager() =>
        PlatformDriverManager(paths: paths, bundledAssets: _PackageAssets());
    final first = manager();
    await first.initialize();
    expect(first.drivers, hasLength(1));
    expect(
      first.drivers.every((driver) => driver.bundled && driver.authorized),
      isTrue,
    );
    final compatible = first.drivers.singleWhere(
      (driver) => driver.manifest!.supportsCurrentPlatform,
    );
    expect(compatible.runtimeCapabilities, isNotNull);
    expect(
      first.drivers
          .where((driver) => !driver.manifest!.supportsCurrentPlatform)
          .every(
            (driver) => !driver.active && driver.runtimeCapabilities == null,
          ),
      isTrue,
    );
    for (final driver in first.drivers) {
      for (final command in driver.manifest!.commands.keys) {
        expect(
          await (await driver.manifest!.executableFor(command)).length(),
          greaterThan(40),
        );
      }
    }
    if (compatible.runtimeCapabilities!.desktop) {
      expect(first.activeDriverId, compatible.id);
      expect(await first.listDisplays(), isNotEmpty);
      await first.select(compatible.id);
      final manual = manager();
      await manual.initialize();
      expect(manual.selectionMode, 'manual');
      expect(manual.activeDriverId, compatible.id);
    }
    await first.disable();
    final disabled = manager();
    await disabled.initialize();
    expect(disabled.selectionMode, 'disabled');
    expect(disabled.activeDriverId, isNull);
    expect((await disabled.capabilities()).desktop, isFalse);
    expect(await disabled.listDisplays(), isEmpty);

    await disabled.useNative();
    await disabled.revoke(compatible.id);
    final revoked = manager();
    await revoked.initialize();
    expect(
      revoked.drivers
          .singleWhere((driver) => driver.id == compatible.id)
          .authorized,
      isFalse,
    );
    expect(revoked.activeDriverId, isNull);
    // Re-enabling automatic discovery does not undo an explicit revocation.
    await revoked.useNative();
    expect(revoked.activeDriverId, isNull);
    expect((await revoked.capabilities()).desktop, isFalse);
    final reviewed = await revoked.fingerprint(compatible.id);
    await File('${compatible.packagePath}/changed-after-review.txt')
        .writeAsString('changed');
    await expectLater(
      revoked.authorizeAndSelect(compatible.id, expectedFingerprint: reviewed),
      throwsA(isA<Exception>()),
    );
    await revoked.refresh();
    expect(
      revoked.drivers
          .singleWhere((driver) => driver.id == compatible.id)
          .authorized,
      isFalse,
    );
    // An official-looking name cannot grant trust or bypass the OS check.
    const foreignId = 'org.still.platform.foreign';
    final foreignDirectory = Directory('${paths.drivers}/$foreignId');
    await foreignDirectory.create();
    for (final file in Directory(
      compatible.packagePath,
    ).listSync().whereType<File>()) {
      await file.copy('${foreignDirectory.path}/${file.uri.pathSegments.last}');
    }
    final manifestFile = File('${foreignDirectory.path}/driver.json');
    final manifest =
        jsonDecode(await manifestFile.readAsString()) as Map<String, Object?>;
    manifest['id'] = foreignId;
    manifest['platforms'] = [Platform.isWindows ? 'linux' : 'windows'];
    await manifestFile.writeAsString(jsonEncode(manifest));
    await revoked.refresh();
    final changed = revoked.drivers.singleWhere(
      (driver) => driver.id == foreignId,
    );
    expect(changed.bundled, isFalse);
    expect(changed.authorized, isFalse);
    expect(changed.runtimeCapabilities, isNull);
    expect(changed.active, isFalse);
    await expectLater(
      revoked.authorizeAndSelect(foreignId),
      throwsA(isA<Exception>()),
    );
  });
}
