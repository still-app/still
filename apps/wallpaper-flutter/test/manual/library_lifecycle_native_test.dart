// Opt-in: real directory notifications, image codecs, workspace owner and native
// SQLite bridge. No GUI, network source, desktop apply or mock store is used.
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
import 'package:still_desktop/services/core_library.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';

import '../support/solid_png.dart';

Future<void> _until(String label, bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 12));
  while (!ready() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
  expect(ready(), isTrue, reason: label);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  if (env['STILL_LIBRARY_REOPEN'] == '1') {
    test(
      'separate process restores native library identities and edits',
      () async {
        final root = Directory(env['STILL_LIBRARY_NATIVE_ROOT']!).absolute;
        final original = jsonDecode(
          await File('${root.path}/report.json').readAsString(),
        ) as Map;
        expect(original['passed'], isTrue);
        final output = File('${root.path}/reopen-report.json');
        expect(await output.exists(), isFalse);
        final paths = PortablePaths.discover(root: '${root.path}/profile');
        final library = File(env['STILL_TEST_CORE_LIBRARY']!).absolute;
        final core = NativeCoreBridge.discover(
          paths: paths,
          libraryPath: library.path,
        );
        final controller = LibraryWorkspaceController(
          core: core,
          localStore: LocalLibraryRepository(paths: paths, core: core),
          libraryItemsPath: paths.libraryItems,
          metadata: LibraryMetadataService(core),
          contentPolicy: ContentPolicyController(core),
        );
        var passed = false;
        try {
          await controller.initialize();
          final expected = original['expected_assets'] as List;
          expect(controller.assets, hasLength(expected.length));
          for (final raw in expected) {
            final asset = controller.asset(raw['id'] as String);
            expect(asset, isNotNull);
            expect(asset!.contentHash, raw['hash']);
            expect(asset.favorite, raw['favorite']);
            expect(asset.title, raw['title']);
            expect(await File(asset.thumbnailPath!).exists(), isTrue);
          }
          expect(controller.view.watchHealth, LibraryWatchHealth.watching);
          passed = true;
        } finally {
          await controller.suspend();
          controller.dispose();
          await core.closeUnusedProfileLease();
          await output.writeAsString(
            const JsonEncoder.withIndent('  ').convert({
              'passed': passed,
              'platform': Platform.operatingSystem,
              'native_library_sha256': sha256
                  .convert(await library.readAsBytes())
                  .toString(),
              'separate_flutter_test_invocation': true,
              'gui_exercised': false,
            }),
          );
        }
      },
      skip: env['STILL_LIBRARY_NATIVE'] != '1',
    );
    return;
  }
  test('real library watch, file lifecycle, metadata and suspend/resume', () async {
    final root = Directory(env['STILL_LIBRARY_NATIVE_ROOT']!).absolute;
    await root.create(recursive: true);
    final output = File('${root.path}/report.json');
    expect(await output.exists(), isFalse);
    final paths = PortablePaths.discover(root: '${root.path}/profile');
    await paths.ensureLayout();
    final library = File(env['STILL_TEST_CORE_LIBRARY']!).absolute;
    final core = NativeCoreBridge.discover(
      paths: paths,
      libraryPath: library.path,
    );
    final metadata = LibraryMetadataService(core);
    final repository = LocalLibraryRepository(paths: paths, core: core);
    final controller = LibraryWorkspaceController(
      core: core,
      localStore: repository,
      libraryItemsPath: paths.libraryItems,
      metadata: metadata,
      contentPolicy: ContentPolicyController(core),
    );
    final cases = <String>[];
    var changes = 0;
    controller.addListener(() => changes++);
    final report = <String, Object?>{
      'platform': Platform.operatingSystem,
      'cases': cases,
      'passed': false,
      'native_library_sha256': sha256
          .convert(await library.readAsBytes())
          .toString(),
      'native_core_real_workspace_real_file_notifications': true,
      'gui_exercised': false,
      'network_exercised': false,
    };
    try {
      await controller.initialize();
      expect(controller.assets, isEmpty);
      expect(controller.view.watchHealth, LibraryWatchHealth.watching);
      cases.add('native_empty_startup_and_real_watch_connection');
      final bytesA = solidPng(220, 40, 10);
      final bytesB = solidPng(10, 190, 60);
      final bytesC = solidPng(25, 40, 230);
      expect(bytesA.length, bytesB.length);
      expect(bytesA.length, bytesC.length);
      final aId = localAssetId(sha256.convert(bytesA).toString());
      final bId = localAssetId(sha256.convert(bytesB).toString());
      final cId = localAssetId(sha256.convert(bytesC).toString());
      var a = File('${paths.libraryItems}/初始 image.png');
      await a.writeAsBytes(bytesA, flush: true);
      await _until(
        'external file is discovered without manual refresh',
        () => controller.asset(aId) != null,
      );
      expect(controller.assets, hasLength(1));
      cases.add(
        'external_unicode_path_add_is_discovered_without_explicit_refresh',
      );
      expect(await controller.setFavorite(aId, true), isTrue);
      final doc = await metadata.read(controller.asset(aId)!);
      await metadata.save(
        controller.asset(aId)!,
        expectedRevision: doc.revision,
        patch: {
          LibraryMetadataField.title: 'Saved reading',
          LibraryMetadataField.description: 'An independently persisted note.',
        },
      );
      expect(controller.asset(aId)!.title, 'Saved reading');
      cases.add('real_native_favorite_and_metadata_override_project_to_owner');
      a = await a.rename('${paths.libraryItems}/改名 landscape.png');
      await _until(
        'rename changes the path without changing content identity',
        () =>
            localPathKey(controller.asset(aId)?.assetPath ?? '') ==
            localPathKey(a.path),
      );
      expect(controller.asset(aId)!.favorite, isTrue);
      expect(controller.asset(aId)!.title, 'Saved reading');
      cases.add('rename_preserves_content_identity_favorite_and_metadata');
      final copy = await a.copy('${paths.libraryItems}/duplicate.png');
      await Future<void>.delayed(const Duration(milliseconds: 650));
      await controller.pending;
      expect(controller.assets, hasLength(1));
      cases.add('external_duplicate_file_does_not_duplicate_the_visible_asset');
      final temporary = File('${paths.libraryItems}/ready.png.importing');
      await temporary.writeAsBytes(bytesB, flush: true);
      final invalid = File('${paths.libraryItems}/invalid.png');
      await invalid.writeAsString('incomplete image');
      await File('${paths.libraryItems}/notes.txt')
          .writeAsString('not a wallpaper');
      await Future<void>.delayed(const Duration(milliseconds: 650));
      await controller.pending;
      expect(controller.asset(bId), isNull);
      expect(await invalid.exists(), isTrue);
      expect(controller.view.scanReport!.unreadable, 1);
      cases.add(
        'partial_import_and_nonimage_ignored_invalid_image_retained_and_reported',
      );
      final b = await temporary.rename('${paths.libraryItems}/ready.png');
      await _until(
        'atomic completion is picked up',
        () => controller.asset(bId) != null,
      );
      expect(controller.assets, hasLength(2));
      cases.add('atomic_rename_to_supported_extension_is_published');
      expect(await controller.setFavorite(bId, true), isTrue);
      final greenDocument = await metadata.read(controller.asset(bId)!);
      await metadata.save(
        controller.asset(bId)!,
        expectedRevision: greenDocument.revision,
        patch: {LibraryMetadataField.title: 'Green original notes'},
      );
      cases.add(
        'second_content_has_independent_persisted_favorite_and_metadata',
      );
      final parked = Directory('${root.path}/parked')..createSync();
      await a.rename('${parked.path}/one.png');
      await copy.rename('${parked.path}/two.png');
      await _until(
        'missing originals disappear from visible projection',
        () => controller.asset(aId) == null,
      );
      final snapshot = await core.request('snapshot') as Map;
      expect(
        (snapshot['favorites'] as List).any(
          (f) => (f as Map)['asset_id'] == aId,
        ),
        isTrue,
      );
      expect(
        metadata.document(aId)!.overrides[LibraryMetadataField.title],
        'Saved reading',
      );
      cases.add(
        'moving_all_copies_out_hides_asset_without_deleting_native_favorite_or_metadata',
      );
      a = await File('${parked.path}/one.png')
          .rename('${paths.libraryItems}/restored.png');
      await _until(
        'restored content reappears',
        () => controller.asset(aId) != null,
      );
      expect(controller.asset(aId)!.favorite, isTrue);
      expect(controller.asset(aId)!.title, 'Saved reading');
      cases.add('restoring_same_content_recovers_favorite_and_metadata');
      // Same byte count but a normal new mtime: the visible identity and source
      // hash must agree with the replacement, without borrowing old edits.
      await b.writeAsBytes(bytesC, flush: true);
      await b.setLastModified(DateTime.now().add(const Duration(seconds: 3)));
      await _until(
        'changed bytes get the new content identity',
        () => controller.asset(cId) != null,
      );
      expect(controller.asset(bId), isNull);
      expect(controller.asset(cId)!.favorite, isFalse);
      expect(controller.asset(cId)!.title, isNot('Green original notes'));
      expect(
        controller.asset(cId)!.contentHash,
        sha256.convert(bytesC).toString(),
      );
      cases.add(
        'replacement_bytes_change_visible_identity_and_authoritative_hash',
      );
      final before = controller.asset(cId)!;
      final stamp = await b.lastModified();
      final thumbnailBefore = await File(before.thumbnailPath!).readAsBytes();
      await b.writeAsBytes(bytesB, flush: true);
      await b.setLastModified(stamp);
      await _until(
        'same-stat replacement still changes identity after real watch event',
        () => controller.asset(bId) != null,
      );
      expect(controller.asset(cId), isNull);
      expect(controller.asset(bId)!.favorite, isTrue);
      expect(controller.asset(bId)!.title, 'Green original notes');
      expect(
        controller.asset(bId)!.contentHash,
        sha256.convert(bytesB).toString(),
      );
      expect(
        await File(controller.asset(bId)!.thumbnailPath!).readAsBytes(),
        isNot(thumbnailBefore),
      );
      cases.add(
        'same_size_same_mtime_replacement_invalidates_identity_palette_and_thumbnail',
      );
      final duplicateReplacement = File('${paths.libraryItems}/zz-overlap.png');
      await duplicateReplacement.writeAsBytes(bytesC, flush: true);
      await _until(
        'third content is added',
        () => controller.asset(cId) != null,
      );
      final duplicateStamp = await duplicateReplacement.lastModified();
      await duplicateReplacement.writeAsBytes(bytesB, flush: true);
      await duplicateReplacement.setLastModified(duplicateStamp);
      await _until(
        'same-stat replacement by already present content retires old identity',
        () => controller.asset(cId) == null && controller.assets.length == 2,
      );
      expect(controller.asset(bId)!.favorite, isTrue);
      expect(controller.asset(bId)!.title, 'Green original notes');
      cases.add(
        'same_stat_replacement_with_existing_content_deduplicates_native_and_local_identity',
      );
      final saved = controller.savedState;
      await controller.suspend();
      expect(controller.view.watchHealth, LibraryWatchHealth.suspended);
      final addedWhilePaused = File('${paths.libraryItems}/paused.png');
      await addedWhilePaused.writeAsBytes(solidPng(80, 100, 120), flush: true);
      final pausedId = localAssetId(
        sha256.convert(await addedWhilePaused.readAsBytes()).toString(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(controller.asset(pausedId), isNull);
      await controller.resume();
      expect(controller.asset(pausedId), isNotNull);
      expect(controller.asset(aId)!.favorite, isTrue);
      cases.add(
        'suspend_stops_projection_and_resume_rescans_changes_before_reopening_watch',
      );
      report['saved_favorites'] = saved.favoriteIds.toList();
      report['expected_assets'] = [
        for (final asset in controller.assets)
          {
            'id': asset.id,
            'hash': asset.contentHash,
            'favorite': asset.favorite,
            'title': asset.title,
          },
      ];
      report['passed'] = true;
    } finally {
      await controller.suspend();
      controller.dispose();
      await core.closeUnusedProfileLease();
      report['owner_changes'] = changes;
      report['last_error'] = controller.view.error;
      await output.writeAsString(
        const JsonEncoder.withIndent('  ').convert(report),
      );
    }
  }, skip: env['STILL_LIBRARY_NATIVE'] != '1');
}
