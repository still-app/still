import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/rotation_rule.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import '../editor_catalog.dart';
import 'basic_policy_controls.dart';
import 'rule_labels.dart';

/// One list of schedules; the regular schedule is the same editable policy.
class AutomationRuleList extends StatelessWidget {
  const AutomationRuleList({
    super.key,
    required this.controller,
    required this.catalog,
    required this.onEdit,
    required this.onCommand,
  });

  final AutomationWorkspaceController controller;
  final RuleEditorCatalog catalog;
  final ValueChanged<RotationRuleRecord> onEdit;
  final void Function(Future<Object?> Function()) onCommand;

  Future<void> _delete(BuildContext context, RotationRuleRecord rule) async {
    final l10n = context.l10n;
    final confirmed = await showStillConfirmDialog(
      context: context,
      title: l10n.delete,
      content: Text(l10n.deleteRuleConfirm(rule.name)),
      cancelLabel: l10n.cancel,
      confirmLabel: l10n.delete,
      destructive: true,
      confirmKey: const ValueKey('confirm-delete-rule'),
    );
    if (confirmed) await controller.removeRule(rule.id);
  }

  @override
  Widget build(BuildContext context) {
    final view = controller.view, l10n = context.l10n;
    if (!view.coreAvailable) {
      return EmptyPageState(
        icon: Icons.memory_outlined,
        title: l10n.coreUnavailable,
        message: l10n.coreUnavailableHint,
      );
    }
    final basic = view.defaultPolicy;
    final editable = view.available && view.accepting && !view.busy;
    return Column(
      key: const ValueKey('automation-policy-list'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (basic == null)
          TonalSection(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.automationNoDefaultPolicy),
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: const ValueKey('create-default-rotation'),
                  onPressed: editable
                      ? () => onCommand(controller.createDefaultPolicy)
                      : null,
                  icon: const Icon(Icons.add),
                  label: Text(l10n.createDefaultPolicy),
                ),
              ],
            ),
          ),
        for (final rule in [if (basic != null) basic, ...view.rules])
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TonalSection(
              key: ValueKey(
                rule.id == basic?.id
                    ? 'default-policy-${rule.id}'
                    : 'policy-${rule.id}',
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _identity(context, rule, isDefault: rule.id == basic?.id),
                  if (rule.id == basic?.id) ...[
                    const SizedBox(height: 18),
                    BasicPolicyControls(
                      controller: controller,
                      view: view,
                      onCommand: onCommand,
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _identity(
    BuildContext context,
    RotationRuleRecord rule, {
    required bool isDefault,
  }) {
    final view = controller.view, l10n = context.l10n;
    final editable = view.available && view.accepting && !view.busy;
    final actions = Wrap(
      spacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton.icon(
          key: ValueKey('edit-rule-${rule.id}'),
          onPressed: editable ? () => onEdit(rule) : null,
          icon: const Icon(Icons.tune, size: 18),
          label: Text(l10n.automationPolicyDetails),
        ),
        if (!isDefault)
          IconButton(
            key: ValueKey('delete-rule-${rule.id}'),
            tooltip: l10n.delete,
            onPressed: editable
                ? () => onCommand(() => _delete(context, rule))
                : null,
            icon: const Icon(Icons.delete_outline),
          ),
      ],
    );
    final identity = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        StillGlassSwitch(
          key: ValueKey(
            isDefault ? 'basic-rotation-toggle' : 'rule-enabled-${rule.id}',
          ),
          value: rule.enabled,
          onChanged: editable
              ? (value) =>
                    onCommand(() => controller.setRuleEnabled(rule, value))
              : null,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isDefault) ...[
                Text(
                  l10n.basicRotationPolicy,
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: Theme.of(context).colorScheme.primary),
                ),
                const SizedBox(height: 3),
              ],
              Text(rule.name, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                ruleSummary(l10n, rule, {
                  for (final display in catalog.displays)
                    display.id: display.name,
                }, catalog.sourceNames),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth < 620
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                identity,
                Align(alignment: Alignment.centerRight, child: actions),
              ],
            )
          : Row(
              children: [
                Expanded(child: identity),
                const SizedBox(width: 12),
                actions,
              ],
            ),
    );
  }
}
