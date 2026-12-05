import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/application/tray_integration.dart';
import 'package:still_desktop/application/tray_menu.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/models/widget_plugin.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/state/still_app_state.dart';
import 'package:still_desktop/widgets/glass_surface.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import 'support/ui_test_app.dart';

void main() {
  test(
    'buildTrayMenuItems reflects live state, widgets submenu, and preferences',
    () {
      final l10n = lookupAppLocalizations(const Locale('zh'));
      const active = WallpaperAsset(
        id: 'w1',
        title: 'Alpine Dawn',
        assetPath: 'dawn.jpg',
        sourceUri: 'https://example.com/dawn',
        source: WallpaperSource.local,
        sourceDetail: 'Local',
        width: 3840,
        height: 2160,
        fileSize: '3 MB',
        author: '',
        license: '',
        palette: const [],
        favorite: true,
      );
      const widgetInstance = WidgetInstance(
        id: 'wid-1',
        pluginId: 'still.clock',
        name: 'Minimal Clock',
        enabled: true,
        binding: 'current',
        surface: 'desktop',
        config: {},
        textSources: {},
        style: WidgetStyle(),
        placement: WidgetPlacement(),
      );

      final pausedItems = buildTrayMenuItems(
        preferences: const TrayMenuPreferences(showQuickNavigation: true),
        l10n: l10n,
        activeWallpaper: active,
        rotationEnabled: false,
        isFavorited: false,
        widgets: const [widgetInstance],
      );
      expect(pausedItems.first, containsPair('id', 'open_window'));
      expect(pausedItems.first, containsPair('default', true));
      expect(pausedItems.last, containsPair('id', 'quit'));
      expect(
        pausedItems.firstWhere((e) => e['id'] == 'current_wallpaper')['label'],
        'Alpine Dawn',
      );
      expect(
        pausedItems.firstWhere((e) => e['id'] == 'rotation_status'),
        allOf(
          containsPair('label', '轮换已暂停'),
          containsPair('icon', 'status_paused'),
          containsPair('active', false),
        ),
      );
      final nextIndex = pausedItems.indexWhere(
        (e) => e['id'] == 'next_wallpaper',
      );
      final playbackIndex = pausedItems.indexWhere(
        (e) => e['id'] == 'toggle_playback',
      );
      expect(nextIndex, lessThan(playbackIndex));
      expect(
        pausedItems.firstWhere((e) => e['id'] == 'toggle_playback'),
        allOf(
          containsPair('label', l10n.trayResumeRotation),
          containsPair('icon', 'play'),
          containsPair('active', false),
          containsPair('checked', false),
        ),
      );
      expect(
        pausedItems.firstWhere((e) => e['id'] == 'favorite_current'),
        allOf(
          containsPair('label', l10n.trayFavoriteCurrent),
          containsPair('icon', 'star_outline'),
          containsPair('active', false),
          containsPair('checked', false),
          containsPair('enabled', true),
        ),
      );
      final favIndex = pausedItems.indexWhere(
        (e) => e['id'] == 'favorite_current',
      );
      final openSourceIndex = pausedItems.indexWhere(
        (e) => e['id'] == 'open_source',
      );
      expect(openSourceIndex, equals(favIndex + 1));
      expect(
        pausedItems[openSourceIndex],
        allOf(
          containsPair('label', l10n.goToSource),
          containsPair('icon', 'source_link'),
          containsPair('enabled', true),
        ),
      );

      final localItems = buildTrayMenuItems(
        preferences: const TrayMenuPreferences(),
        l10n: l10n,
        activeWallpaper: active.copyWith(sourceUri: 'file:///tmp/dawn.jpg'),
        rotationEnabled: false,
        isFavorited: false,
      );
      expect(
        localItems.firstWhere((e) => e['id'] == 'open_source'),
        containsPair('enabled', false),
      );
      expect(
        buildTrayMenuItems(
          preferences: const TrayMenuPreferences(),
          l10n: l10n,
          activeWallpaper: null,
          rotationEnabled: false,
          isFavorited: false,
        ).firstWhere((e) => e['id'] == 'open_source'),
        containsPair('enabled', false),
      );
      expect(
        pausedItems.any((e) => e['kind'] == 'submenu' && e['id'] == 'widgets'),
        isTrue,
      );
      expect(
        pausedItems.any(
          (e) => e['kind'] == 'submenu' && e['id'] == 'quick_nav',
        ),
        isTrue,
      );
      for (var i = 1; i < pausedItems.length; i++) {
        expect(
          pausedItems[i]['kind'] == 'separator' &&
              pausedItems[i - 1]['kind'] == 'separator',
          isFalse,
        );
      }

      final activeItems = buildTrayMenuItems(
        preferences: const TrayMenuPreferences(
          showCurrentWallpaper: false,
          showOpenSource: false,
          showWidgets: false,
        ),
        l10n: l10n,
        activeWallpaper: active,
        rotationEnabled: true,
        isFavorited: true,
        widgets: const [widgetInstance],
      );
      expect(activeItems.any((e) => e['id'] == 'current_wallpaper'), isFalse);
      expect(activeItems.any((e) => e['id'] == 'rotation_status'), isFalse);
      expect(activeItems.any((e) => e['id'] == 'open_source'), isFalse);
      expect(activeItems.any((e) => e['id'] == 'widgets'), isFalse);
      expect(
        activeItems.firstWhere((e) => e['id'] == 'toggle_playback'),
        allOf(
          containsPair('label', l10n.trayPauseRotation),
          containsPair('icon', 'pause'),
          containsPair('active', true),
          containsPair('checked', false),
        ),
      );
      expect(
        activeItems.firstWhere((e) => e['id'] == 'favorite_current'),
        allOf(
          containsPair('label', l10n.trayRemoveFavorite),
          containsPair('icon', 'star_filled'),
          containsPair('active', true),
          containsPair('checked', false),
        ),
      );
    },
  );

  testWidgets(
    'StillStatusBar respects TrayMenuPreferences visibility toggles and uses StillGlassSurface',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();

      final shell = tester.widget<MaterialStillShell>(
        find.byType(MaterialStillShell),
      );
      final statusBar = find.byKey(const ValueKey('still-status-bar'));
      expect(statusBar, findsOneWidget);
      expect(
        find.descendant(
          of: statusBar,
          matching: find.byType(StillGlassSurface),
        ),
        findsOneWidget,
      );

      shell.state.settingsWorkspace.setTrayMenuPreferences(
        const TrayMenuPreferences(showStatusBar: false),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('still-status-bar')), findsNothing);

      shell.state.settingsWorkspace.setTrayMenuPreferences(
        const TrayMenuPreferences(showStatusBar: true),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('still-status-bar')), findsOneWidget);

      final roundtrip = TrayMenuPreferences.fromJson(
        jsonDecode(
          jsonEncode(
            const TrayMenuPreferences(
              showOpenSource: false,
              showWidgets: false,
              showStatusBarSync: false,
            ).toJson(),
          ),
        ),
      );
      expect(roundtrip.showOpenSource, isFalse);
      expect(roundtrip.showWidgets, isFalse);
      expect(roundtrip.showStatusBarSync, isFalse);

      final migrated = TrayMenuPreferences.fromJson({
        'itemOrder': [
          'currentWallpaper',
          'nextWallpaper',
          'playback',
          'favorite',
          'widgets',
        ],
      });
      expect(
        migrated.itemOrder.indexOf('openSource'),
        migrated.itemOrder.indexOf('favorite') + 1,
      );
    },
  );

  test('StillTrayIntegration dispatches open_source for HTTP URIs and ignores local file URIs', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final root = Directory.systemTemp.createTempSync('still-tray-source-');
    addTearDown(() => root.deleteSync(recursive: true));
    final imgFile = File('test/fixtures/images/alpine-stillness.png').absolute;
    final localImgFile = File('test/fixtures/images/concrete-winter.png')
        .absolute;
    const remoteId = '00000000-0000-4000-8000-000000000011';
    final core = _SingleRemoteCore(
      remoteAsset: {
        'id': remoteId,
        'local_path': imgFile.path,
        'title': 'Remote Alpine',
        'source_plugin_id': 'org.wallpaper.source.unsplash',
        'source_page_url': 'https://unsplash.com/photos/alpine-test',
        'width': 1920,
        'height': 1080,
      },
    );
    final state = StillAppState(
      coreBridge: core,
      wallpaperService: FakeWallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
        platform: const FakeWallpaperPlatform(),
      ),
      stateRepository: MemoryAppStateRepository(
        state: const PersistedAppState(selectedWallpaperId: remoteId),
      ),
      localLibraryRepository: const EmptyLocalLibraryStore(),
      syncService: FakeSyncService(),
      initialWallpapers: [
        WallpaperAsset(
          id: 'local-asset-1',
          title: 'Local Photo',
          assetPath: localImgFile.path,
          sourceUri: Uri.file(localImgFile.path).toString(),
          source: WallpaperSource.local,
          sourceDetail: 'Local',
          width: 1920,
          height: 1080,
          fileSize: '1 MB',
          author: '',
          license: '',
          palette: const [],
        ),
      ],
      coreCacheStore: RecordingCoreCacheStore(),
      portableDataStore: RecordingPortableDataStore(),
      startupService: MemoryStartupService(),
      logSink: const MemoryLogSink(),
    );
    await state.initialize();
    addTearDown(state.dispose);

    final openedUris = <String>[];
    final integration = StillTrayIntegration(
      library: state.library,
      wallpaperSession: state.wallpaperSession,
      automation: state.automationWorkspace,
      openExternal: (uri) async {
        openedUris.add(uri);
        return true;
      },
    )..bind();
    addTearDown(integration.dispose);

    Future<void> triggerTrayAction(String action) async {
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'com.still.app/window',
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('trayAction', action),
            ),
            (_) {},
          );
      await Future<void>.delayed(Duration.zero);
    }

    state.library.select(remoteId);
    await triggerTrayAction('open_source');
    expect(openedUris, ['https://unsplash.com/photos/alpine-test']);

    // Local asset with file:// URI must not invoke openExternal.
    state.library.select('local-asset-1');
    await triggerTrayAction('open_source');
    expect(openedUris, hasLength(1));
  });
}

class _SingleRemoteCore extends MemoryCoreBridge {
  _SingleRemoteCore({required this.remoteAsset});
  final Map<String, Object?> remoteAsset;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'snapshot') {
      return {
        'assets': [remoteAsset],
        'sourceMemberships': const <Object?>[],
        'history': const <Object?>[],
      };
    }
    return super.request(operation, arguments);
  }
}
