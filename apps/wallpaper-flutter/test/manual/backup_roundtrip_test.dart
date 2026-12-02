// Opt-in Windows portable -> Linux installed -> Windows portable verification.
// Only public disposable fixtures and locally generated test identities are used.
@Tags(['manual'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_identity.dart';
import 'package:still_desktop/models/library_metadata.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/private_storage.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_repository.dart';
import 'package:still_desktop/services/local_library_repository.dart';
import 'package:still_desktop/services/portable_data_service.dart';

const _password = 'Still backup fixture - 20261130';
const _session = 'PUBLIC-TEST-SESSION-NOT-AN-AUTHENTICATION-TOKEN';
const _proxy = 'PUBLIC-TEST-PROXY-NOT-A-REAL-CREDENTIAL';
const _description = 'Cross-platform archive verification · 测试';

Future<String> _hash(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

void main() {
  final env = Platform.environment;
  test(
    'real encrypted portable/installed backup round trip between operating systems',
    () async {
      final phase = env['STILL_BACKUP_PHASE']!;
      expect(['create', 'installed', 'returned'], contains(phase));
      if (phase == 'installed') expect(Platform.isLinux, isTrue);
      final root = Directory(env['STILL_BACKUP_ROOT']!).absolute;
      final reportFile = File('${root.path}/report.json');
      expect(await reportFile.exists(), isFalse);
      final library = File(env['STILL_TEST_CORE_LIBRARY']!).absolute;
      expect(await library.exists(), isTrue);
      final report = <String, Object?>{
        'phase': phase,
        'platform': Platform.operatingSystem,
        'native_library_sha256': await _hash(library),
        'native_gui_exercised': false,
        'test_credentials_only': true,
      };
      PortablePaths paths;
      if (phase == 'installed') {
        for (final name in [
          'config',
          'data',
          'state',
          'cache',
          'run',
          'home',
        ]) {
          await ensurePrivateDirectory('${root.path}/xdg/$name');
        }
        final resolution = NativeCoreBridge.resolveStoragePathsSync(
          mode: 'installed',
          operatingSystem: 'linux',
          executablePath: '${root.path}/launcher/still_desktop',
          libraryPath: library.path,
          environment: {
            'HOME': '${root.path}/xdg/home',
            'XDG_CONFIG_HOME': '${root.path}/xdg/config',
            'XDG_DATA_HOME': '${root.path}/xdg/data',
            'XDG_STATE_HOME': '${root.path}/xdg/state',
            'XDG_CACHE_HOME': '${root.path}/xdg/cache',
            'XDG_RUNTIME_DIR': '${root.path}/xdg/run',
          },
        );
        paths = PortablePaths.fromStorageLayout(
          (resolution['layout'] as Map).cast<String, Object?>(),
        );
        expect(paths.mode, 'installed');
        expect(paths.root, '${root.path}/xdg/data/still');
        expect(paths.config, '${root.path}/xdg/config/still');
        expect(paths.state, '${root.path}/xdg/state/still');
      } else {
        paths = PortablePaths.discover(root: '${root.path}/便携资料 portable');
      }
      expect(await File(paths.databaseFile).exists(), isFalse);
      final core = NativeCoreBridge.discover(
        paths: paths,
        libraryPath: library.path,
      );
      await core.withExclusiveRootLease(
        () => core.request('prepare_storage_profile', {
          'layout': paths.storageLayout,
        }),
      );
      await paths.ensureLayout();
      final ownIdentity = await LanTlsIdentity.load(core);
      final store = PortableDataService(paths: paths, coreBridge: core);
      report['storage_mode'] = paths.mode;
      report['own_identity_fingerprint'] = ownIdentity.fingerprint;
      try {
        Map<String, Object?> manifest;
        if (phase == 'create') {
          final imported = await LocalLibraryRepository(paths: paths)
              .importFiles([
                File('test/fixtures/images/alpine-stillness.png').absolute.path,
              ]);
          final asset = imported.single;
          final scan =
              await core.request('scan_path', {'path': asset.assetPath}) as Map;
          expect((scan['assetIds'] as List).single, asset.id);
          await core.request('set_favorite', {
            'asset_id': asset.id,
            'favorite': true,
          });
          final metadata = CoreLibraryMetadataRepository(core);
          final original = await metadata.read(asset);
          await metadata.save(
            asset,
            expectedRevision: original.revision,
            patch: {LibraryMetadataField.description: _description},
          );
          await core.request('set_setting', {
            'key': 'backup.fixture',
            'value': 'source-retained',
          });
          await core.request('set_setting', {
            'key': 'network.proxy_password',
            'value': _proxy,
          });
          await core.request('get_automation', {
            'legacy': {'intervalSeconds': 30},
          });
          await File(paths.settingsFile).writeAsString('{"locale":"en"}');
          await File(paths.stateFile)
              .writeAsString(jsonEncode({'selectedWallpaperId': asset.id}));
          await File(paths.syncSessionFile).writeAsString(_session);
          await File('${paths.permissions}/wallpaper-sync-pairing-v2.json')
              .writeAsString('public disposable pending invitation');
          final safe = await store.createBackup();
          final raw = String.fromCharCodes(await File(safe.path).readAsBytes());
          expect(raw, isNot(contains(_session)));
          expect(raw, isNot(contains(_proxy)));
          expect(
            raw,
            isNot(
              contains(await File(ownIdentity.privateKeyPath).readAsString()),
            ),
          );
          report['default_plaintext_backup_excludes_credentials_and_identity'] =
              true;
          manifest = {
            'assetId': asset.id,
            'imageSha256': await _hash(File(asset.assetPath)),
            'settingsSha256': await _hash(File(paths.settingsFile)),
            'stateSha256': await _hash(File(paths.stateFile)),
            'automationSha256': await _hash(File(paths.automationFile)),
            'originIdentity': ownIdentity.fingerprint,
          };
        } else {
          manifest = (jsonDecode(
            await File('${root.path}/incoming/manifest.json').readAsString(),
          ) as Map).cast<String, Object?>();
          expect(ownIdentity.fingerprint, isNot(manifest['originIdentity']));
          final incoming = File('${root.path}/incoming/transfer.stillbackup');
          expect(await _hash(incoming), manifest['archiveSha256']);
          final archive = await incoming.copy(
            '${paths.backups}/incoming.stillbackup',
          );
          await core.request('set_setting', {
            'key': 'backup.fixture',
            'value': 'destination-current',
          });
          await File(paths.settingsFile).writeAsString('destination-current');
          final marker = await File('${paths.root}/.still-storage.json')
              .readAsString();
          for (final password in <String?>[
            null,
            'incorrect public test password',
          ]) {
            await expectLater(
              store.restoreBackup(archive.path, password: password),
              throwsException,
            );
            expect(
              await File(paths.settingsFile).readAsString(),
              'destination-current',
            );
            expect(
              await core.request('get_setting', {'key': 'backup.fixture'}),
              'destination-current',
            );
          }
          final corrupted = await File(archive.path).readAsBytes();
          corrupted[corrupted.length - 1] ^= 1;
          final broken = File('${paths.backups}/corrupted.stillbackup');
          await broken.writeAsBytes(corrupted);
          await expectLater(
            store.restoreBackup(broken.path, password: _password),
            throwsException,
          );
          expect(
            await File(paths.settingsFile).readAsString(),
            'destination-current',
          );
          expect(
            await core.request('get_setting', {'key': 'backup.fixture'}),
            'destination-current',
          );
          report['missing_wrong_password_and_tamper_leave_current_data_unchanged'] =
              true;
          await store.restoreBackup(archive.path, password: _password);
          expect(
            await File('${paths.root}/.still-storage.json').readAsString(),
            marker,
          );
          expect(
            (await LanTlsIdentity.load(core)).fingerprint,
            ownIdentity.fingerprint,
          );
          expect(
            await File('${paths.permissions}/wallpaper-sync-pairing-v2.json')
                .exists(),
            isFalse,
          );
          expect(
            await core.request('get_setting', {'key': 'backup.fixture'}),
            'source-retained',
          );
          expect(
            await core.request('get_setting', {
              'key': 'network.proxy_password',
            }),
            _proxy,
          );
          expect(await File(paths.syncSessionFile).readAsString(), _session);
          expect(
            await _hash(File(paths.settingsFile)),
            manifest['settingsSha256'],
          );
          expect(await _hash(File(paths.stateFile)), manifest['stateSha256']);
          expect(
            await _hash(File(paths.automationFile)),
            manifest['automationSha256'],
          );
          final assets = await LocalLibraryRepository(paths: paths).scan();
          final asset = assets.single;
          expect(asset.id, manifest['assetId']);
          expect(await _hash(File(asset.assetPath)), manifest['imageSha256']);
          expect(await paths.containsResolved(asset.assetPath), isTrue);
          final snapshot = await core.request('snapshot') as Map;
          expect((snapshot['assets'] as List), hasLength(1));
          final dbAsset = (snapshot['assets'] as List).single as Map;
          expect(dbAsset['id'], manifest['assetId']);
          final nativeImage = File(dbAsset['local_path'] as String);
          expect(await nativeImage.exists(), isTrue);
          expect(await paths.containsResolved(nativeImage.path), isTrue);
          expect(await _hash(nativeImage), manifest['imageSha256']);
          expect(
            ((snapshot['favorites'] as List).single as Map)['asset_id'],
            asset.id,
          );
          final metadata = await CoreLibraryMetadataRepository(core)
              .read(asset);
          expect(
            metadata.overrides[LibraryMetadataField.description],
            _description,
          );
          report['real_sqlite_image_favorite_metadata_and_classified_files_restored'] =
              true;
          report['database_and_local_image_paths_rebased_to_target'] = true;
          report['target_layout_and_device_identity_preserved'] = true;
        }
        final encrypted = await store.createBackup(
          includeCredentials: true,
          password: _password,
        );
        expect(encrypted.encrypted, isTrue);
        final outgoing = Directory('${root.path}/outgoing');
        await ensurePrivateDirectory(outgoing.path);
        final archive = await File(encrypted.path)
            .copy('${outgoing.path}/transfer.stillbackup');
        manifest['archiveSha256'] = await _hash(archive);
        await File('${outgoing.path}/manifest.json')
            .writeAsString(jsonEncode(manifest));
        report['outgoing_archive_sha256'] = manifest['archiveSha256'];
        report['passed'] = true;
      } finally {
        await core.closeUnusedProfileLease();
        await reportFile.writeAsString(
          const JsonEncoder.withIndent('  ').convert(report),
        );
      }
    },
    skip: env['STILL_BACKUP_ROUNDTRIP'] != '1',
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
