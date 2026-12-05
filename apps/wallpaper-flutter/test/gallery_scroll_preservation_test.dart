import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/features/library_workspace/views/aspect_masonry_layout.dart';
import 'package:still_desktop/features/library_workspace/views/library_workspace_page.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';

import 'support/library_presentation_ports.dart';
import 'support/library_workspace_fixture.dart';

final List<int> _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

List<Map<String, Object?>> _buildCoreRecords({
  required Directory imageDir,
  required int count,
  int startIndex = 0,
  String prefix = 'item',
}) {
  const aspects = <(int, int)>[
    (1920, 1080),
    (1080, 1350),
    (2560, 1440),
    (1200, 900),
    (1600, 1200),
  ];
  final result = <Map<String, Object?>>[];
  for (var i = 0; i < count; i++) {
    final idx = startIndex + i;
    final id = '00000000-0000-4000-8000-${idx.toString().padLeft(12, '0')}';
    final file = File(
      '${imageDir.path}${Platform.pathSeparator}$prefix-$idx.png',
    );
    if (!file.existsSync()) {
      file.writeAsBytesSync(_onePixelPng, flush: false);
    }
    final (w, h) = aspects[idx % aspects.length];
    result.add({
      'id': id,
      'local_path': file.path,
      'source_plugin_id': 'source.example',
      'source_item_id': '$prefix-$idx',
      'title': 'Wallpaper $prefix-$idx',
      'width': w,
      'height': h,
      'metadata': {'source_instance_id': 'inst-example'},
    });
  }
  return result;
}

List<WallpaperAsset> _buildLocalAssets({
  required Directory imageDir,
  required int count,
  int startIndex = 0,
  String prefix = 'local',
}) {
  const aspects = <(int, int, double)>[
    (1920, 1080, 1.77),
    (1080, 1350, 0.8),
    (2560, 1440, 1.77),
    (1200, 900, 1.33),
  ];
  final result = <WallpaperAsset>[];
  for (var i = 0; i < count; i++) {
    final idx = startIndex + i;
    final id = '11111111-1111-4000-8000-${idx.toString().padLeft(12, '0')}';
    final file = File(
      '${imageDir.path}${Platform.pathSeparator}$prefix-$idx.png',
    );
    if (!file.existsSync()) {
      file.writeAsBytesSync(_onePixelPng, flush: false);
    }
    final (w, h, ratio) = aspects[idx % aspects.length];
    result.add(
      WallpaperAsset(
        id: id,
        title: 'Local $prefix-$idx',
        assetPath: file.path,
        sourceUri: file.uri.toString(),
        source: WallpaperSource.local,
        sourceDetail: 'localLibrary',
        width: w,
        height: h,
        fileSize: '1 KB',
        author: '',
        license: '',
        palette: const [],
        thumbnailPath: file.path,
        tileAspectRatio: ratio,
      ),
    );
  }
  return result;
}

Widget _wrapLibrary({
  required LibraryWorkspaceController controller,
  required LibraryTestActions actions,
  required LibraryTestPreview preview,
  Key? pageKey,
}) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: const [
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: LibraryWorkspacePage(
        key: pageKey,
        controller: controller,
        actions: actions,
        preview: preview,
      ),
    ),
  );
}

Finder _masonryScrollableFinder() => find.descendant(
  of: find.byType(CustomScrollView),
  matching: find.byType(Scrollable),
);

Directory _createTempImageDir(String prefix) {
  final dir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Async Image.file decode may briefly retain a handle on Windows.
    }
  });
  return dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SliverAspectMasonryGridLayout', () {
    test('computes deterministic column packing, bounds, and spacing', () {
      final layout = SliverAspectMasonryGridLayout(
        crossAxisCount: 2,
        crossAxisExtent: 200,
        aspectRatios: const [1.0, 2.0, 1.0, 1.0],
        reverseCrossAxis: false,
        mainAxisSpacing: 10,
        crossAxisSpacing: 20,
      );
      // tileWidth = (200 - 20) / 2 = 90; stride = 110.
      // Item 0: col 0, top=0, height=90, bottom=90
      // Item 1: col 1, top=0, height=45, bottom=45
      // Item 2: shortest is col 1 (45), top=55, height=90, bottom=145
      // Item 3: shortest is col 0 (90), top=100, height=90, bottom=190
      final g0 = layout.getGeometryForChildIndex(0);
      final g1 = layout.getGeometryForChildIndex(1);
      final g2 = layout.getGeometryForChildIndex(2);
      final g3 = layout.getGeometryForChildIndex(3);

      expect(g0.crossAxisOffset, 0);
      expect(g0.scrollOffset, 0);
      expect(g0.mainAxisExtent, 90);
      expect(g0.crossAxisExtent, 90);

      expect(g1.crossAxisOffset, 110);
      expect(g1.scrollOffset, 0);
      expect(g1.mainAxisExtent, 45);

      expect(g2.crossAxisOffset, 110);
      expect(g2.scrollOffset, 55);
      expect(g2.mainAxisExtent, 90);

      expect(g3.crossAxisOffset, 0);
      expect(g3.scrollOffset, 100);
      expect(g3.mainAxisExtent, 90);

      expect(layout.totalScrollExtent, 190);
      expect(layout.computeMaxScrollOffset(0), 0);
      expect(layout.computeMaxScrollOffset(2), 90);
      expect(layout.computeMaxScrollOffset(4), 190);

      expect(layout.getMinChildIndexForScrollOffset(0), 0);
      expect(
        layout.getMinChildIndexForScrollOffset(60),
        0,
      ); // item 0 bottoms at 90
      expect(
        layout.getMinChildIndexForScrollOffset(95),
        2,
      ); // items 0..1 <= 95, item 2 bottom=145
      expect(layout.getMinChildIndexForScrollOffset(150), 3);
      expect(layout.getMinChildIndexForScrollOffset(190), 4);

      expect(layout.getMaxChildIndexForScrollOffset(0), 1);
      expect(layout.getMaxChildIndexForScrollOffset(60), 2);
      expect(layout.getMaxChildIndexForScrollOffset(190), 3);

      // RTL reversal mirrors cross-axis offsets cleanly.
      final rtl = SliverAspectMasonryGridLayout(
        crossAxisCount: 2,
        crossAxisExtent: 200,
        aspectRatios: const [1.0, 2.0],
        reverseCrossAxis: true,
        crossAxisSpacing: 20,
      );
      expect(rtl.getGeometryForChildIndex(0).crossAxisOffset, 110);
      expect(rtl.getGeometryForChildIndex(1).crossAxisOffset, 0);

      // Empty layout safety.
      final empty = SliverAspectMasonryGridLayout(
        crossAxisCount: 3,
        crossAxisExtent: 600,
        aspectRatios: const [],
        reverseCrossAxis: false,
      );
      expect(empty.totalScrollExtent, 0);
      expect(empty.getMinChildIndexForScrollOffset(100), 0);
      expect(empty.getMaxChildIndexForScrollOffset(100), 0);
      expect(empty.computeMaxScrollOffset(10), 0);
    });
  });

  group('LibraryWorkspacePage scroll preservation', () {
    testWidgets(
      'restores deep initialScrollOffset on mount instead of jumping to 0',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1200, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final imageDir = _createTempImageDir('still-scroll-init-');

        final core = WorkspaceCore();
        core.records = _buildCoreRecords(imageDir: imageDir, count: 120);

        final fixture = (await tester.runAsync(
          () => WorkspaceFixture.create(
            backend: core,
            restored: const LibrarySavedState(homeScrollOffset: 3500.0),
          ),
        ))!;
        final actions = LibraryTestActions();
        final preview = LibraryTestPreview();
        addTearDown(actions.dispose);
        addTearDown(preview.dispose);

        await tester.pumpWidget(
          _wrapLibrary(
            controller: fixture.controller,
            actions: actions,
            preview: preview,
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = tester.state<ScrollableState>(
          _masonryScrollableFinder(),
        );
        expect(scrollable.position.pixels, closeTo(3500.0, 1.0));
        expect(
          fixture.controller.scrollOffsetFor(LibraryView.home),
          closeTo(3500.0, 1.0),
        );

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'preserves current scroll position across Home tail refresh and upstream ban',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1200, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final imageDir = _createTempImageDir('still-scroll-home-');

        final core = WorkspaceCore();
        core.records = _buildCoreRecords(imageDir: imageDir, count: 120);

        final fixture = (await tester.runAsync(
          () => WorkspaceFixture.create(backend: core),
        ))!;
        // Reveal enough pages so we can scroll far down.
        await tester.runAsync(() async {
          for (var i = 0; i < 4; i++) {
            await fixture.controller.ensureMore(nearEnd: true);
          }
        });

        final actions = LibraryTestActions();
        final preview = LibraryTestPreview();
        addTearDown(actions.dispose);
        addTearDown(preview.dispose);

        await tester.pumpWidget(
          _wrapLibrary(
            controller: fixture.controller,
            actions: actions,
            preview: preview,
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = tester.state<ScrollableState>(
          _masonryScrollableFinder(),
        );
        scrollable.position.jumpTo(2800.0);
        await tester.pumpAndSettle();
        final beforeRefresh = scrollable.position.pixels;
        expect(beforeRefresh, closeTo(2800.0, 1.0));

        // 1) Append-only background source refresh must keep exact position.
        core.records = [
          ...core.records,
          ..._buildCoreRecords(
            imageDir: imageDir,
            count: 24,
            startIndex: 200,
            prefix: 'tail',
          ),
        ];
        await tester.runAsync(fixture.controller.refreshSources);
        await tester.pumpAndSettle();

        expect(scrollable.position.pixels, closeTo(beforeRefresh, 2.0));

        // 2) Removing an earlier wallpaper above the viewport must re-anchor cleanly
        // rather than resetting to 0.
        final layout = SliverAspectMasonryGridLayout(
          crossAxisCount: masonryColumnsForExtent(
            1200,
            fixture.controller.tileSize,
          ),
          crossAxisExtent: 1200,
          aspectRatios: [
            for (final a in fixture.controller.view.visible) a.tileAspectRatio,
          ],
          reverseCrossAxis: false,
        );
        final anchorIdx = layout.getMinChildIndexForScrollOffset(beforeRefresh);
        final anchorId = fixture.controller.view.visible[anchorIdx].id;
        final anchorOffsetDelta =
            beforeRefresh - layout.scrollOffsetForIndex(anchorIdx);

        final earlyId = fixture.controller.view.visible.first.id;
        fixture.controller.banAsset(earlyId);
        await tester.pumpAndSettle();

        expect(scrollable.position.pixels, greaterThan(1500.0));
        final newLayout = SliverAspectMasonryGridLayout(
          crossAxisCount: masonryColumnsForExtent(
            1200,
            fixture.controller.tileSize,
          ),
          crossAxisExtent: 1200,
          aspectRatios: [
            for (final a in fixture.controller.view.visible) a.tileAspectRatio,
          ],
          reverseCrossAxis: false,
        );
        final newAnchorIdx = fixture.controller.view.visible.indexWhere(
          (a) => a.id == anchorId,
        );
        expect(newAnchorIdx, isNonNegative);
        expect(
          scrollable.position.pixels,
          closeTo(
            newLayout.scrollOffsetForIndex(newAnchorIdx) + anchorOffsetDelta,
            2.0,
          ),
        );

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'preserves anchor position when refreshLocal prepends items on Saved view',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1200, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final imageDir = _createTempImageDir('still-scroll-saved-');

        final core = WorkspaceCore()..records = const [];
        final fixture = (await tester.runAsync(
          () => WorkspaceFixture.create(backend: core),
        ))!;
        final initialLocal = _buildLocalAssets(imageDir: imageDir, count: 60);
        fixture.store.assets = initialLocal;
        await tester.runAsync(fixture.controller.refreshLocal);
        fixture.controller.setView(LibraryView.saved);

        final actions = LibraryTestActions();
        final preview = LibraryTestPreview();
        addTearDown(actions.dispose);
        addTearDown(preview.dispose);

        await tester.pumpWidget(
          _wrapLibrary(
            controller: fixture.controller,
            actions: actions,
            preview: preview,
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = tester.state<ScrollableState>(
          _masonryScrollableFinder(),
        );
        scrollable.position.jumpTo(1800.0);
        await tester.pumpAndSettle();
        final beforeRefresh = scrollable.position.pixels;
        expect(beforeRefresh, closeTo(1800.0, 1.0));

        final oldLayout = SliverAspectMasonryGridLayout(
          crossAxisCount: masonryColumnsForExtent(
            1200,
            fixture.controller.tileSize,
          ),
          crossAxisExtent: 1200,
          aspectRatios: [
            for (final a in fixture.controller.view.visible) a.tileAspectRatio,
          ],
          reverseCrossAxis: false,
        );
        final anchorIdx = oldLayout.getMinChildIndexForScrollOffset(
          beforeRefresh,
        );
        final anchorId = fixture.controller.view.visible[anchorIdx].id;
        final anchorDelta =
            beforeRefresh - oldLayout.scrollOffsetForIndex(anchorIdx);

        // Prepend 9 new local images so all existing indices shift down.
        final prepended = _buildLocalAssets(
          imageDir: imageDir,
          count: 9,
          startIndex: 500,
          prefix: 'prepended',
        );
        fixture.store.assets = [...prepended, ...initialLocal];
        await tester.runAsync(fixture.controller.refreshLocal);
        await tester.pumpAndSettle();

        final newLayout = SliverAspectMasonryGridLayout(
          crossAxisCount: masonryColumnsForExtent(
            1200,
            fixture.controller.tileSize,
          ),
          crossAxisExtent: 1200,
          aspectRatios: [
            for (final a in fixture.controller.view.visible) a.tileAspectRatio,
          ],
          reverseCrossAxis: false,
        );
        final newAnchorIdx = fixture.controller.view.visible.indexWhere(
          (a) => a.id == anchorId,
        );
        expect(newAnchorIdx, isNonNegative);
        expect(
          scrollable.position.pixels,
          closeTo(
            newLayout.scrollOffsetForIndex(newAnchorIdx) + anchorDelta,
            2.0,
          ),
        );

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'restores saved scroll offset when remounting after tab switch or tray reopen',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1200, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final imageDir = _createTempImageDir('still-scroll-remount-');

        final core = WorkspaceCore();
        core.records = _buildCoreRecords(imageDir: imageDir, count: 120);

        final fixture = (await tester.runAsync(
          () => WorkspaceFixture.create(backend: core),
        ))!;
        await tester.runAsync(() async {
          for (var i = 0; i < 4; i++) {
            await fixture.controller.ensureMore(nearEnd: true);
          }
        });

        final actions = LibraryTestActions();
        final preview = LibraryTestPreview();
        addTearDown(actions.dispose);
        addTearDown(preview.dispose);

        await tester.pumpWidget(
          _wrapLibrary(
            controller: fixture.controller,
            actions: actions,
            preview: preview,
            pageKey: const ValueKey('mount-1'),
          ),
        );
        await tester.pumpAndSettle();

        final scrollable1 = tester.state<ScrollableState>(
          _masonryScrollableFinder(),
        );
        scrollable1.position.jumpTo(2600.0);
        await tester.pumpAndSettle();
        expect(
          fixture.controller.scrollOffsetFor(LibraryView.home),
          closeTo(2600.0, 1.0),
        );

        // Simulate switching away or hiding window to tray (widget tree unmounts).
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        // Remount (reopen or return to Home tab).
        await tester.pumpWidget(
          _wrapLibrary(
            controller: fixture.controller,
            actions: actions,
            preview: preview,
            pageKey: const ValueKey('mount-2'),
          ),
        );
        await tester.pumpAndSettle();

        final scrollable2 = tester.state<ScrollableState>(
          _masonryScrollableFinder(),
        );
        expect(scrollable2.position.pixels, closeTo(2600.0, 1.0));

        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
