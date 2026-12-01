import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/automation_workspace/controller.dart';
import 'package:still_desktop/features/automation_workspace/editor_catalog.dart';
import 'package:still_desktop/features/automation_workspace/views/workspace_page.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/services/automation_controller.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';
import 'package:still_desktop/widgets/still_glass_switch.dart';

import 'support/ui_test_core.dart';

void main() {
  testWidgets(
    'master pause stays available while an older edit and native operation are busy',
    (tester) async {
      final f = await _Fixture.create(tester, enabled: true);
      final nativeGate = Completer<void>();
      final native = f.runtime.execution.run(
        WallpaperExecutionKind.automatic,
        (_) => nativeGate.future,
      );
      f.core.saveGate = Completer<void>();
      final editing = f.workspace.setInterval(const Duration(seconds: 60));
      await tester.pumpWidget(
        _app(
          AutomationWorkspacePage(controller: f.workspace, catalog: _catalog()),
        ),
      );
      await tester.pump();
      expect(f.workspace.view.busy, isTrue);
      expect(f.workspace.view.applying, isTrue);
      final master = find.byKey(const ValueKey('rotation-toggle'));
      expect(
        tester.widget<StillGlassSwitchListTile>(master).onChanged,
        isNotNull,
      );
      await tester.tap(master);
      await tester.pump();
      expect(
        f.workspace.view.enabled,
        isFalse,
        reason: 'Latest pause reaches runtime before old I/O finishes',
      );
      f.core.saveGate!.complete();
      nativeGate.complete();
      await tester.pumpAndSettle();
      await editing;
      await native;
      expect(f.runtime.config!.enabled, isFalse);
    },
  );

  testWidgets(
    'maintenance disables new commands while preserving contribution slots',
    (tester) async {
      final f = await _Fixture.create(tester);
      var suspended = false;
      unawaited(f.workspace.suspend().then((_) => suspended = true));
      for (var i = 0; i < 50 && !suspended; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(suspended, isTrue);
      await tester.pumpWidget(
        _app(
          AutomationWorkspacePage(
            controller: f.workspace,
            catalog: _catalog(),
            configurationPanel: (_) => const Text('Shared draft editor'),
            extensions: (_) => const Text('Rotation contribution'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<StillGlassSwitchListTile>(
              find.byKey(const ValueKey('rotation-toggle')),
            )
            .onChanged,
        isNull,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('rotate-now-button')),
            )
            .onPressed,
        isNull,
      );
      expect(find.text('Shared draft editor'), findsOneWidget);
      expect(find.text('Rotation contribution'), findsOneWidget);
      expect(f.runtime.config!.enabled, isFalse);
    },
  );

  testWidgets(
    'narrow rotation view with large functional type has no overflow',
    (tester) async {
      final f = await _Fixture.create(tester);
      tester.view.physicalSize = const Size(480, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        _app(
          MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
            child: AutomationWorkspacePage(
              controller: f.workspace,
              catalog: _catalog(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('custom-rotation-interval')),
        findsOneWidget,
      );
    },
  );
}

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

class _GateCore extends MemoryCoreBridge {
  Completer<void>? saveGate;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'save_automation' &&
        saveGate != null &&
        !saveGate!.isCompleted)
      await saveGate!.future;
    return super.request(operation, arguments);
  }
}

class _Fixture {
  _Fixture(this.core, this.runtime, this.workspace);
  final _GateCore core;
  final AutomationController runtime;
  final AutomationWorkspaceController workspace;
  static Future<_Fixture> create(
    WidgetTester tester, {
    bool enabled = false,
  }) async {
    final root = Directory.systemTemp.createTempSync('still-rotation-view-');
    final core = _GateCore();
    final runtime = AutomationController(
      core: core,
      configurationPath: '${root.path}/automation.json',
      displayIds: () => ['physical-screen'],
      applyAction: (_, _) async {},
    );
    final workspace = AutomationWorkspaceController(
      runtime: runtime,
      newId: () => '00000000-0000-4000-8000-000000000099',
      persistState: () {},
      persistSettings: () {},
    );
    workspace.restoreLegacy(enabled: enabled);
    await workspace.initialize();
    addTearDown(() {
      workspace.dispose();
      root.deleteSync(recursive: true);
    });
    return _Fixture(core, runtime, workspace);
  }
}

ValueNotifier<RuleEditorCatalog> _catalog() {
  final catalog = ValueNotifier(
    RuleEditorCatalog(
      displays: const [],
      sourceNames: const {},
      processingChoices: const [],
      processorNames: const {},
      placements: const {'fill', 'center'},
    ),
  );
  addTearDown(catalog.dispose);
  return catalog;
}
