// Opt-in real native/Wasm lifecycle verification. Channel bytes are supplied by
// an explicitly controlled downloader; this does not establish HTTPS behavior.
@Tags(['manual'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/plugins_workspace/controller.dart';
import 'package:still_desktop/features/sources_workspace/controller.dart';
import 'package:still_desktop/platform/application_resources.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/image_processing_service.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';
import 'package:still_desktop/services/source_manager.dart';
import 'package:still_desktop/services/story_translation_service.dart';

const _id = 'org.example.verification.lifecycle';
const _a = 'https://publisher-a.example.invalid/catalog.json';
const _b = 'https://publisher-b.example.invalid/catalog.json';
const _files = ['plugin.toml', 'plugin.wasm', 'logo.png', 'README.md'];

Future<String> _hash(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  test(
    'native package lifecycle, publisher affinity, rollback and drain',
    () async {
      final root = Directory(env['STILL_PLUGIN_LIFECYCLE_ROOT']!).absolute;
      await root.create(recursive: true);
      final reportFile = File('${root.path}/report.json');
      expect(await reportFile.exists(), isFalse);
      final fixtures = Directory(env['STILL_PLUGIN_LIFECYCLE_FIXTURES']!)
          .absolute;
      final library = File(env['STILL_TEST_CORE_LIBRARY']!).absolute;
      final paths = PortablePaths.discover(
        root: '${root.path}/isolated profile',
      );
      expect(await File(paths.databaseFile).exists(), isFalse);
      final core = NativeCoreBridge.discover(
        paths: paths,
        libraryPath: library.path,
      );
      await paths.ensureLayout();
      final cases = <String>[];
      final report = <String, Object?>{
        'platform': Platform.operatingSystem,
        'native_library_sha256': await _hash(library),
        'native_gui_exercised': false,
        'real_native_bridge_and_wasm': true,
        'channel_download_transport': 'controlled byte fixture, no live TLS',
        'fixture_manifest_sha256': await _hash(
          File('${fixtures.path}/manifest.json'),
        ),
        'cases': cases,
      };
      final sources = SourceManager(core);
      final processing = ImageProcessingService(core, paths);
      final policy = ContentPolicyController(core);
      final translation = StoryTranslationService(core);
      final ui = PluginUiService(core);
      final requests = <String>[];
      final errors = <String>[];
      var versionA = '1.0.0', versionB = '1.2.0';
      var corrupt = false;
      Completer<void>? downloadStarted, releaseDownload;
      Future<List<int>> download(Uri url, int maxBytes) async {
        requests.add(url.toString());
        final version = url.host.startsWith('publisher-a')
            ? versionA
            : versionB;
        if (url.path == '/catalog.json') {
          return utf8.encode(
            jsonEncode({
              'schema_version': 1,
              'plugins': [
                {
                  'id': _id,
                  'name': 'Native verification source',
                  'version': version,
                  'files': {
                    for (final name in _files)
                      name: await _hash(
                        File('${fixtures.path}/$version/$name'),
                      ),
                  },
                },
              ],
            }),
          );
        }
        expect(url.pathSegments.first, _id);
        final name = url.pathSegments.last;
        expect(_files, contains(name));
        if (name == 'README.md' && releaseDownload != null) {
          downloadStarted!.complete();
          await releaseDownload.future;
        }
        final bytes = await File('${fixtures.path}/$version/$name')
            .readAsBytes();
        if (corrupt && name == 'plugin.wasm') bytes[bytes.length - 1] ^= 1;
        expect(bytes.length, lessThanOrEqualTo(maxBytes));
        return bytes;
      }

      final owner = PluginsWorkspaceController(
        bridge: core,
        paths: paths,
        sources: sources,
        processing: processing,
        policy: policy,
        translation: translation,
        ui: ui,
        resources: ApplicationResources.discover(
          executablePath: '${root.path}/launcher/still_desktop',
          operatingSystem: Platform.operatingSystem,
        ),
        download: download,
        onCatalogChanged: () {},
        onError: (code, error) => errors.add('$code: $error'),
      );
      final workspace = SourcesWorkspaceController(
        manager: sources,
        catalogChanges: owner,
        plugins: () => owner.sourcePlugins,
        reloadCatalog: owner.reloadAfterCommit,
      );
      Future<String> installedVersion() async {
        final all = await core.request('list_source_plugins') as Map;
        expect(all['issues'], isEmpty);
        return ((all['plugins'] as List).cast<Map>().singleWhere(
                  (p) => p['manifest']['id'] == _id,
                )['manifest']
                as Map)['version']
            as String;
      }

      Future<Object?> instances() =>
          core.request('sources', {'command': 'list_instances'});
      Future<void> noTemporaryPackages() async {
        final remaining = await Directory(paths.temporary).list().toList();
        expect(
          remaining.where(
            (entry) => RegExp(
              r'plugin-(update|stage|backup)-',
            ).hasMatch(entry.uri.pathSegments.where((p) => p.isNotEmpty).last),
          ),
          isEmpty,
        );
      }

      try {
        await owner.initialize(installBundled: false);
        await owner.updates.load();
        await owner.updates.configure(channels: [_a, _b], enabled: false);
        expect(await owner.browse(), isTrue);
        final entry = owner.storeEntries.singleWhere(
          (entry) => entry.id == _id,
        );
        expect(await owner.install(entry), isTrue);
        expect(await installedVersion(), '1.0.0');
        expect(owner.sourcePluginById(_id)!.enabled, isFalse);
        final stored = jsonDecode(
          await core.request('get_setting', {'key': 'plugins.updates'})
              as String,
        ) as Map;
        expect((stored['origins'] as Map)[_id], _a);
        cases.add(
          'explicit_install_real_wasm_disabled_by_default_and_publisher_pinned',
        );

        await workspace.createInstance(
          _id,
          name: 'Saved instance',
          contentName: 'Saved content',
        );
        final instanceId = sources.instances
            .singleWhere((i) => i.pluginId == _id)
            .id;
        // Local-folder instances do not create a feed content automatically.
        // Add an explicit empty-schema record to verify native content migration
        // and tombstones without making a remote discovery request.
        await sources.save('save_content', {
          'instance_id': instanceId,
          'id': null,
          'name': 'Saved content',
          'enabled': true,
          'config': <String, Object?>{},
        });
        await workspace.setPluginEnabled(_id, true);
        final folder = await Directory('${root.path}/source images').create();
        final seed = File('test/fixtures/images/alpine-stillness.png');
        expect(await seed.exists(), isTrue);
        await seed.copy('${folder.path}/retained.png');
        await sources.exclusive(
          () => sources.request('add_folder', {
            'instance_id': instanceId,
            'path': folder.path,
          }),
        );
        await sources.load();
        final snapshot = await core.request('snapshot') as Map;
        final assetId = ((snapshot['assets'] as List).single as Map)['id'];
        await core.request('set_favorite', {
          'asset_id': assetId,
          'favorite': true,
        });
        final draft = workspace.instanceDraft(instanceId)
          ..setName('Unsaved edited name');
        final savedInstance = jsonEncode(await instances());
        final savedContents =
            ((await instances() as List).cast<Map>().singleWhere(
                  (i) => i['instance']['id'] == instanceId,
                )['contents']
                as List);
        cases.add('real_folder_membership_image_and_favorite_created');

        // Download admission closes while maintenance drains; staged bytes cannot
        // replace the native package after the controller has been suspended.
        versionA = '1.1.0';
        downloadStarted = Completer<void>();
        releaseDownload = Completer<void>();
        final checking = owner.checkUpdates(force: true);
        await downloadStarted.future;
        final pluginDrain = owner.suspend();
        final sourceDrain = workspace.suspend();
        expect(owner.accepting, isFalse);
        expect(draft.accepting, isFalse);
        releaseDownload.complete();
        await Future.wait([checking, pluginDrain, sourceDrain]);
        releaseDownload = null;
        expect(await installedVersion(), '1.0.0');
        expect(
          owner.updates.issues.join('\n'),
          contains('Plugin updates are paused'),
        );
        await noTemporaryPackages();
        cases.add(
          'maintenance_drains_download_and_rejects_not_yet_admitted_install',
        );
        workspace.resume();
        owner.resume();
        expect(await owner.checkUpdates(force: true), isTrue);
        expect(owner.updates.issues, isEmpty);
        expect(await installedVersion(), '1.1.0');
        expect(draft.name, 'Unsaved edited name');
        expect(draft.dirty, isTrue);
        final updatedInstances = (await instances() as List).cast<Map>();
        final updated = updatedInstances.singleWhere(
          (i) => i['instance']['id'] == instanceId,
        );
        expect(updated['instance']['plugin_version'], '1.1.0');
        expect(updated['instance']['name'], 'Saved instance');
        expect(updated['contents'], savedContents);
        expect((updated['folders'] as List).length, 1);
        cases.add(
          'resume_compatible_update_preserves_instance_content_folder_and_dirty_draft',
        );

        // A higher-priority channel must not take over the already pinned one.
        await owner.updates.configure(channels: [_b, _a]);
        requests.clear();
        await owner.checkUpdates(force: true);
        expect(owner.updates.issues, isEmpty);
        expect(
          requests.where(
            (r) => r.startsWith('https://publisher-b.example.invalid/$_id/'),
          ),
          isEmpty,
        );
        expect(await installedVersion(), '1.1.0');
        cases.add('reordered_channels_cannot_replace_pinned_publisher');

        final installedModule = File('${paths.data}/plugins/$_id/plugin.wasm');
        final moduleHash = await _hash(installedModule);
        final stableInstances = jsonEncode(await instances());
        Future<void> rejected(String name, String expected) async {
          await owner.checkUpdates(force: true);
          expect(owner.updates.issues.join('\n'), contains(expected));
          expect(await installedVersion(), '1.1.0');
          expect(await _hash(installedModule), moduleHash);
          expect(jsonEncode(await instances()), stableInstances);
          expect(draft.name, 'Unsaved edited name');
          await noTemporaryPackages();
          cases.add(name);
        }

        versionA = '1.2.0';
        corrupt = true;
        await rejected(
          'corrupt_channel_bytes_rejected_without_package_or_data_change',
          'Package checksum mismatch',
        );
        corrupt = false;
        await rejected(
          'additional_host_permission_rejected_and_native_package_rolled_back',
          'additional access',
        );
        versionA = '1.3.0';
        await rejected(
          'changed_publisher_rejected_and_native_package_rolled_back',
          'publisher or license changed',
        );
        versionA = '1.4.0';
        await rejected(
          'unsupported_schema_migration_restores_native_package_and_instance_data',
          'configuration',
        );

        await expectLater(
          core.request('sources', {
            'command': 'update_plugin',
            'package': '${fixtures.path}/1.1.0',
            'id': _id,
            'previous_version': '1.0.0',
            'version': '1.1.0',
          }),
          throwsA(isA<CoreBridgeRequestException>()),
        );
        expect(await _hash(installedModule), moduleHash);
        expect(jsonEncode(await instances()), stableInstances);
        cases.add(
          'stale_previous_version_rejected_without_replacing_installed_package',
        );

        // An install already admitted to the actual native bridge must finish
        // hydrating the source catalog even if maintenance closes public ingress.
        final installing = owner.installLocal('${fixtures.path}/1.1.0');
        final acceptedDrain = owner.suspend();
        final acceptedSources = workspace.suspend();
        expect(await installing, isTrue);
        await Future.wait([acceptedDrain, acceptedSources]);
        expect(owner.sourcePluginById(_id)!.version, '1.1.0');
        expect(
          sources.instances.singleWhere((i) => i.id == instanceId).name,
          'Saved instance',
        );
        expect(draft.name, 'Unsaved edited name');
        expect(await owner.installLocal('${fixtures.path}/1.0.0'), isFalse);
        await noTemporaryPackages();
        cases.add(
          'admitted_native_install_hydrates_during_drain_and_new_installs_are_closed',
        );
        workspace.resume();
        owner.resume();

        final entered = Completer<void>(), release = Completer<void>();
        final sourceWork = sources.exclusive(() async {
          entered.complete();
          await release.future;
          return sources.request('add_folder', {
            'instance_id': instanceId,
            'path': folder.path,
          });
        });
        await entered.future;
        var disabled = false;
        final disabling = workspace
            .setPluginEnabled(_id, false)
            .then((_) => disabled = true);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(disabled, isFalse);
        release.complete();
        await Future.wait([sourceWork, disabling]);
        final retained = sources.instances.singleWhere(
          (i) => i.id == instanceId,
        );
        expect(retained.enabled, isTrue);
        expect(retained.pluginEnabled, isFalse);
        expect(retained.effectiveEnabled, isFalse);
        expect(draft.name, 'Unsaved edited name');
        await expectLater(
          sources.request('add_folder', {
            'instance_id': instanceId,
            'path': folder.path,
          }),
          throwsA(isA<CoreBridgeRequestException>()),
        );
        final afterDisable = await core.request('snapshot') as Map;
        expect((afterDisable['assets'] as List).length, 1);
        expect(
          ((afterDisable['favorites'] as List).single as Map)['asset_id'],
          assetId,
        );
        cases.add(
          'master_disable_waits_for_source_work_keeps_saved_preferences_cached_asset_and_favorite',
        );

        await workspace.setPluginEnabled(_id, true);
        await workspace.saveDraft(draft);
        expect(draft.dirty, isFalse);
        expect(
          sources.instances.singleWhere((i) => i.id == instanceId).name,
          'Unsaved edited name',
        );
        await workspace.setPluginEnabled(_id, false);
        final reopened = NativeCoreBridge.discover(
          paths: paths,
          libraryPath: library.path,
        );
        final reopenedInstances = (await reopened.request('sources', {
          'command': 'list_instances',
        }) as List).cast<Map>();
        final reopenedInstance = reopenedInstances.singleWhere(
          (i) => i['instance']['id'] == instanceId,
        );
        expect(reopenedInstance['instance']['name'], 'Unsaved edited name');
        expect(reopenedInstance['pluginEnabled'], isFalse);
        await reopened.closeUnusedProfileLease();
        cases.add(
          'reenable_save_draft_and_native_reopen_preserve_committed_values_and_disabled_state',
        );
        expect(savedInstance, contains('Saved instance'));
        final contentId = sources.instances
            .singleWhere((i) => i.id == instanceId)
            .contents
            .single
            .id;
        await workspace.removeContent(instanceId, contentId);
        expect(
          sources.instances.singleWhere((i) => i.id == instanceId).contents,
          isEmpty,
        );
        await expectLater(
          core.request('sources', {
            'command': 'save_content',
            'instance_id': instanceId,
            'id': contentId,
            'name': 'Stale removed content',
            'enabled': true,
            'config': <String, Object?>{},
          }),
          throwsA(isA<CoreBridgeRequestException>()),
        );
        cases.add(
          'remove_content_persists_and_stale_editor_cannot_resurrect_it',
        );
        await workspace.removeInstance(instanceId);
        expect(sources.instances.where((i) => i.id == instanceId), isEmpty);
        expect(
          (await instances() as List).cast<Map>().where(
            (i) => i['instance']['id'] == instanceId,
          ),
          isEmpty,
        );
        final afterRemove = await core.request('snapshot') as Map;
        expect((afterRemove['assets'] as List).length, 1);
        expect(
          ((afterRemove['favorites'] as List).single as Map)['asset_id'],
          assetId,
        );
        expect(await installedModule.exists(), isTrue);
        await expectLater(
          core.request('sources', {
            'command': 'save_instance',
            'id': instanceId,
            'name': 'Stale removed instance',
            'enabled': true,
            'use_proxy': false,
            'config': <String, Object?>{},
          }),
          throwsA(isA<CoreBridgeRequestException>()),
        );
        cases.add(
          'remove_instance_preserves_library_favorite_and_package_and_rejects_stale_save',
        );
        report['passed'] = true;
        report['final_installed_version'] = await installedVersion();
        report['final_module_sha256'] = await _hash(installedModule);
      } finally {
        if (releaseDownload != null && !releaseDownload.isCompleted)
          releaseDownload.complete();
        await Future.wait([
          owner.suspend(),
          workspace.suspend(),
          ui.suspend(),
          processing.suspend(),
          policy.suspend(),
          translation.suspend(),
        ]);
        owner.dispose();
        workspace.dispose();
        ui.dispose();
        processing.enhancements.dispose();
        policy.dispose();
        translation.dispose();
        await core.closeUnusedProfileLease();
        report['observed_errors'] = errors;
        await reportFile.writeAsString(
          const JsonEncoder.withIndent('  ').convert(report),
        );
      }
    },
    skip: env['STILL_PLUGIN_LIFECYCLE'] != '1',
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
