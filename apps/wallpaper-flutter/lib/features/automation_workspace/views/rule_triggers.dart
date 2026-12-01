import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/rotation_rule.dart';
import '../../../widgets/still_form_action.dart';
import 'rule_labels.dart';

class RuleTriggerDraft {
  RuleTriggerDraft(RotationRuleTrigger trigger)
    : initial = trigger,
      kind = trigger.kind,
      controller = TextEditingController(text: trigger.value?.toString() ?? '');
  final RotationRuleTrigger initial;
  RotationTriggerKind kind;
  final TextEditingController controller;
  RotationRuleTrigger get value => initial.copyWith(
    kind: kind,
    value: switch (kind) {
      RotationTriggerKind.interval => int.parse(controller.text.trim()),
      RotationTriggerKind.dailyTime => controller.text.trim(),
      _ => null,
    },
  );
}

class RuleTriggerFields extends StatelessWidget {
  const RuleTriggerFields({
    super.key,
    required this.draft,
    required this.index,
    required this.onChanged,
    required this.onRemove,
  });
  final RuleTriggerDraft draft;
  final int index;
  final VoidCallback onChanged;
  final VoidCallback? onRemove;
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<RotationTriggerKind>(
                key: ValueKey(
                  index == 0 ? 'rule-trigger' : 'rule-trigger-$index',
                ),
                initialValue: draft.kind,
                isExpanded: true,
                borderRadius: BorderRadius.zero,
                elevation: 0,
                decoration: InputDecoration(labelText: l10n.trigger),
                items: [
                  for (final kind in RotationTriggerKind.values)
                    DropdownMenuItem(
                      value: kind,
                      child: Text(
                        ruleTriggerLabel(l10n, kind),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  draft.kind = value;
                  draft.controller.text = value == RotationTriggerKind.dailyTime
                      ? '09:00'
                      : '1800';
                  onChanged();
                },
              ),
            ),
            StillFormAction(
              child: IconButton(
                tooltip: l10n.delete,
                onPressed: onRemove,
                icon: const Icon(Icons.close, size: 18),
              ),
            ),
          ],
        ),
        if (draft.kind == RotationTriggerKind.interval ||
            draft.kind == RotationTriggerKind.dailyTime) ...[
          const SizedBox(height: 14),
          TextFormField(
            key: ValueKey(
              index == 0 ? 'rule-trigger-value' : 'rule-trigger-value-$index',
            ),
            controller: draft.controller,
            decoration: InputDecoration(
              labelText: draft.kind == RotationTriggerKind.dailyTime
                  ? l10n.dailyTime
                  : l10n.intervalSeconds,
            ),
            keyboardType: draft.kind == RotationTriggerKind.interval
                ? TextInputType.number
                : TextInputType.datetime,
            validator: (value) {
              final text = value?.trim() ?? '';
              if (draft.kind == RotationTriggerKind.dailyTime) {
                return RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$').hasMatch(text)
                    ? null
                    : l10n.dailyTime;
              }
              final seconds = int.tryParse(text);
              return seconds != null && seconds >= 5
                  ? null
                  : l10n.intervalSeconds;
            },
          ),
        ],
      ],
    );
  }
}
