import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/automation_workspace/editor_catalog.dart';
import 'package:still_desktop/features/automation_workspace/views/rule_draft.dart';
import 'package:still_desktop/models/rotation_rule.dart';

RuleEditorCatalog catalog() => RuleEditorCatalog(
  displays: [],
  sourceNames: {},
  processingChoices: [],
  processorNames: {},
  placements: {'fill', 'center'},
);
RotationRuleRecord initial(Map<String, Object?>? adaptation) =>
    RotationRuleRecord(
      id: 'saved',
      name: '  Original  ',
      enabled: true,
      priority: 99,
      targetDisplayIds: ['offline-b', 'offline-a'],
      triggerKind: RotationTriggerKind.wake,
      triggerValue: null,
      candidateKind: RotationCandidateKind.favorites,
      triggers: const [
        RotationRuleTrigger(RotationTriggerKind.wake),
        RotationRuleTrigger(RotationTriggerKind.interval, 7),
        RotationRuleTrigger(RotationTriggerKind.wake),
      ],
      sources: const [
        RotationRuleSource(RotationCandidateKind.favorites),
        RotationRuleSource(RotationCandidateKind.sourceInstance, 'missing'),
        RotationRuleSource(RotationCandidateKind.favorites),
      ],
      selectionMode: RotationSelectionMode.sequential,
      avoidRecentCount: 70,
      placement: 'center',
      updatedAt: DateTime.utc(2026),
      adaptation: adaptation,
    );
void main() {
  test('trigger extensions follow draft identity after removal and stop at a kind change', () {
    final rule = RotationRuleRecord.fromJson({
      ...initial(null).toJson(),
      'triggers': [
        {'type': 'on_wake', 'extension': 'removed wake'},
        {'type': 'interval_seconds', 'value': 7, 'extension': 'interval'},
        {'type': 'on_wake', 'extension': 'remaining wake'},
      ],
    });
    final draft = RuleEditorDraft(rule);
    addTearDown(draft.dispose);
    draft.triggers.removeAt(0).controller.dispose();
    draft.triggers.first.controller.text = '45';
    expect(draft.candidate(catalog()).toLocalJson()['triggers'], [
      {'type': 'interval_seconds', 'value': 45, 'extension': 'interval'},
      {'type': 'on_wake', 'extension': 'remaining wake'},
    ]);
    draft.triggers.last.kind = RotationTriggerKind.startup;
    expect(draft.candidate(catalog()).toLocalJson()['triggers'], [
      {'type': 'interval_seconds', 'value': 45, 'extension': 'interval'},
      {'type': 'on_startup'},
    ]);
    expect(draft.candidate(catalog()).toJson()['triggers'], [
      {'type': 'interval_seconds', 'value': 45},
      {'type': 'on_startup'},
    ]);
  });

  test('unavailable processor and ordered composite values survive an unrelated name edit', () {
    const adaptation = {
      'type': 'processor',
      'plugin_id': 'missing',
      'option_id': 'custom',
      'future': {'strength': 0.7},
    };
    final draft = RuleEditorDraft(initial(adaptation));
    addTearDown(draft.dispose);
    draft.name.text = 'Renamed';
    final saved = draft.candidate(catalog());
    expect(saved.name, 'Renamed');
    expect(saved.adaptation, adaptation);
    expect(saved.triggers, draft.initial.triggers);
    expect(saved.sources, draft.initial.sources);
    expect(saved.targetDisplayIds, ['offline-b', 'offline-a']);
    expect(saved.priority, 99);
    expect(saved.avoidRecentCount, 70);
  });
  test('unknown adaptation is preserved until an explicit replacement', () {
    const adaptation = {
      'type': 'future-mode',
      'options': {'seam': 3},
    };
    final draft = RuleEditorDraft(initial(adaptation));
    addTearDown(draft.dispose);
    expect(draft.candidate(catalog()).adaptation, adaptation);
    draft.adaptationKey = 'native';
    expect(draft.candidate(catalog()).adaptation, isNull);
    draft.adaptationKey = 'display_default';
    expect(draft.candidate(catalog()).adaptation, {'type': 'display_default'});
  });
  test('native placement remains native and explicit source/target removals are submitted', () {
    final draft = RuleEditorDraft(initial(null));
    addTearDown(draft.dispose);
    draft.targets.remove('offline-b');
    draft.sources.remove(
      const RotationRuleSource(RotationCandidateKind.sourceInstance, 'missing'),
    );
    final saved = draft.candidate(catalog());
    expect(saved.adaptation, isNull);
    expect(saved.placement, 'center');
    expect(saved.name, '  Original  ');
    expect(saved.targetDisplayIds, ['offline-a']);
    expect(saved.sources, [
      const RotationRuleSource(RotationCandidateKind.favorites),
    ]);
  });
}
