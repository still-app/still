import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/capabilities/wallpaper_actions.dart';
import 'package:still_desktop/features/library_workspace/views/dock_footer_bar.dart';
import 'package:still_desktop/features/library_workspace/views/dock_reading_pane.dart';
import 'package:still_desktop/l10n/app_localizations.dart';

import '../fixtures/wallpapers.dart';
import 'library_presentation_fixture.dart';
import 'library_presentation_ports.dart';
import 'ui_test_core.dart';

class _TimedActions extends LibraryTestActions {
  int? seconds;
  bool applying = false;

  void update({int? seconds, bool applying = false}) {
    this.seconds = seconds;
    this.applying = applying;
    notifyListeners();
  }

  @override
  WallpaperActionsView get view => WallpaperActionsView(
    canSetDesktop: true,
    canTargetDisplays: true,
    applyingDesktop: applying,
    desktopUndo: seconds == null ? null : WallpaperUndoState(seconds: seconds!),
  );
}

void registerDockFooterLayoutTests(Iterable<Locale> locales) {
  for (final locale in locales) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'Dock actions stay anchored in $locale at text scale $scale',
        (tester) async {
          tester.view.physicalSize = const Size(1400, 1000);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final fixture = (await tester.runAsync(
            () => LibraryPresentationFixture.create(
              core: MemoryCoreBridge(),
              assets: demoWallpapers,
            ),
          ))!;
          fixture.controller.select(demoWallpapers.first.id);
          fixture.preview.enabled = true;
          final actions = _TimedActions();
          final panel = ValueNotifier<DockPanel?>(null);
          final widthNotifier = ValueNotifier<double>(380.0);
          addTearDown(actions.dispose);
          addTearDown(panel.dispose);
          addTearDown(widthNotifier.dispose);

          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                ...GlobalMaterialLocalizations.delegates,
              ],
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: Scaffold(
                body: Center(
                  child: ValueListenableBuilder<double>(
                    valueListenable: widthNotifier,
                    builder: (context, width, _) => SizedBox(
                      width: width,
                      child: DockFooterBar(
                        controller: fixture.controller,
                        actions: actions,
                        preview: fixture.preview,
                        panelListenable: panel,
                        wide: width >= 650,
                        onTogglePanel: (value) => panel.value = value,
                        onClosePanel: () => panel.value = null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          // Include widths close to wrapping boundaries, and a narrow window.
          for (final width in [380.0, 650.0, 820.0, 1100.0]) {
            actions.update();
            widthNotifier.value = width;
            await tester.pumpAndSettle();
            final layoutError = tester.takeException();
            expect(
              layoutError,
              isNull,
              reason: 'initial width=$width scale=$scale',
            );
            final buttons = [
              'image-fit-button',
              'undo-desktop-button',
              'set-desktop-button',
              'display-target-button',
            ];
            final initial = {
              for (final key in buttons)
                key: tester.getRect(find.byKey(ValueKey(key))),
            };
            for (final seconds in [6, 5, 1, null]) {
              actions.update(seconds: seconds);
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
              for (final key in buttons) {
                expect(
                  tester.getRect(find.byKey(ValueKey(key))),
                  initial[key],
                  reason:
                      '$locale scale=$scale width=$width seconds=$seconds $key',
                );
              }
            }
            actions.update(applying: true);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            for (final key in buttons) {
              expect(
                tester.getRect(find.byKey(ValueKey(key))),
                initial[key],
                reason: '$locale scale=$scale width=$width applying $key',
              );
            }
          }
        },
      );
    }
  }
}
