import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets(
    'scaled narrow windows keep the story visible and the first row below the toolbar',
    (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1800, 1400);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();
      final chrome = tester.getRect(
        find.byKey(const ValueKey('window-chrome')),
      );
      final first = tester.getRect(
        find.byKey(const ValueKey('wallpaper-alpine')),
      );
      expect(first.top, greaterThanOrEqualTo(chrome.bottom));
      await tester.tap(find.byKey(const ValueKey('wallpaper-alpine')));
      await tester.pumpAndSettle();
      expect(find.text('North Frame'), findsOneWidget);
      final dock = tester.getRect(
        find.byKey(const ValueKey('wallpaper-detail-card')),
      );
      final reading = tester.getRect(
        find.byKey(const ValueKey('image-information-panel')),
      );
      expect(tester.getTopLeft(find.text('静水山脊')).dx, reading.left + 22);
      expect(
        find.byKey(const ValueKey(('dock-original-image', 'alpine'))),
        findsOneWidget,
      );
      expect(
        tester.getRect(find.byType(CustomScrollView)).bottom,
        greaterThan(dock.top),
      );
      await tester.tap(find.byKey(const ValueKey('wallpaper-iceland')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('selected-iceland')), findsOneWidget);
      expect(tester.getTopLeft(find.text('风蚀海岸')).dx, reading.left + 22);
      expect(
        find.byKey(const ValueKey(('dock-original-image', 'iceland'))),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('selects an asset directly from the image wall', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const channel = MethodChannel('com.still.app/window');
    String? openedSourceUri;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'openExternal') {
            openedSourceUri = call.arguments as String;
            return true;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wallpaper-alpine')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('selected-alpine')), findsOneWidget);
    expect(find.text('静水山脊'), findsOneWidget);
    expect(find.text('North Frame'), findsOneWidget);
    final state = tester
        .widget<MaterialStillShell>(find.byType(MaterialStillShell))
        .state;
    final originalTarget = state.wallpaperSession.displays.view.targetIndex;
    final originalHistory = state.wallpaperSession.history.entries.length;
    await tester.tap(find.byKey(const ValueKey('display-target-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('display-target-all')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(state.wallpaperSession.displays.view.targetIndex, originalTarget);
    expect(state.wallpaperSession.history.entries.length, originalHistory);
    await tester.tap(find.byKey(const ValueKey('display-target-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('display-target-2')));
    await tester.pumpAndSettle();
    expect(state.wallpaperSession.displays.view.targetIndex, 2);
    expect(state.wallpaperSession.history.entries.length, originalHistory);
    await tester.tap(find.byKey(const ValueKey('set-desktop-button')));
    await tester.pumpAndSettle();
    expect(
      state.wallpaperSession.history.entries.length,
      greaterThan(originalHistory),
    );
    expect(find.byIcon(Icons.undo), findsOneWidget);
    expect(
      find.byKey(const ValueKey('image-information-panel')),
      findsOneWidget,
    );
    expect(find.text('North Frame'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    expect(find.textContaining('14.2 MB'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('go-to-source-button')));
    await tester.pumpAndSettle();
    expect(openedSourceUri, 'https://unsplash.com/s/photos/alpine-lake');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wallpaper-detail-idle')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('wallpaper-alpine')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('clear-wallpaper-selection')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wallpaper-detail-idle')), findsOneWidget);
  });

  testWidgets('imports system-picked images through the portable library', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const windowChannel = MethodChannel('com.still.app/window');
    final library = RecordingLocalLibraryStore();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, (call) async {
          if (call.method == 'pickImages') {
            return <String>['/picked/one.jpg', '/picked/two.png'];
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(windowChannel, null);
    });

    await tester.pumpWidget(testApp(localLibraryRepository: library));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('import-local-images')));
    await tester.pumpAndSettle();

    expect(library.importedPaths, ['/picked/one.jpg', '/picked/two.png']);
    expect(
      find.text('已添加 1 张 · 跳过 1 张重复图片 · 重命名 1 个同名冲突 · 拒绝 0 个无效文件'),
      findsOneWidget,
    );
  });

  testWidgets(
    'image wall scrolls independently of the selected image actions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('wallpaper-alpine')));
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('wallpaper-detail-card'));
      final position = tester.getTopLeft(card);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -700));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(card), position);
    },
  );

  testWidgets('changing selection keeps the image wall mounted', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();
    final image = tester.element(
      find.byKey(const ValueKey('wallpaper-image-alpine')),
    );
    await tester.tap(find.byKey(const ValueKey('wallpaper-alpine')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wallpaper-concrete')));
    await tester.pumpAndSettle();
    expect(
      identical(
        tester.element(find.byKey(const ValueKey('wallpaper-image-alpine'))),
        image,
      ),
      isTrue,
    );
    expect(find.text('冬日构造'), findsOneWidget);
    expect(find.text('静水山脊'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('clear-wallpaper-selection')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wallpaper-detail-idle')), findsOneWidget);
  });

  testWidgets(
    'image controls stay inside every masonry tile and selection clears',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();

      for (final id in ['iceland', 'alpine', 'concrete', 'salt']) {
        final tileRect = tester.getRect(find.byKey(ValueKey('wallpaper-$id')));
        final favoriteRect = tester.getRect(
          find.byKey(ValueKey('favorite-$id')),
        );
        expect(favoriteRect.top, greaterThanOrEqualTo(tileRect.top));
        expect(favoriteRect.left, greaterThanOrEqualTo(tileRect.left));
        expect(favoriteRect.right, lessThanOrEqualTo(tileRect.right));
        expect(favoriteRect.bottom, lessThanOrEqualTo(tileRect.bottom));
      }

      await tester.tap(find.byKey(const ValueKey('wallpaper-salt')));
      await tester.pumpAndSettle();
      final tileRect = tester.getRect(
        find.byKey(const ValueKey('wallpaper-salt')),
      );
      final selectedRect = tester.getRect(
        find.byKey(const ValueKey('selected-salt')),
      );
      expect(tileRect.contains(selectedRect.topLeft), isTrue);
      expect(tileRect.contains(selectedRect.bottomRight), isTrue);

      await tester.tap(find.byKey(const ValueKey('selected-salt')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('selected-salt')), findsNothing);
      expect(
        find.byKey(const ValueKey('wallpaper-detail-idle')),
        findsOneWidget,
      );
    },
  );

  testWidgets('portable local metadata is presented in the active locale', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const localAsset = WallpaperAsset(
      id: 'portable-local',
      title: 'quiet-light',
      assetPath: 'test/fixtures/images/iceland-coast.png',
      sourceUri: 'file:///portable/data/library/items/quiet-light.png',
      source: WallpaperSource.local,
      sourceDetail: 'localLibrary',
      width: 2560,
      height: 1440,
      fileSize: '12 MB',
      author: 'localFile',
      license: 'userManaged',
      palette: [],
    );
    final repository = MemoryAppStateRepository(
      settings: const PersistedAppSettings(locale: 'en'),
    );

    await tester.pumpWidget(
      testApp(repository: repository, initialWallpapers: const [localAsset]),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wallpaper-portable-local')));
    await tester.pumpAndSettle();

    expect(find.text('Local'), findsOneWidget);
    expect(find.text('localFile'), findsNothing);
    expect(find.text('userManaged'), findsNothing);
    expect(find.textContaining('12 MB'), findsOneWidget);
    expect(find.byKey(const ValueKey('go-to-source-button')), findsNothing);
  });
}
