import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/automation_workspace/configuration_draft.dart';
import 'package:still_desktop/features/automation_workspace/views/configuration_panel.dart';
import 'package:still_desktop/l10n/app_localizations.dart';
import 'package:still_desktop/models/automation_config.dart';
import 'package:still_desktop/services/automation_configuration_files.dart';
import 'package:still_desktop/services/automation_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';

const original = '{"schemaVersion":1,"enabled":false,"rules":[]}';
const draft = '{"schemaVersion":1,"enabled":true,"rules":[]}';

class _Controller extends AutomationController {
  _Controller()
    : super(
        core: const UnavailableCoreBridge(),
        configurationPath: '/test/automation.json',
        displayIds: () => ['screen-1'],
        applyAction: (_, _) async {},
      );

  String source = original, sourceRevision = 'revision-1';
  String? savedSource, savedRevision, previewSource;
  bool failSave = false;
  int saves = 0, previews = 0, restores = 0;
  Completer<Map<String, Object?>>? previewCompletion;

  @override
  AutomationConfig get config => AutomationConfig.fromJson({
    'schemaVersion': 1,
    'enabled': false,
    'rules': <Object?>[],
  });
  @override
  String get revision => sourceRevision;
  @override
  Future<bool> reload({bool schedule = true}) async => true;
  @override
  Future<({String text, String revision})> readEditingSource() async =>
      (text: source, revision: sourceRevision);
  @override
  Future<bool> applyJson(
    String text, {
    required String expectedRevision,
  }) async {
    saves++;
    savedSource = text;
    savedRevision = expectedRevision;
    if (failSave || expectedRevision != sourceRevision) {
      error = 'Configuration changed since it was read';
      notifyListeners();
      return false;
    }
    source = text;
    sourceRevision = 'revision-saved';
    error = null;
    notifyListeners();
    return true;
  }

  @override
  Future<Map<String, Object?>> previewJson(
    String text, {
    String event = 'timer',
  }) async {
    previews++;
    previewSource = text;
    return previewCompletion?.future ??
        {
          'actions': [
            {'ruleId': 'policy-1', 'title': 'Ocean'},
          ],
          'decisions': [
            {
              'ruleId': 'policy-1',
              'name': 'Morning',
              'reason': 'selected',
              'displayIds': ['screen-1'],
              'candidateCount': 4,
            },
          ],
        };
  }

  @override
  Future<bool> restoreLastValid() async {
    restores++;
    source = original;
    sourceRevision = 'revision-restored';
    error = null;
    notifyListeners();
    return true;
  }

  void externalChange() {
    sourceRevision = 'revision-external';
    notifyListeners();
  }
}

class _Files implements AutomationConfigurationFiles {
  String? exported;
  @override
  Future<ImportedAutomationSource?> importJson({required String title}) async =>
      const ImportedAutomationSource(path: '/import.json', text: draft);
  @override
  Future<String?> exportJson(String source, {required String title}) async {
    exported = source;
    return '/export.json';
  }
}

Future<void> openPanel(
  WidgetTester tester,
  _Controller controller, {
  _Files? files,
  double width = 1000,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final draftController = AutomationConfigurationDraft(
    controller: controller,
    files: files,
  );
  addTearDown(draftController.dispose);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: AutomationConfigurationPanel(
            draft: draftController,
            displayNames: const {'screen-1': 'Main display'},
          ),
        ),
      ),
    ),
  );
  await tester.tap(
    find.byKey(const ValueKey('automation-configuration-expand')),
  );
  await tester.pumpAndSettle();
}

String editorText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const ValueKey('automation-json-editor')))
    .controller!
    .text;

Future<void> press(WidgetTester tester, String key) async {
  final target = find.byKey(ValueKey(key));
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('reopening a clean editor reads external configuration changes', (
    tester,
  ) async {
    final controller = _Controller();
    addTearDown(controller.dispose);
    await openPanel(tester, controller);
    final expansion = find.byKey(
      const ValueKey('automation-configuration-expand'),
    );
    await tester.tap(expansion);
    await tester.pumpAndSettle();
    controller.source = draft;
    controller.externalChange();
    await tester.pump();
    await tester.tap(expansion);
    await tester.pumpAndSettle();
    expect(editorText(tester), draft);
    expect(controller.saves, 0);
  });
  testWidgets('narrow layout supports large functional text without overflow', (
    tester,
  ) async {
    final controller = _Controller();
    addTearDown(controller.dispose);
    await openPanel(tester, controller, width: 460, textScale: 1.5);
    await press(tester, 'automation-preview');
    expect(find.text('Image: Ocean'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('retains draft and captured revision after external updates', (
    tester,
  ) async {
    final controller = _Controller();
    addTearDown(controller.dispose);
    await openPanel(tester, controller);
    await tester.enterText(
      find.byKey(const ValueKey('automation-json-editor')),
      draft,
    );
    controller.externalChange();
    await tester.pump();
    expect(editorText(tester), draft);
    expect(find.textContaining('Your draft is preserved'), findsOneWidget);
    await press(tester, 'automation-save');
    expect(controller.savedSource, draft);
    expect(controller.savedRevision, 'revision-1');
    expect(editorText(tester), draft);
    expect(controller.source, original);
    expect(find.textContaining('Configuration changed since'), findsOneWidget);
    await press(tester, 'automation-reload');
    expect(editorText(tester), original);
  });

  testWidgets('preview reads draft without saving and shows selected image', (
    tester,
  ) async {
    final controller = _Controller();
    addTearDown(controller.dispose);
    await openPanel(tester, controller);
    await tester.enterText(
      find.byKey(const ValueKey('automation-json-editor')),
      draft,
    );
    await press(tester, 'automation-preview');
    expect(controller.previewSource, draft);
    expect(controller.saves, 0);
    expect(controller.source, original);
    expect(find.text('Image: Ocean'), findsOneWidget);
    expect(find.text('Main display'), findsOneWidget);
    expect(editorText(tester), draft);
  });

  testWidgets('editing while preview runs discards its stale result', (
    tester,
  ) async {
    final controller = _Controller()
      ..previewCompletion = Completer<Map<String, Object?>>();
    addTearDown(controller.dispose);
    await openPanel(tester, controller);
    await tester.ensureVisible(
      find.byKey(const ValueKey('automation-preview')),
    );
    await tester.tap(find.byKey(const ValueKey('automation-preview')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('automation-json-editor')),
      draft,
    );
    controller.previewCompletion!.complete({'decisions': <Object?>[]});
    await tester.pumpAndSettle();
    expect(editorText(tester), draft);
    expect(
      find.byKey(const ValueKey('automation-policy-preview')),
      findsNothing,
    );
    expect(controller.saves, 0);
  });

  testWidgets('import and export remain drafts until explicit save', (
    tester,
  ) async {
    final controller = _Controller(), files = _Files();
    addTearDown(controller.dispose);
    await openPanel(tester, controller, files: files);
    await press(tester, 'automation-import');
    expect(editorText(tester), draft);
    expect(controller.saves, 0);
    await press(tester, 'automation-export');
    expect(files.exported, draft);
    expect(controller.saves, 0);
    await press(tester, 'automation-save');
    expect(controller.saves, 1);
    expect(controller.savedRevision, 'revision-1');
    expect(controller.source, draft);
    expect(editorText(tester), draft);
  });

  testWidgets(
    'malformed source can be edited and recovery replaces the draft',
    (tester) async {
      final controller = _Controller()
        ..source = '{broken'
        ..error = 'Invalid JSON';
      addTearDown(controller.dispose);
      await openPanel(tester, controller);
      expect(editorText(tester), '{broken');
      await tester.enterText(
        find.byKey(const ValueKey('automation-json-editor')),
        draft,
      );
      await press(tester, 'automation-restore');
      expect(controller.restores, 1);
      expect(editorText(tester), original);
      expect(controller.saves, 0);
      expect(find.text('Valid configuration restored'), findsOneWidget);
    },
  );
}
