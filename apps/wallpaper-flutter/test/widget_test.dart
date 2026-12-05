import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/widgets/glass_surface.dart';
import 'package:still_desktop/widgets/still_brand.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets(
    'unsupported system locale falls back to English with left-to-right layout',
    (tester) async {
      tester.platformDispatcher.localeTestValue = const Locale('c');
      tester.platformDispatcher.localesTestValue = const [Locale('c')];
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.pumpWidget(
        testApp(
          repository: MemoryAppStateRepository(
            settings: const PersistedAppSettings(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Open menu'), findsOneWidget);
      final context = tester.element(
        find.byKey(const ValueKey('window-chrome')),
      );
      expect(Localizations.localeOf(context), const Locale('en'));
      expect(Directionality.of(context), TextDirection.ltr);
    },
  );
  testWidgets('renders the Material 3 desktop shell', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('wallpaper-detail-idle')),
        matching: find.byType(StillWordmark),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('wallpaper-detail-idle')), findsOneWidget);
    expect(find.byType(StillGlassSurface), findsNWidgets(4));
    expect(find.byType(BackdropFilter), findsNWidgets(2));
    expect(find.byTooltip('打开菜单'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('window-chrome'))).height,
      52,
    );
    final chromeRight = tester
        .getRect(find.byKey(const ValueKey('window-chrome')))
        .right;
    expect(
      tester.getRect(find.byTooltip('关闭')).right,
      closeTo(chromeRight, 0.01),
    );
    expect(find.byKey(const ValueKey('wallpaper-iceland')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('open-rotation-controls')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('wallpaper-iceland')));
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('wallpaper-detail-card'));
    expect(tester.getSize(card).width, 740);
    expect(tester.getRect(find.byType(CustomScrollView)).right, 1440);
    expect(
      tester.getRect(find.byKey(const ValueKey('wallpaper-alpine'))).top,
      greaterThanOrEqualTo(
        tester.getRect(find.byKey(const ValueKey('window-chrome'))).bottom,
      ),
    );
    expect(find.byKey(const ValueKey('set-desktop-button')), findsOneWidget);
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationDrawerDestination), findsNWidgets(10));
    expect(find.byKey(const ValueKey('glass-navigation')), findsOneWidget);
  });

  testWidgets('opens a management page from the navigation menu', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('账户与同步'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('page-account-sync')), findsOneWidget);
    expect(find.text('账户与同步'), findsOneWidget);
    expect(find.text('工作日'), findsNothing);
    expect(find.text('夜间'), findsNothing);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byKey(const ValueKey('wallpaper-alpine')), findsNothing);
    // Account controls include their own glass lenses. Check the persistent
    // shell surface rather than counting unrelated control implementation layers.
    expect(find.byKey(const ValueKey('window-chrome')), findsOneWidget);
  });

  testWidgets('routes every menu destination to a full page', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();

    const destinations = <(String, String)>[
      ('首页', 'page-home'),
      ('本地图库', 'page-saved'),
      ('收藏', 'page-favorites'),
      ('历史', 'page-history'),
      ('自动壁纸', 'page-automation'),
      ('显示器', 'page-displays'),
      ('来源', 'page-sources'),
      ('插件', 'page-plugins'),
      ('账户与同步', 'page-account-sync'),
      ('设置', 'page-settings'),
    ];

    for (final destination in destinations) {
      await navigateUiSection(tester, destination.$1);
      expect(
        find.byKey(ValueKey(destination.$2)),
        findsOneWidget,
        reason: '应打开 ${destination.$1}',
      );
      expect(find.byType(Dialog), findsNothing);
    }
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    final drawer = find.byType(NavigationDrawer);
    expect(
      find.descendant(of: drawer, matching: find.text('自动壁纸')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: drawer, matching: find.text('自动换壁纸')),
      findsNothing,
    );
    expect(
      find.descendant(of: drawer, matching: find.text('规则')),
      findsNothing,
    );
  });

  testWidgets(
    'library destinations select their exact route without duplicate tabs',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();
      for (final destination in [
        ('本地图库', 1, 'saved'),
        ('收藏', 2, 'favorites'),
      ]) {
        await navigateUiSection(tester, destination.$1);
        expect(find.byKey(ValueKey('page-${destination.$3}')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('plugin:org.still.core.library:home')),
          findsNothing,
        );
        await tester.tap(find.byTooltip('打开菜单'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<NavigationDrawer>(find.byType(NavigationDrawer))
              .selectedIndex,
          destination.$2,
        );
        Navigator.of(tester.element(find.byType(NavigationDrawer))).pop();
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'chrome keeps its toolbar and gallery separate at 520px and larger text',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(520, 900));
      tester.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final chrome = tester.getRect(
        find.byKey(const ValueKey('window-chrome')),
      );
      expect(
        tester.getRect(find.byTooltip('关闭')).right,
        closeTo(chrome.right, 0.01),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('wallpaper-iceland'))).top,
        greaterThanOrEqualTo(chrome.bottom),
      );
      final update = find.byKey(const ValueKey('update-library-sources'));
      await tester.ensureVisible(update);
      expect(tester.getRect(update).bottom, lessThanOrEqualTo(chrome.bottom));
      final rotation = find.byKey(const ValueKey('open-rotation-controls'));
      await tester.ensureVisible(rotation);
      await tester.pumpAndSettle();
      expect(tester.getRect(rotation).right, lessThanOrEqualTo(520));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'dragging the empty center of the top chrome starts a native window drag',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const channel = MethodChannel('com.still.app/window');
      final methods = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            methods.add(call.method);
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();

      final chrome = tester.getRect(
        find.byKey(const ValueKey('window-chrome')),
      );
      await tester.dragFrom(chrome.center, const Offset(80, 0));
      await tester.pump(const Duration(milliseconds: 100));
      expect(methods, contains('startDrag'));
    },
  );

  testWidgets('language choice updates the complete shell and is persisted', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MemoryAppStateRepository();

    await tester.pumpWidget(testApp(repository: repository));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    final languageSelector = find.byKey(const ValueKey('language-selector'));
    await tester.ensureVisible(languageSelector);
    await tester.tap(languageSelector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('English').last);
    await tester.pumpAndSettle();

    expect(find.text('Download quality'), findsOneWidget);
    expect(find.text('Language'), findsOneWidget);
    expect(find.byTooltip('Open menu'), findsOneWidget);
    await tester.tap(find.byTooltip('Open menu'));
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Local library'), findsOneWidget);
    expect(find.text('Favorites'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    expect(find.text('Automatic wallpapers'), findsOneWidget);
    expect(find.text('Displays'), findsOneWidget);
    expect(find.text('Account & Sync'), findsOneWidget);
    expect(find.text('Settings'), findsWidgets);

    await tester.pump(const Duration(milliseconds: 350));
    expect(repository.settings.locale, 'en');
  });
}
