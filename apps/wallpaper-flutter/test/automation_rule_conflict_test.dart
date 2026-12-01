import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/automation_workspace/editor_catalog.dart';
import 'package:still_desktop/features/automation_workspace/views/workspace_page.dart';
import 'package:still_desktop/l10n/app_localizations.dart';

import 'support/automation_workspace_fixture.dart';

void main() {
  testWidgets(
    'saving an externally edited rule shows a human conflict message and retains input',
    (tester) async {
      final fixture = (await tester.runAsync(
        () => AutomationWorkspaceFixture.create(rules: [workspaceRule()]),
      ))!;
      final workspace = fixture.state.automationWorkspace;
      final catalog = ValueNotifier(
        RuleEditorCatalog(
          displays: [],
          sourceNames: {},
          processingChoices: [],
          processorNames: {},
          placements: {'fill', 'center'},
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        catalog.dispose();
        await tester.runAsync(fixture.close);
      });
      tester.view.physicalSize = const Size(1200, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: AutomationWorkspacePage(
              controller: workspace,
              catalog: catalog,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> press(Finder target) async {
        await tester.ensureVisible(target);
        await tester.runAsync(() async {
          await tester.tap(target);
          await workspace.runtime.idle;
        });
        await tester.pumpAndSettle();
      }

      await press(find.byKey(const ValueKey('edit-rule-policy-1')));
      await tester.enterText(
        find.byKey(const ValueKey('rule-name')),
        'My unsaved photographs',
      );
      await tester.runAsync(() async {
        final latest = fixture.core.automationConfig!;
        final rules = (latest['rules']! as List)
            .map((item) => Map<String, Object?>.from(item as Map))
            .toList();
        rules.single['name'] = 'Changed in another editor';
        fixture.core.replaceExternally({...latest, 'rules': rules});
      });
      await press(find.byKey(const ValueKey('save-rotation-rule')));
      final l10n = AppLocalizations.of(
        tester.element(find.byType(AutomationWorkspacePage)),
      );
      expect(find.text(l10n.ruleChangedElsewhere), findsOneWidget);
      expect(
        find.textContaining('automation_rule_changed_externally'),
        findsNothing,
      );
      expect(
        tester
            .widget<TextFormField>(find.byKey(const ValueKey('rule-name')))
            .controller!
            .text,
        'My unsaved photographs',
      );
      expect(fixture.core.saves, isEmpty);
      expect(
        (fixture.core.automationConfig!['rules']! as List).single['name'],
        'Changed in another editor',
      );
    },
  );
}
