import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/rotation_rule.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import '../editor_catalog.dart';
import 'rule_adaptation.dart';
import 'rule_candidates.dart';
import 'rule_draft.dart';
import 'rule_labels.dart';
import 'rule_selection.dart';
import 'rule_triggers.dart';

class AutomationRuleEditor extends StatefulWidget {
  const AutomationRuleEditor({
    super.key,
    required this.controller,
    required this.catalog,
    required this.initial,
    required this.baseline,
    required this.onSaved,
    this.showPriority = true,
  });
  final AutomationWorkspaceController controller;
  final ValueListenable<RuleEditorCatalog> catalog;
  final RotationRuleRecord initial;
  final RotationRuleRecord? baseline;
  final VoidCallback onSaved;
  final bool showPriority;
  @override
  State<AutomationRuleEditor> createState() => _AutomationRuleEditorState();
}

class _AutomationRuleEditorState extends State<AutomationRuleEditor> {
  final _form = GlobalKey<FormState>();
  late final RuleEditorDraft _draft = RuleEditorDraft(widget.initial);
  bool _submitted = false;
  String? _commandError;
  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  Future<void> _save() async {
    setState(() {
      _submitted = true;
      _commandError = null;
    });
    if (!(_form.currentState?.validate() ?? false) || _draft.sources.isEmpty)
      return;
    try {
      final saved = await widget.controller.saveRule(
        _draft.candidate(widget.catalog.value),
        baseline: widget.baseline,
      );
      if (saved && mounted) widget.onSaved();
    } catch (error) {
      if (mounted) setState(() => _commandError = error.toString());
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.controller, widget.catalog]),
    builder: (context, _) {
      final view = widget.controller.view,
          catalog = widget.catalog.value,
          l10n = context.l10n;
      final enabled = view.accepting && !view.busy;
      return Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // One draft survives catalog refreshes, busy state and failed writes.
            ExcludeFocus(
              excluding: !enabled,
              child: AbsorbPointer(
                absorbing: !enabled,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TonalSection(
                      child: Column(
                        children: [
                          TextFormField(
                            key: const ValueKey('rule-name'),
                            controller: _draft.name,
                            decoration: InputDecoration(
                              labelText: l10n.ruleName,
                            ),
                            maxLength: 120,
                            validator: (value) =>
                                value == null || value.trim().isEmpty
                                ? l10n.ruleName
                                : null,
                          ),
                          StillGlassSwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.ruleEnabled),
                            value: _draft.enabled,
                            onChanged: (value) {
                              _draft.enabled = value;
                              _changed();
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final triggers = _triggers(context);
                        final sources = RuleCandidates(
                          draft: _draft,
                          catalog: catalog,
                          onChanged: _changed,
                          showError: _submitted && _draft.sources.isEmpty,
                        );
                        return constraints.maxWidth < 720
                            ? Column(
                                children: [
                                  triggers,
                                  const SizedBox(height: 12),
                                  sources,
                                ],
                              )
                            : Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(child: triggers),
                                  const SizedBox(width: 12),
                                  Expanded(child: sources),
                                ],
                              );
                      },
                    ),
                    const SizedBox(height: 12),
                    RuleTargets(
                      draft: _draft,
                      catalog: catalog,
                      onChanged: _changed,
                    ),
                    const SizedBox(height: 12),
                    TonalSection(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          RuleSelectionFields(
                            showPriority: widget.showPriority,
                            draft: _draft,
                            onChanged: _changed,
                          ),
                          const SizedBox(height: 12),
                          RuleAdaptationFields(
                            draft: _draft,
                            catalog: catalog,
                            onChanged: _changed,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_commandError ?? view.error case final error?) ...[
              const SizedBox(height: 12),
              TonalSection(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.rulesOperationFailed,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SelectableText(ruleErrorLabel(l10n, error)),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                key: const ValueKey('save-rotation-rule'),
                onPressed: enabled ? _save : null,
                icon: view.busy
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
                label: Text(l10n.saveRule),
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _triggers(BuildContext context) {
    final l10n = context.l10n;
    return TonalSection(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.trigger, style: Theme.of(context).textTheme.titleSmall),
          Text(
            l10n.ruleAnyTrigger,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _draft.triggers.length; i++) ...[
            RuleTriggerFields(
              key: ObjectKey(_draft.triggers[i]),
              draft: _draft.triggers[i],
              index: i,
              onChanged: _changed,
              onRemove: _draft.triggers.length <= 1
                  ? null
                  : () {
                      final removed = _draft.triggers.removeAt(i);
                      removed.controller.dispose();
                      _changed();
                    },
            ),
            const SizedBox(height: 14),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('add-rule-trigger'),
              onPressed: () {
                _draft.triggers.add(
                  RuleTriggerDraft(
                    const RotationRuleTrigger(RotationTriggerKind.wake),
                  ),
                );
                _changed();
              },
              icon: const Icon(Icons.add, size: 18),
              label: Text(l10n.ruleAddTrigger),
            ),
          ),
        ],
      ),
    );
  }
}
