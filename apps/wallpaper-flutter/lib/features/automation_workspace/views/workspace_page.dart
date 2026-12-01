import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/rotation_rule.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import '../editor_catalog.dart';
import 'rule_editor.dart';
import 'rule_labels.dart';
import 'rule_list.dart';

/// One workspace for automatic wallpaper schedules and their shared document.
class AutomationWorkspacePage extends StatefulWidget {
  const AutomationWorkspacePage({
    super.key,
    required this.controller,
    required this.catalog,
    this.configurationPanel,
    this.extensions,
  });

  final AutomationWorkspaceController controller;
  final ValueListenable<RuleEditorCatalog> catalog;
  final WidgetBuilder? configurationPanel, extensions;

  @override
  State<AutomationWorkspacePage> createState() =>
      _AutomationWorkspacePageState();
}

class _AutomationWorkspacePageState extends State<AutomationWorkspacePage> {
  RotationRuleRecord? _editing, _baseline;
  String? _error;

  void _edit(RotationRuleRecord rule, {bool creating = false}) => setState(() {
    _editing = rule;
    _baseline = creating ? null : rule;
    _error = null;
  });

  void _close() => setState(() {
    _editing = null;
    _baseline = null;
  });

  Future<void> _run(Future<Object?> Function() action) async {
    if (_error != null) setState(() => _error = null);
    try {
      await action();
    } catch (failure) {
      if (mounted) setState(() => _error = failure.toString());
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.controller, widget.catalog]),
    builder: (context, _) {
      final view = widget.controller.view, l10n = context.l10n;
      final editing = _editing;
      final editable = view.available && view.accepting && !view.busy;
      return PageFrame(
        pageKey: 'page-automation',
        title: l10n.automationTitle,
        description: l10n.automationDescription,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _playback(context),
            const SizedBox(height: 18),
            if (editing != null) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('back-to-rules'),
                  onPressed: view.busy ? null : _close,
                  icon: const Icon(Icons.arrow_back),
                  label: Text(l10n.backToRules),
                ),
              ),
              const SizedBox(height: 12),
              AutomationRuleEditor(
                key: ValueKey('rule-editor-${editing.id}'),
                controller: widget.controller,
                catalog: widget.catalog,
                initial: editing,
                showPriority: editing.id != view.defaultPolicy?.id,
                baseline: _baseline,
                onSaved: _close,
              ),
            ] else ...[
              if (_error ?? view.error case final error?) ...[
                SelectableText(
                  ruleErrorLabel(l10n, error),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                const SizedBox(height: 12),
              ],
              AutomationRuleList(
                controller: widget.controller,
                catalog: widget.catalog.value,
                onEdit: _edit,
                onCommand: _run,
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IconButton(
                      tooltip: l10n.refresh,
                      onPressed: editable
                          ? () => _run(widget.controller.refreshRules)
                          : null,
                      icon: view.busy
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh),
                    ),
                    FilledButton.icon(
                      key: const ValueKey('new-rotation-rule'),
                      onPressed: editable
                          ? () => _edit(
                              widget.controller.newRule(),
                              creating: true,
                            )
                          : null,
                      icon: const Icon(Icons.add, size: 20),
                      label: Text(l10n.newRule),
                    ),
                  ],
                ),
              ),
              if (widget.configurationPanel case final panel?) ...[
                const SizedBox(height: 20),
                panel(context),
              ],
              if (widget.extensions case final extensions?) extensions(context),
            ],
          ],
        ),
      );
    },
  );

  Widget _playback(BuildContext context) {
    final view = widget.controller.view, l10n = context.l10n;
    final toggle = StillGlassSwitchListTile(
      key: const ValueKey('rotation-toggle'),
      contentPadding: EdgeInsets.zero,
      secondary: view.applying
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(view.enabled ? Icons.pause : Icons.play_arrow, size: 28),
      title: Text(l10n.automaticWallpaperChanges),
      subtitle: Text(
        view.enabled
            ? l10n.automationEnabledPolicies(view.enabledPolicyCount)
            : l10n.automationPaused,
      ),
      value: view.enabled,
      // Pause reaches the sole runtime even during an older save/apply.
      onChanged: view.accepting && (view.enabled || view.available)
          ? (value) => _run(() => widget.controller.setEnabled(value))
          : null,
    );
    final next = FilledButton.icon(
      key: const ValueKey('rotate-now-button'),
      onPressed:
          view.available &&
              view.accepting &&
              view.defaultPolicy != null &&
              !view.busy &&
              !view.applying
          ? () => _run(widget.controller.rotateNow)
          : null,
      icon: const Icon(Icons.skip_next),
      label: Text(l10n.rotateNow),
    );
    return TonalSection(
      child: LayoutBuilder(
        builder: (context, constraints) => constraints.maxWidth < 640
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [toggle, const SizedBox(height: 12), next],
              )
            : Row(
                children: [
                  Expanded(child: toggle),
                  const SizedBox(width: 24),
                  next,
                ],
              ),
      ),
    );
  }
}
