// Opt-in real codecs, file notifications, SQLite and separate-process reopen.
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
  test(
    'platform filenames preserve native identities and independent edits',
    () async {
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
      final store = LocalLibraryRepository(paths: paths, core: core);
      final metadata = LibraryMetadataService(core);
      final controller = LibraryWorkspaceController(
        core: core,
        localStore: store,
        libraryItemsPath: paths.libraryItems,
        metadata: metadata,
        contentPolicy: ContentPolicyController(core),
      );
      final a = solidPng(220, 40, 10),
          b = solidPng(25, 40, 230),
          c = solidPng(45, 180, 70);
      final aHash = sha256.convert(a).toString(),
          bHash = sha256.convert(b).toString(),
          cHash = sha256.convert(c).toString();
      final aId = localAssetId(aHash),
          bId = localAssetId(bHash),
          cId = localAssetId(cHash);
      final firstName = Platform.isWindows ? 'a-b.png' : r'a\b.png';
      final renamedName = Platform.isWindows ? 'c-d.png' : r'c\d.png';
      final first = File('${paths.libraryItems}/$firstName');
      final plain = File('${paths.libraryItems}/b.png');
      final renamed = File('${paths.libraryItems}/$renamedName');
      final cases = <String>[];
      final report = <String, Object?>{
        'passed': false,
        'platform': Platform.operatingSystem,
        'literal_backslash_tested': !Platform.isWindows,
        'gui_exercised': false,
        'cases': cases,
        'native_library_sha256': sha256
            .convert(await library.readAsBytes())
            .toString(),
      };
      try {
        if (!reopening) {
          await first.writeAsBytes(a, flush: true);
          await plain.writeAsBytes(b, flush: true);
          for (final file in [first, plain]) {
            await file.setLastModified(DateTime.utc(2026));
          }
        }
        await controller.initialize();
        await controller.pending;
        expect(controller.assets, hasLength(2));
        expect(controller.asset(aId)!.contentHash, aHash);
        expect(controller.asset(bId)!.contentHash, bHash);
        cases.add(
          reopening
              ? 'separate_process_reopen_keeps_both_identities'
              : 'cold_start_and_watch_attach_keep_both_identities',
        );
        if (!reopening) {
          await controller.setFavorite(aId, true);
          final doc = await metadata.read(controller.asset(aId)!);
          await metadata.save(
            controller.asset(aId)!,
            expectedRevision: doc.revision,
            patch: {LibraryMetadataField.title: 'Independent original edit'},
          );
          final originalThumb = await File(
            controller.asset(aId)!.thumbnailPath!,
          ).readAsBytes();
          final plainThumb = await File(controller.asset(bId)!.thumbnailPath!)
              .readAsBytes();
          for (var i = 0; i < 3; i++) {
            await controller.refreshLocal();
            expect(controller.assets, hasLength(2));
          }
          expect(controller.asset(aId)!.favorite, isTrue);
          expect(controller.asset(bId)!.favorite, isFalse);
          cases.add('continuous_cached_refresh_keeps_independent_edits');
          final stamp = await first.lastModified();
          await first.writeAsBytes(c, flush: true);
          await first.setLastModified(stamp);
          await _until(
            () =>
                controller.asset(cId) != null && controller.asset(aId) == null,
          );
          expect(controller.asset(bId)!.contentHash, bHash);
          expect(
            await File(controller.asset(bId)!.thumbnailPath!).readAsBytes(),
            plainThumb,
          );
          expect(
            await File(controller.asset(cId)!.thumbnailPath!).readAsBytes(),
            isNot(originalThumb),
          );
          expect(controller.asset(cId)!.favorite, isFalse);
          cases.add('same_stat_notification_updates_only_the_changed_filename');
          await first.writeAsBytes(a, flush: true);
          await first.setLastModified(stamp);
          await _until(
            () =>
                controller.asset(aId) != null && controller.asset(cId) == null,
          );
          expect(controller.asset(aId)!.favorite, isTrue);
          expect(controller.asset(aId)!.title, 'Independent original edit');
          cases.add('restoring_original_bytes_recovers_only_its_own_edits');
          await first.rename(renamed.path);
          await _until(
            () =>
                localPathKey(controller.asset(aId)?.assetPath ?? '') ==
                localPathKey(renamed.absolute.path),
          );
          await controller.pending;
          expect(controller.asset(aId)!.favorite, isTrue);
          expect(controller.asset(aId)!.title, 'Independent original edit');
          cases.add('rename_preserves_identity_and_edits');
          await controller.suspend();
          await controller.resume();
          await controller.pending;
          expect(controller.assets, hasLength(2));
          cases.add('resume_rehash_keeps_both_filenames');
        } else {
          expect(controller.asset(aId)!.favorite, isTrue);
          expect(controller.asset(aId)!.title, 'Independent original edit');
          expect(controller.asset(bId)!.favorite, isFalse);
          cases.add('separate_process_restores_independent_metadata');
        }
        final assets = {for (final asset in controller.assets) asset.id: asset};
        expect(
          localPathKey(assets[aId]!.assetPath),
          localPathKey(renamed.absolute.path),
        );
        expect(
          localPathKey(assets[bId]!.assetPath),
          localPathKey(plain.absolute.path),
        );
        expect(assets[aId]!.palette, isNot(assets[bId]!.palette));
        final catalog = jsonDecode(
          await File(paths.libraryCatalogFile).readAsString(),
        ) as Map;
        expect(
          (catalog['items'] as Map).keys,
          unorderedEquals([renamedName, 'b.png']),
        );
        report['expected_assets'] = [
          for (final asset in assets.values)
            {
              'id': asset.id,
              'hash': asset.contentHash,
              'path': asset.assetPath,
              'favorite': asset.favorite,
              'title': asset.title,
              'thumbnail': asset.thumbnailPath,
            },
        ];
        cases.add(
          'catalog_palette_thumbnail_and_native_paths_remain_independent',
        );
        report['passed'] = true;
      } finally {
        await controller.suspend();
        controller.dispose();
        await core.closeUnusedProfileLease();
        await output.writeAsString(
          const JsonEncoder.withIndent('  ').convert(report),
        );
      }
    },
    skip: env['STILL_LIBRARY_NATIVE'] != '1',
  );
}
