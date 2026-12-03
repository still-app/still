import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/features/library_workspace/presentation/slots.dart';
import 'package:still_desktop/features/library_workspace/views/library_workspace_page.dart';
import 'package:still_desktop/l10n/app_localizations.dart';

import 'support/library_presentation_ports.dart';
import 'support/library_workspace_fixture.dart';

Future<
  ({
    WorkspaceFixture fixture,
    LibraryTestActions actions,
    LibraryTestPreview preview,
  })
>
mount(
  WidgetTester tester, {
  LibraryTestPreview? preview,
  LibraryPresentationSlots slots = const LibraryPresentationSlots(),
  Size size = const Size(1180, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final fixture = (await tester.runAsync(WorkspaceFixture.create))!;
  fixture.controller.setView(LibraryView.saved);
  final actions = LibraryTestActions();
  final processing = preview ?? LibraryTestPreview();
  addTearDown(actions.dispose);
  addTearDown(processing.dispose);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: LibraryWorkspacePage(
          controller: fixture.controller,
          actions: actions,
          preview: processing,
          slots: slots,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (fixture: fixture, actions: actions, preview: processing);
}

void main() {
  testWidgets(
    'queries stay with their library view and dock edits use library metadata',
    (tester) async {
      final app = await mount(tester);
      final controller = app.fixture.controller;
      await tester.enterText(
        find.byKey(const ValueKey('local-library-search')),
        'No matching photo',
      );
      await tester.pumpAndSettle();
      expect(controller.view.visible, isEmpty);
      controller.setView(LibraryView.home);
      await tester.pumpAndSettle();
      expect(controller.view.query.search, isEmpty);
      controller.setView(LibraryView.saved);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('local-library-search')),
            )
            .controller!
            .text,
        'No matching photo',
      );
      await tester.enterText(
        find.byKey(const ValueKey('local-library-search')),
        '',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('wallpaper-$workspaceAssetId')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Source story'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('edit-image-information')));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('metadata-title')),
        'My local title',
      );
      await tester.tap(find.byKey(const ValueKey('metadata-save')));
      await tester.pumpAndSettle();
      expect(controller.view.selected!.title, 'My local title');
      expect(controller.view.selected!.description, 'Source story');
      expect(app.actions.calls, isEmpty);
      expect(
        find.byKey(const ValueKey('guide-frame-$workspaceAssetId')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('dock-position-indicator')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'target picker cancels safely and applying passes the explicit asset and physical target',
    (tester) async {
      final app = await mount(tester);
      app.fixture.controller.select(workspaceAssetId);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-target-button')));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(app.actions.target, firstTarget);
      expect(app.actions.calls, isEmpty);
      await tester.tap(find.byKey(const ValueKey('display-target-button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('display-target-2')),
      );
      await tester.tap(find.byKey(const ValueKey('display-target-2')));
      await tester.pumpAndSettle();
      expect(app.actions.target, secondTarget);
      await tester.tap(find.byKey(const ValueKey('set-desktop-button')));
      await tester.pumpAndSettle();
      expect(app.actions.calls.single, (
        asset: workspaceAssetId,
        target: 'monitor-two',
        choice: null,
      ));
    },
  );

  testWidgets(
    'preview progress does not restart rendering and cancellation uses its own capability',
    (tester) async {
      final preview = LibraryTestPreview()..enabled = true;
      final app = await mount(tester, preview: preview);
      app.fixture.controller.select(workspaceAssetId);
      await tester.pumpAndSettle();
      preview.pending = Completer<String?>();
      await tester.tap(find.byKey(const ValueKey('image-fit-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(preview.renders, 1);
      expect(preview.calls.single, (
        asset: workspaceAssetId,
        target: 'monitor-one',
      ));
      preview.progress = .5;
      preview.notifyListeners();
      await tester.pump();
      expect(preview.renders, 1);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(preview.cancelled, isTrue);
      final pending = preview.pending!;
      preview.pending = null;
      pending.complete(app.fixture.controller.view.selected!.assetPath);
      await tester.pumpAndSettle();
      expect(find.text('Original'), findsOneWidget);
      expect(app.actions.calls, isEmpty);
    },
  );

  testWidgets(
    'narrow scaled dock keeps original reading and generic contributions without overflow',
    (tester) async {
      final app = await mount(
        tester,
        size: const Size(520, 760),
        slots: LibraryPresentationSlots(
          storyBody: (context, asset, original) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [const Text('Extension reading'), original],
          ),
          sourceBadge: (context, asset) => const Text('Archive badge'),
        ),
      );
      tester.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      app.fixture.controller.select(workspaceAssetId);
      await tester.pumpAndSettle();
      expect(find.text('Source story'), findsOneWidget);
      expect(find.text('Extension reading'), findsOneWidget);
      expect(find.text('Archive badge'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('wallpaper-detail-glass')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'fit mode panel renders live stage frame, keeps preview mounted on switch, and saves display default',
    (tester) async {
      final preview = LibraryTestPreview()..enabled = true;
      final app = await mount(tester, preview: preview);
      app.fixture.controller.select(workspaceAssetId);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('image-fit-button')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(ValueKey(('dock-fit-stage-frame', fitChoice.id))),
        findsOneWidget,
      );
      await tester.tap(find.byKey(ValueKey('image-fit-${fitChoice.key}')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('save-image-fit-default')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('save-image-fit-default')));
      await tester.pumpAndSettle();

      expect(preview.savedDefault?.key, fitChoice.key);
      expect(preview.view.hasOverride, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
