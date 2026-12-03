import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/rotation_rule.dart';
import 'rule_draft.dart';

class RuleSelectionFields extends StatelessWidget {
  const RuleSelectionFields({
    super.key,
    required this.draft,
    required this.onChanged,
    this.showPriority = true,
  });
  final RuleEditorDraft draft;
  final VoidCallback onChanged;
  final bool showPriority;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showPriority) ...[
          Text('${l10n.priority}  ${draft.priority}'),
          Slider(
            value: draft.priority.toDouble(),
            min: min(-20, draft.initial.priority).toDouble(),
            max: max(20, draft.initial.priority).toDouble(),
            divisions: 40,
            onChanged: (value) {
              draft.priority = value.round();
              onChanged();
            },
          ),
          const SizedBox(height: 12),
        ],
        SegmentedButton<RotationSelectionMode>(
          segments: [
            ButtonSegment(
              value: RotationSelectionMode.random,
              label: Text(l10n.random),
              icon: const Icon(Icons.shuffle),
            ),
            ButtonSegment(
              value: RotationSelectionMode.sequential,
              label: Text(l10n.sequential),
              icon: const Icon(Icons.format_list_numbered),
            ),
          ],
          selected: {draft.selection},
          onSelectionChanged: (value) {
            draft.selection = value.single;
            onChanged();
          },
        ),
        const SizedBox(height: 18),
        Text(l10n.avoidRecent(draft.avoidRecent)),
        Slider(
          value: draft.avoidRecent.toDouble(),
          max: max(50, draft.initial.avoidRecentCount).toDouble(),
          divisions: max(50, draft.initial.avoidRecentCount),
          onChanged: (value) {
            draft.avoidRecent = value.round();
            onChanged();
          },
        ),
        if (draft.selection == RotationSelectionMode.random) ...[
          const SizedBox(height: 12),
          Text(
            '${l10n.favoriteRotationWeight}  ${l10n.favoriteRotationWeightValue(draft.favoriteWeight)}',
          ),
          Slider(
            key: const ValueKey('rule-favorite-weight-slider'),
            value: draft.favoriteWeight.toDouble(),
            min: 1,
            max: 10,
            divisions: 9,
            onChanged: (value) {
              draft.favoriteWeight = value.round().clamp(1, 10);
              onChanged();
            },
          ),
        ],
      ],
    );
  }
}
