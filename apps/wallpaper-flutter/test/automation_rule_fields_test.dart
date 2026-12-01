import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/automation_workspace/editor_catalog.dart';
import 'package:still_desktop/features/automation_workspace/views/rule_adaptation.dart';
import 'package:still_desktop/features/automation_workspace/views/rule_candidates.dart';
import 'package:still_desktop/features/automation_workspace/views/rule_draft.dart';
import 'package:still_desktop/features/automation_workspace/views/rule_selection.dart';
import 'package:still_desktop/l10n/app_localizations.dart';
import 'package:still_desktop/models/rotation_rule.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';

RuleEditorDraft draft() => RuleEditorDraft(
  RotationRuleRecord(
    id: 'rule',
    name: 'Morning photographs',
    enabled: true,
    priority: 2,
    targetDisplayIds: ['disconnected-screen'],
    triggerKind: RotationTriggerKind.interval,
    triggerValue: 60,
    candidateKind: RotationCandidateKind.sourceInstance,
    sourceInstanceId: 'missing-source',
    selectionMode: RotationSelectionMode.random,
    avoidRecentCount: 3,
    placement: 'fill',
    updatedAt: DateTime.utc(2026),
    adaptation: const {'type': 'future-mode', 'preserve': true},
  ),
);
RuleEditorCatalog choices() => RuleEditorCatalog(
  displays: const [
    DisplayDescriptor(
      id: 'screen-4k',
      name: 'Studio',
      width: 3840,
      height: 2160,
      scale: 2,
      isPrimary: true,
    ),
    DisplayDescriptor(
      id: 'unknown',
      name: 'Projector',
      width: null,
      height: null,
      scale: 1,
      isPrimary: false,
    ),
    DisplayDescriptor(
      id: 'zero',
      name: 'Unreported',
      scale: 1,
      width: 0,
      height: 1080,
      isPrimary: false,
    ),
  ],
  sourceNames: {'real-instance': 'Landscapes · Bing'},
  processingChoices: [],
  processorNames: {},
  placements: {'fill', 'fit'},
);
Future<void> open(
  WidgetTester tester,
  Widget Function(VoidCallback update) fields, {
  double width = 1200,
  double scale = 1,
}) async {
  tester.view.physicalSize = Size(width, 1200);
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
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(36),
          child: StatefulBuilder(
            builder: (context, setState) => fields(() => setState(() {})),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'physical pixel target and disconnected ID are visible and explicitly removable',
    (tester) async {
      final value = draft();
      addTearDown(value.dispose);
      await open(
        tester,
        (update) =>
            RuleTargets(draft: value, catalog: choices(), onChanged: update),
      );
      expect(find.text('Studio · 3840 × 2160'), findsOneWidget);
      expect(find.text('Projector'), findsOneWidget);
      expect(find.text('Unreported'), findsOneWidget);
      expect(find.textContaining('null'), findsNothing);
      expect(find.textContaining('0 × 1080'), findsNothing);
      expect(find.text('disconnected-screen'), findsOneWidget);
      await press(
        tester,
        find.byKey(
          const ValueKey('rule-disconnected-target-disconnected-screen'),
        ),
      );
      expect(value.targets, isEmpty);
      expect(find.text('disconnected-screen'), findsNothing);
      await press(tester, find.byKey(const ValueKey('rule-target-screen-4k')));
      expect(value.targets, {'screen-4k'});
    },
  );
  testWidgets(
    'source choices use actual instance names and preserve missing references until unchecked',
    (tester) async {
      final value = draft();
      addTearDown(value.dispose);
      await open(
        tester,
        (update) => RuleCandidates(
          draft: value,
          catalog: choices(),
          onChanged: update,
          showError: value.sources.isEmpty,
        ),
      );
      expect(find.text('Landscapes · Bing'), findsOneWidget);
      final missing = find.byKey(
        const ValueKey('rule-source-sourceInstance-missing-source'),
      );
      expect(missing, findsOneWidget);
      expect(tester.widget<CheckboxListTile>(missing).value, true);
      await press(tester, missing);
      expect(value.sources, isEmpty);
      expect(
        find.text('Choose at least one library or source'),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    '520px larger text keeps advanced choice controls bounded and unavailable adaptation intact',
    (tester) async {
      final value = draft();
      addTearDown(value.dispose);
      await open(
        tester,
        (update) => Column(
          children: [
            RuleTargets(draft: value, catalog: choices(), onChanged: update),
            RuleSelectionFields(draft: value, onChanged: update),
            RuleAdaptationFields(
              draft: value,
              catalog: choices(),
              onChanged: update,
            ),
          ],
        ),
        width: 520,
        scale: 1.4,
      );
      expect(tester.takeException(), isNull);
      expect(value.candidate(choices()).adaptation, {
        'type': 'future-mode',
        'preserve': true,
      });
      expect(
        find.text(
          AppLocalizations.of(tester.element(find.byType(RuleAdaptationFields)))
              .ruleUnknownAdaptation,
        ),
        findsWidgets,
      );
    },
  );
}
