// Opt-in actual SQLite, image codecs and workspace lifecycle; no GUI or network.
@Tags(['manual'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/models/asset_identity.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';

import '../support/solid_png.dart';

Future<void> _until(bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 12));
  while (!ready() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
  expect(ready(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  test('same-stat replacement while suspended and while process is stopped', () async {
    final root = Directory(env['STILL_LIBRARY_NATIVE_ROOT']!).absolute;
    await root.create(recursive: true);
    final reopening = env['STILL_LIBRARY_REOPEN'] == '1';
    final output = File(
      '${root.path}/${reopening ? 'reopen-report' : 'report'}.json',
    );
    expect(await output.exists(), isFalse);
    final paths = PortablePaths.discover(root: '${root.path}/profile');
    await paths.ensureLayout();
    final library = File(env['STILL_TEST_CORE_LIBRARY']!).absolute;
    final core = NativeCoreBridge.discover(
      paths: paths,
      libraryPath: library.path,
    );
    final metadata = LibraryMetadataService(core);
    final controller = LibraryWorkspaceController(
      core: core,
      localStore: LocalLibraryRepository(paths: paths, core: core),
      libraryItemsPath: paths.libraryItems,
      metadata: metadata,
      contentPolicy: ContentPolicyController(core),
    );
    final a = solidPng(220, 40, 10), b = solidPng(25, 40, 230);
    final aHash = sha256.convert(a).toString(),
        bHash = sha256.convert(b).toString();
    final aId = localAssetId(aHash), bId = localAssetId(bHash);
    final image = File('${paths.libraryItems}/unchanged-stat.png');
    final cases = <String>[];
    final report = <String, Object?>{
      'platform': Platform.operatingSystem,
      'passed': false,
      'cases': cases,
      'native_library_sha256': sha256
          .convert(await library.readAsBytes())
          .toString(),
      'gui_exercised': false,
      'network_exercised': false,
    };
    try {
      if (!reopening) await image.writeAsBytes(a, flush: true);
      await controller.initialize();
      await controller.pending;
      if (reopening) {
        final offline = jsonDecode(
          await File('${root.path}/offline-write-report.json').readAsString(),
        ) as Map;
        expect(offline['passed'], isTrue);
        expect(controller.assets, hasLength(1));
        expect(controller.asset(aId), isNotNull);
        expect(controller.asset(bId), isNull);
        expect(controller.asset(aId)!.contentHash, aHash);
        expect(controller.asset(aId)!.favorite, isTrue);
        expect(controller.asset(aId)!.title, 'Original edit survives');
        cases.add(
          'cold_start_rehashes_same_stat_offline_replacement_and_recovers_original_edits',
        );
      } else {
        expect(controller.asset(aId), isNotNull);
        await controller.setFavorite(aId, true);
        final doc = await metadata.read(controller.asset(aId)!);
        await metadata.save(
          controller.asset(aId)!,
          expectedRevision: doc.revision,
          patch: {LibraryMetadataField.title: 'Original edit survives'},
        );
        final stamp = await image.lastModified();
        final oldThumbnail = await File(controller.asset(aId)!.thumbnailPath!)
            .readAsBytes();
        await controller.suspend();
        await image.writeAsBytes(b, flush: true);
        await image.setLastModified(stamp);
        expect(await image.length(), a.length);
        await controller.resume();
        await controller.pending;
        expect(controller.asset(bId), isNotNull);
        expect(controller.asset(aId), isNull);
        expect(controller.asset(bId)!.contentHash, bHash);
        expect(controller.asset(bId)!.favorite, isFalse);
        expect(controller.asset(bId)!.title, isNot('Original edit survives'));
        expect(
          await File(controller.asset(bId)!.thumbnailPath!).readAsBytes(),
          isNot(oldThumbnail),
        );
        cases.add(
          'resume_revalidates_same_stat_replacement_without_file_notifications',
        );
        await Directory(paths.libraryItems).rename('${root.path}/parked-items');
        await Directory(paths.libraryItems).create();
        await image.writeAsBytes(b, flush: true);
        await image.setLastModified(stamp);
        final extraBytes = solidPng(80, 100, 120);
        final extraId = localAssetId(sha256.convert(extraBytes).toString());
        final extra = File('${paths.libraryItems}/after-root-replacement.png');
        await extra.writeAsBytes(extraBytes, flush: true);
        await _until(() => controller.asset(extraId) != null);
        await _until(
          () => controller.view.watchHealth == LibraryWatchHealth.watching,
        );
        await controller.pending;
        expect(controller.view.watchHealth, LibraryWatchHealth.watching);
        cases.add('replaced_watch_root_is_rescanned_and_reconnected');
        await extra.delete();
        await _until(() => controller.asset(extraId) == null);
        cases.add(
          'reconnected_watch_follows_new_root_instead_of_the_renamed_inode',
        );
        await controller.suspend();
        // The external writer runs only after this test process has exited.
        await File('${root.path}/offline-original.png')
            .writeAsBytes(a, flush: true);
        report['offline_base_hash'] = bHash;
        report['offline_replacement_hash'] = aHash;
      }
      report['passed'] = true;
    } finally {
      await controller.suspend();
      controller.dispose();
      await core.closeUnusedProfileLease();
      await output.writeAsString(
        const JsonEncoder.withIndent('  ').convert(report),
      );
    }
  }, skip: env['STILL_LIBRARY_NATIVE'] != '1');
}
