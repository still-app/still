import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_service.dart';

import 'library_presentation_ports.dart';
import 'library_workspace_fixture.dart' show WorkspaceStore;

class LibraryPresentationFixture {
  LibraryPresentationFixture._(this.controller, this.actions, this.preview);
  final LibraryWorkspaceController controller;
  final LibraryTestActions actions;
  final LibraryTestPreview preview;

  static Future<LibraryPresentationFixture> create({
    required CoreBridge core,
    required List<WallpaperAsset> assets,
  }) async {
    final root = await Directory.systemTemp.createTemp('still-library-view-');
    final store = WorkspaceStore()..assets = assets;
    final controller = LibraryWorkspaceController(
      core: core,
      localStore: store,
      libraryItemsPath: root.path,
      metadata: LibraryMetadataService(core),
      contentPolicy: ContentPolicyController(core),
      initialAssets: assets,
      sourceCatalog: assets.map((asset) => asset.source).toSet(),
    );
    final actions = LibraryTestActions();
    final preview = LibraryTestPreview();
    addTearDown(() async {
      controller.dispose();
      actions.dispose();
      preview.dispose();
      await store.changes.close();
      await root.delete(recursive: true);
    });
    await controller.initialize();
    return LibraryPresentationFixture._(controller, actions, preview);
  }
}
