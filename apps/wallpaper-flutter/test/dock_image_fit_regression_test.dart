import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/capabilities/wallpaper_actions.dart';
import 'package:still_desktop/features/library_workspace/views/dock_image_fit.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';

import 'support/wallpaper_presentation_fixture.dart';

class _RecordingActions extends ChangeNotifier implements WallpaperActions {
  _RecordingActions({required this.desktopAssetId});

  final String desktopAssetId;
  final List<({String assetId, String? targetId, String? choiceKey})>
  appliedDesktop = [];

  @override
  WallpaperActionsView get view => WallpaperActionsView(
    targets: const [WallpaperTarget(id: 'test-1', name: 'Display 1')],
    target: const WallpaperTarget(id: 'test-1', name: 'Display 1'),
    canSetDesktop: true,
    canSetLockScreen: false,
    canTargetDisplays: false,
    applyingDesktop: false,
    applyingLockScreen: false,
  );

  @override
  bool isDesktop(WallpaperAsset asset, WallpaperTarget target) =>
      asset.id == desktopAssetId;

  @override
  void selectTarget(WallpaperTarget target) {}

  @override
  Future<void> applyDesktop(
    WallpaperAsset asset, {
    required WallpaperTarget target,
    ImageProcessingChoice? choice,
  }) async {
    appliedDesktop.add((
      assetId: asset.id,
      targetId: target.id,
      choiceKey: choice?.key,
    ));
  }

  @override
  Future<void> applyLockScreen(
    WallpaperAsset asset, {
    ImageProcessingChoice? choice,
  }) async {}

  @override
  Future<void> undoDesktop() async {}

  @override
  Future<void> undoLockScreen() async {}
}

void main() {
  testWidgets(
    'DockImageFitPanel selects fit options without mid-layout crash and keeps footer visible',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final fixture = (await tester.runAsync(() async {
        final created = await WallpaperPresentationFixture.create();
        await created.loadPreviewModes();
        return created;
      }))!;

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: DockImageFitPanel(
                    preview: fixture.state.wallpaperSession.preview,
                    asset: presentationA,
                  ),
                ),
                const Row(
                  key: ValueKey('dock-footer-canary'),
                  children: [Text('Footer Action')],
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('dock-footer-canary')), findsOneWidget);

      final blurOption = find.byKey(ValueKey('image-fit-${blurChoice.key}'));
      expect(blurOption, findsOneWidget);
      await tester.tap(blurOption);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        fixture.state.wallpaperSession.preview.view.choice?.key,
        blurChoice.key,
      );
      expect(find.byKey(const ValueKey('dock-footer-canary')), findsOneWidget);
    },
  );

  testWidgets(
    'save-image-fit-default and reset-image-fit-preview immediately re-apply active desktop wallpaper',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final fixture = (await tester.runAsync(() async {
        final created = await WallpaperPresentationFixture.create();
        await created.loadPreviewModes();
        return created;
      }))!;

      final recordingActions = _RecordingActions(
        desktopAssetId: presentationA.id,
      );

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: DockImageFitPanel(
              preview: fixture.state.wallpaperSession.preview,
              actions: recordingActions,
              asset: presentationA,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(ValueKey('image-fit-${blurChoice.key}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-image-fit-default')));
      await tester.pumpAndSettle();

      expect(fixture.state.wallpaperSession.preview.view.hasOverride, isFalse);
      expect(recordingActions.appliedDesktop, hasLength(1));
      expect(recordingActions.appliedDesktop.last.assetId, presentationA.id);
      expect(recordingActions.appliedDesktop.last.choiceKey, blurChoice.key);

      await tester.tap(find.byKey(ValueKey('image-fit-${naturalChoice.key}')));
      await tester.pumpAndSettle();
      expect(fixture.state.wallpaperSession.preview.view.hasOverride, isTrue);

      await tester.tap(find.byKey(const ValueKey('reset-image-fit-preview')));
      await tester.pumpAndSettle();

      expect(fixture.state.wallpaperSession.preview.view.hasOverride, isFalse);
      expect(recordingActions.appliedDesktop, hasLength(2));
      expect(recordingActions.appliedDesktop.last.assetId, presentationA.id);
      expect(recordingActions.appliedDesktop.last.choiceKey, isNull);
    },
  );
}
