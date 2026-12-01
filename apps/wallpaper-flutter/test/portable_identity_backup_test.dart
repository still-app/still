import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/portable_data/layout.dart';
import 'package:still_desktop/services/portable_data_service.dart';

class _MetadataBridge implements CoreBridge, RootLeaseBridge {
  @override
  bool get available => true;
  @override
  Future<T> withExclusiveRootLease<T>(Future<T> Function() action) => action();
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) => throw StateError('Metadata-only restore must not use SQLite');
}

void main() {
  for (final installed in [false, true]) {
    test('device identity never leaves ${installed ? 'installed' : 'portable'} profile', () async {
      final root = await Directory.systemTemp.createTemp(
        'still-device-backup-',
      );
      try {
        final paths = installed
            ? PortablePaths.fromStorageLayout({
                'schemaVersion': 1,
                'mode': 'installed',
                'root': '${root.path}/data',
                'data': '${root.path}/data',
                'config': '${root.path}/config',
                'state': '${root.path}/state',
                'cache': '${root.path}/cache',
                'temporary': '${root.path}/cache/temp',
              })
            : PortablePaths.discover(root: root.path);
        await paths.ensureLayout();
        for (final name in [
          'wallpaper-sync-identity-v2',
          '.wallpaper-sync-identity-v2-incomplete',
        ]) {
          final key = File('${paths.config}/permissions/$name/private-key.pem');
          await key.parent.create(recursive: true);
          await key.writeAsString('device private key');
        }
        await File(paths.settingsFile).writeAsString('preferences');
        for (final suffix in ['', '.bak', '.tmp']) {
          await File(
            '${paths.config}/permissions/wallpaper-sync-pairing-v2.json$suffix',
          ).writeAsString('pending one-time confirmation');
        }
        for (final credentials in [false, true]) {
          final entries = await PortableBackupLayout(paths)
              .persistentFiles(includeCredentials: credentials);
          expect(
            entries.map((entry) => entry.$2),
            contains('config/settings.json'),
          );
          expect(
            entries.any((entry) => entry.$2.contains('identity-v2')),
            isFalse,
          );
          expect(
            entries.any((entry) => entry.$2.contains('pairing-v2')),
            isFalse,
          );
        }
        final service = PortableDataService(
          paths: paths,
          coreBridge: _MetadataBridge(),
        );
        final archive = await service.createBackup();
        await File(paths.settingsFile).writeAsString('later preferences');
        await service.restoreBackup(archive.path);
        expect(await File(paths.settingsFile).readAsString(), 'preferences');
        expect(
          await File(
            '${paths.config}/permissions/wallpaper-sync-identity-v2/private-key.pem',
          ).readAsString(),
          'device private key',
        );
        expect(
          await File(
            '${paths.config}/permissions/wallpaper-sync-pairing-v2.json',
          ).exists(),
          isFalse,
        );
      } finally {
        await root.delete(recursive: true);
      }
    });
  }
}
