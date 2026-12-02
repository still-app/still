import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import 'ui_test_app.dart';

Future<void> runRuthlessLayoutSweep(
  WidgetTester tester,
  List<Size> viewports,
) async {
  addTearDown(() {
    tester.binding.setSurfaceSize(null);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });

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
        shell.state.library.select(shell.state.library.view.visible.first.id);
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
}
