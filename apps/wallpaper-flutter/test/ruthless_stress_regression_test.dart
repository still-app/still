import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/library_workspace/view_state.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/app_state_repository.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/state/still_app_state.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import 'support/ui_test_app.dart';

List<WallpaperAsset> _mixedWallpapers(int count) => [
  for (var i = 0; i < count; i++)
    WallpaperAsset(
      id: 'stress-$i',
      title: 'Panoramic Alpine Peak $i',
      assetPath: '/tmp/stress-$i.jpg',
      sourceUri: 'https://example.com/stress-$i',
      source: i.isEven
          ? WallpaperSource.local
          : const WallpaperSource('org.wallpaper.source.unsplash', 'Unsplash'),
      sourcePluginId: i.isEven ? null : 'org.wallpaper.source.unsplash',
      sourceDetail: i.isEven ? 'localLibrary' : 'Unsplash',
      width: i % 5 == 0 ? 1440 : 3840,
      height: i % 5 == 0 ? 2560 : 2160,
      fileSize: '4.2 MB',
      author: 'Artist $i',
      license: 'CC0',
      description: 'Story $i about alpine light.',
      palette: switch (i % 3) {
        0 => const [Color(0xFF0A0D12), Color(0xFF1A2028)],
        1 => const [Color(0xFFF5F8FA), Color(0xFFE0E8F0)],
        _ => const [],
      },
      tileAspectRatio: i % 5 == 0 ? 0.72 : 1.77,
    ),
];

class _MetadataCoreBridge extends MemoryCoreBridge {
  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    if (operation == 'library_metadata') {
      if (args['command'] == 'list') return const <Object?>[];
      if (args['command'] == 'read') {
        return {
          'assetId': args['asset_id'] ?? 'iceland',
          'revision': '0',
          'original': const {
            'title': 'Original Title',
            'description': 'Original Description',
            'author': 'Artist',
            'license': 'CC0',
            'sourceUri': 'https://example.com',
            'attributionText': '',
          },
          'overrides': const <String, String>{},
        };
      }
    }
    return super.request(operation, args);
  }
}

void main() {
  testWidgets(
    'zero layout crashes or overflows at 520x700 and 900x640 @ 1.4x across DE/RU/AR/EN/ZH',
    (tester) async {
      addTearDown(() {
        tester.binding.setSurfaceSize(null);
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });

      const viewports = [Size(520, 700), Size(900, 640)];
      const locales = ['zh', 'en', 'de', 'ru', 'ar'];
      const sections = [
        AppSection.library,
        AppSection.localLibrary,
        AppSection.accountSync,
        AppSection.sources,
        AppSection.plugins,
        AppSection.settings,
      ];

      for (final size in viewports) {
        await tester.binding.setSurfaceSize(size);
        tester.platformDispatcher.textScaleFactorTestValue = 1.4;
        for (final locale in locales) {
          final repo = MemoryAppStateRepository(
            settings: PersistedAppSettings(locale: locale),
          );
          await tester.pumpWidget(
            testApp(repository: repo, syncService: FakeSyncService()),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          final shell = tester.widget<MaterialStillShell>(
            find.byType(MaterialStillShell),
          );
          // Open Dock on Home to stress Dock + StatusBar simultaneously.
          if (shell.state.library.view.visible.isNotEmpty) {
            shell.state.library.select(
              shell.state.library.view.visible.first.id,
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
          }
          for (final section in sections) {
            shell.state.selectSection(section);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 250));
            expect(
              tester.takeException(),
              isNull,
              reason: 'Overflow/crash at $size $locale $section',
            );
          }
        }
      }
    },
  );

  testWidgets(
    '500-wallpaper selection switch isolates masonry and never rebuilds tiles',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final wallpapers = _mixedWallpapers(500);
      await tester.pumpWidget(testApp(initialWallpapers: wallpapers));
      await tester.pumpAndSettle();

      final shell = tester.widget<MaterialStillShell>(
        find.byType(MaterialStillShell),
      );
      final library = shell.state.library;
      library.select(wallpapers.first.id);
      await tester.pump();

      var masonryNotifications = 0;
      var tileRebuilds = 0;
      library.masonryListenable.addListener(() => masonryNotifications++);
      final prevHook = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
        final name = element.widget.runtimeType.toString();
        if (name.contains('MasonryImage') || name.contains('WallpaperTile')) {
          tileRebuilds++;
        }
        prevHook?.call(element, builtOnce);
      };
      addTearDown(() => debugOnRebuildDirtyWidget = prevHook);

      for (var i = 0; i < 30; i++) {
        library.stepSelection(1);
        await tester.pump();
      }
      expect(masonryNotifications, 0);
      expect(tileRebuilds, 0);
    },
  );

  testWidgets(
    'metadata editor never loses edits to Dock Left/Right/F shortcuts',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final core = _MetadataCoreBridge();
      await tester.pumpWidget(testApp(coreBridge: core));
      await tester.pumpAndSettle();

      final shell = tester.widget<MaterialStillShell>(
        find.byType(MaterialStillShell),
      );
      final visible = shell.state.library.view.visible;
      expect(visible.length, greaterThanOrEqualTo(2));

      final firstId = visible.first.id;
      await tester.tap(find.byKey(ValueKey('wallpaper-$firstId')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('edit-image-information')));
      await tester.pumpAndSettle();

      final titleField = find.byKey(const ValueKey('metadata-title'));
      expect(titleField, findsOneWidget);
      await tester.enterText(titleField, 'Unsaved Draft');
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();

      expect(shell.state.library.view.selected?.id, firstId);
      expect(
        find.byKey(const ValueKey('dock-metadata-editor')),
        findsOneWidget,
      );
      expect(find.text('Unsaved Draft'), findsOneWidget);
    },
  );

  test('Dark/Light tone filters exclude empty-palette assets instead of leaking them', () async {
    final root = await Directory.systemTemp.createTemp('still-tone-filter-');
    addTearDown(() => root.delete(recursive: true));
    final model = StillAppState(
      coreBridge: const UnavailableCoreBridge('offline'),
      wallpaperService: WallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
      ),
      initialWallpapers: _mixedWallpapers(30), // 10 dark, 10 light, 10 empty
    );
    addTearDown(model.dispose);

    model.library.setQuery(
      const LibraryQuery(toneFilter: WallpaperToneFilter.dark),
    );
    await model.library.ensureMore();
    expect(model.library.view.visible, hasLength(10));
    expect(
      model.library.view.visible.every((a) => a.palette.isNotEmpty),
      isTrue,
    );

    model.library.setQuery(
      const LibraryQuery(toneFilter: WallpaperToneFilter.light),
    );
    await model.library.ensureMore();
    expect(model.library.view.visible, hasLength(10));
    expect(
      model.library.view.visible.every((a) => a.palette.isNotEmpty),
      isTrue,
    );
  });

  test('corrupt non-UTF8 state.json is quarantined cleanly instead of bricking startup', () async {
    final root = await Directory.systemTemp.createTemp('still-corrupt-utf8-');
    addTearDown(() => root.delete(recursive: true));
    final paths = PortablePaths.discover(root: root.path);
    await paths.ensureLayout();
    await File(paths.stateFile).writeAsBytes(const [0xFF, 0xFE, 0x00, 0xC3]);

    final repo = PortableAppStateRepository(paths: paths);
    final loaded = await repo.loadState();
    expect(loaded.favoriteIds, isEmpty);
    expect(await File(paths.stateFile).exists(), isFalse);
  });

  test('universal multi-token search matches resolution aliases, author, and source across all views', () {
    final assets = _mixedWallpapers(10);
    // Index 0: 1440x2560 (portrait), local, Artist 0
    // Index 1: 3840x2160 (4k landscape), Unsplash, Artist 1
    const portraitQuery = LibraryQuery(search: 'portrait stress-0');
    expect(assets.where(portraitQuery.matches).map((a) => a.id), ['stress-0']);

    const fourKUnsplash = LibraryQuery(search: '4k unsplash stress-1');
    expect(assets.where(fourKUnsplash.matches).map((a) => a.id), ['stress-1']);

    const noMatch = LibraryQuery(search: '4k portrait');
    expect(assets.where(noMatch.matches), isEmpty);
  });
}
