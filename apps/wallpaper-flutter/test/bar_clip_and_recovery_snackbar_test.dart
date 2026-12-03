import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/capabilities/wallpaper_actions.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/features/library_workspace/views/dock_image_stage.dart';
import 'package:still_desktop/features/library_workspace/views/library_workspace_page.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';
import 'package:still_desktop/widgets/material_shell.dart';
import 'package:still_desktop/widgets/section_pages.dart';

import 'support/library_presentation_ports.dart';
import 'support/library_workspace_fixture.dart';
import 'support/ui_test_app.dart';
import 'support/wallpaper_presentation_fixture.dart';

class _FailingActions extends LibraryTestActions {
  @override
  Future<void> applyDesktop(
    WallpaperAsset asset, {
    required WallpaperTarget target,
    ImageProcessingChoice? choice,
  }) async {
    throw StateError('desktop_apply_failed_for_test');
  }
}

void main() {
  testWidgets(
    'ambient and dock blur layers and shell section body are clipped so blur never bleeds onto window chrome',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();

      final shell = find.byType(MaterialStillShell);
      expect(shell, findsOneWidget);
      final shellSection = find.byType(StillSectionBody);
      expect(shellSection, findsOneWidget);
      final shellColumn = find.descendant(
        of: shell,
        matching: find.ancestor(
          of: shellSection,
          matching: find.byType(Column),
        ),
      );
      expect(
        find.descendant(
          of: shellColumn.first,
          matching: find.ancestor(
            of: shellSection,
            matching: find.byType(ClipRect),
          ),
        ),
        findsWidgets,
      );

      final pageFinder = find.byType(LibraryWorkspacePage);
      expect(pageFinder, findsOneWidget);
      final pageFilters = find.descendant(
        of: pageFinder,
        matching: find.byType(ImageFiltered),
      );
      expect(pageFilters, findsWidgets);
      for (final element in pageFilters.evaluate()) {
        final hasClipRectInsidePage = find
            .descendant(
              of: pageFinder,
              matching: find.ancestor(
                of: find.byWidget(element.widget),
                matching: find.byType(ClipRect),
              ),
            )
            .evaluate()
            .isNotEmpty;
        expect(hasClipRectInsidePage, isTrue);
      }

      // Open Dock so DockBackgroundBackdrop mounts an additional blurred backdrop.
      await tester.tap(find.byKey(const ValueKey('wallpaper-iceland')));
      await tester.pumpAndSettle();

      final dockBackdrop = find.byType(DockBackgroundBackdrop);
      expect(dockBackdrop, findsOneWidget);
      final dockFilters = find.descendant(
        of: dockBackdrop,
        matching: find.byType(ImageFiltered),
      );
      expect(dockFilters, findsOneWidget);
      expect(
        find.descendant(
          of: dockBackdrop,
          matching: find.ancestor(
            of: dockFilters,
            matching: find.byType(ClipRect),
          ),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'dock presents wallpaper action failures cleanly in a replacing snackbar',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = (await tester.runAsync(WorkspaceFixture.create))!;
      fixture.controller.setView(LibraryView.saved);
      final actions = _FailingActions();
      final preview = LibraryTestPreview();
      addTearDown(actions.dispose);
      addTearDown(preview.dispose);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: Scaffold(
            body: LibraryWorkspacePage(
              controller: fixture.controller,
              actions: actions,
              preview: preview,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('wallpaper-$workspaceAssetId')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('set-desktop-button')));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(
        find.textContaining('desktop_apply_failed_for_test'),
        findsOneWidget,
      );
    },
  );

  test('session recover auto-reconciles prepared transactions so subsequent applyDesktop succeeds without blocking', () async {
    final fixture = await WallpaperPresentationFixture.create();
    final session = fixture.state.wallpaperSession;
    final prepared = await WallpaperTransactionStore(bridge: fixture.core)
        .prepare({
          'operation_id': WallpaperTransactionStore.newOperationId(),
          'kind': 'desktop',
          'driver_identity': 'adapter:presentation',
          'asset_id': presentationB.id,
          'targets': [
            {
              'display_id': 'test-2',
              'image_path': presentationB.assetPath,
              'placement': 'fill',
            },
          ],
        });

    await expectLater(session.recover(), completes);
    expect(session.operations.transactions.hasPending, isFalse);
    final reconciled = await WallpaperTransactionStore(bridge: fixture.core)
        .get(prepared.operationId);
    expect(reconciled?.state, WallpaperTransactionState.abandoned);

    await expectLater(
      session.applyDesktop(
        presentationB,
        target: const WallpaperTarget(
          id: 'test-2',
          name: 'Second physical display',
        ),
      ),
      completes,
    );
    expect(session.history.entries, hasLength(1));
    expect(session.history.entries.single.success, isTrue);
  });

  testWidgets(
    'dock updates resolution and fileSize immediately when selectedAsset upgrades in place',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final core = WorkspaceCore();
      core.records = [
        {
          ...core.records.single,
          'width': 1080,
          'height': 810,
          'metadata': {
            'source_instance_id': null,
            'download.bytes': 199985,
            'download.is_preview': true,
          },
        },
      ];
      final fixture = (await tester.runAsync(
        () => WorkspaceFixture.create(backend: core),
      ))!;
      fixture.controller.setView(LibraryView.saved);
      final actions = LibraryTestActions();
      final preview = LibraryTestPreview();
      addTearDown(actions.dispose);
      addTearDown(preview.dispose);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: Scaffold(
            body: LibraryWorkspacePage(
              controller: fixture.controller,
              actions: actions,
              preview: preview,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('wallpaper-$workspaceAssetId')),
      );
      await tester.pumpAndSettle();

      expect(find.text('1080 × 810'), findsOneWidget);
      expect(find.text('195 KB'), findsOneWidget);

      core.records = [
        {
          ...core.records.single,
          'width': 2560,
          'height': 1920,
          'metadata': {
            'source_instance_id': null,
            'download.bytes': 2 * 1024 * 1024,
          },
        },
      ];
      await tester.runAsync(fixture.controller.refreshSources);
      await tester.pumpAndSettle();

      expect(find.text('2560 × 1920'), findsOneWidget);
      expect(find.text('2.0 MB'), findsOneWidget);
      expect(find.text('1080 × 810'), findsNothing);
    },
  );
}
