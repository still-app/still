import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../models/rotation_rule.dart';
import '../editor_catalog.dart';
import 'rule_triggers.dart';

/// Transient form input. The workspace owns persisted configuration and conflict
/// checks; this draft never serializes or stores the automation document.
class RuleEditorDraft {
  RuleEditorDraft(this.initial)
    : name = TextEditingController(text: initial.name),
      triggers = initial.triggers.map(RuleTriggerDraft.new).toList(),
      sources = initial.sources.toSet(),
      targets = initial.targetDisplayIds.toSet(),
      enabled = initial.enabled,
      priority = initial.priority,
      selection = initial.selectionMode,
      avoidRecent = initial.avoidRecentCount,
      favoriteWeight = initial.favoriteWeight,
      placement = initial.placement,
      adaptationKey = adaptationFor(initial);

  final RotationRuleRecord initial;
  final TextEditingController name;
  final List<RuleTriggerDraft> triggers;
  final Set<RotationRuleSource> sources;
  final Set<String> targets;
  bool enabled;
  int priority, avoidRecent, favoriteWeight;
  RotationSelectionMode selection;
  String placement, adaptationKey;

  static String adaptationFor(RotationRuleRecord rule) =>
      rule.adaptation == null
      ? 'native'
      : switch (rule.adaptation!['type']) {
          'display_default' => 'display_default',
          'processor' =>
            '${rule.adaptation!['plugin_id']}::${rule.adaptation!['option_id']}',
          _ => 'preserved',
        };

  RotationRuleRecord candidate(RuleEditorCatalog catalog) {
    final adaptationChanged = adaptationKey != adaptationFor(initial);
    final processor = catalog.processingChoices
        .where((choice) => choice.key == adaptationKey)
        .firstOrNull;
    final values = triggers.map((draft) => draft.value).toList();
    return initial.copyWith(
      name: name.text == initial.name ? null : name.text.trim(),
      enabled: enabled,
      priority: priority,
      targetDisplayIds: setEquals(targets, initial.targetDisplayIds.toSet())
          ? null
          : targets.toList(),
      triggers: listEquals(values, initial.triggers) ? null : values,
      sources: setEquals(sources, initial.sources.toSet())
          ? null
          : sources.toList(),
      selectionMode: selection,
      avoidRecentCount: avoidRecent,
      favoriteWeight: favoriteWeight,
      placement: placement,
      adaptation: !adaptationChanged
          ? null
          : adaptationKey == 'display_default'
          ? const {'type': 'display_default'}
          : processor == null
          ? null
          : {
              'type': 'processor',
              'plugin_id': processor.pluginId,
              'option_id': processor.id,
            },
      nativePlacement: adaptationChanged && adaptationKey == 'native',
    );
  }

  void dispose() {
    name.dispose();
    for (final trigger in triggers) {
      trigger.controller.dispose();
    }
  }
}
