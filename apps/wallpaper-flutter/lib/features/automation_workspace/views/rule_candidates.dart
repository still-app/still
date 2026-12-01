import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/rotation_rule.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/pages/page_components.dart';
import '../editor_catalog.dart';
import 'rule_draft.dart';

class RuleCandidates extends StatelessWidget {
  const RuleCandidates({
    super.key,
    required this.draft,
    required this.catalog,
    required this.onChanged,
    required this.showError,
  });
  final RuleEditorDraft draft;
  final RuleEditorCatalog catalog;
  final VoidCallback onChanged;
  final bool showError;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget source(RotationRuleSource value, String label) => CheckboxListTile(
      key: ValueKey(
        'rule-source-${value.kind.name}-${value.instanceId ?? "all"}',
      ),
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(label),
      value: draft.sources.contains(value),
      onChanged: (selected) {
        selected == true
            ? draft.sources.add(value)
            : draft.sources.remove(value);
        onChanged();
      },
    );
    return TonalSection(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.candidateRange,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          source(
            const RotationRuleSource(RotationCandidateKind.localLibrary),
            l10n.candidateLocal,
          ),
          source(
            const RotationRuleSource(RotationCandidateKind.favorites),
            l10n.candidateFavorites,
          ),
          for (final entry in catalog.sourceNames.entries)
            source(
              RotationRuleSource(
                RotationCandidateKind.sourceInstance,
                entry.key,
              ),
              entry.value,
            ),
          for (final value in draft.sources.where(
            (value) =>
                value.kind == RotationCandidateKind.sourceInstance &&
                !catalog.sourceNames.containsKey(value.instanceId),
          ))
            source(value, l10n.ruleMissingSource(value.instanceId!)),
          if (showError)
            Text(
              l10n.ruleChooseSource,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    );
  }
}

class RuleTargets extends StatelessWidget {
  const RuleTargets({
    super.key,
    required this.draft,
    required this.catalog,
    required this.onChanged,
  });
  final RuleEditorDraft draft;
  final RuleEditorCatalog catalog;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final connected = catalog.displays.map((d) => d.id).toSet();
    return TonalSection(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.targetDisplays,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          Text(
            l10n.allConnectedDisplays,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          if (catalog.displays.isEmpty) Text(l10n.allDisplays),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              for (final display in catalog.displays)
                FilterChip(
                  avatar: const SizedBox.square(dimension: 20),
                  avatarBorder: const StillSelectionMarkBorder(),
                  key: ValueKey('rule-target-${display.id}'),
                  label: Text(switch ((display.width, display.height)) {
                    (final int width, final int height)
                        when width > 0 && height > 0 =>
                      '${display.name} · $width × $height',
                    _ => display.name,
                  }),
                  selected: draft.targets.contains(display.id),
                  onSelected: (selected) {
                    selected
                        ? draft.targets.add(display.id)
                        : draft.targets.remove(display.id);
                    onChanged();
                  },
                ),
            ],
          ),
          for (final id in draft.targets.difference(connected))
            CheckboxListTile(
              key: ValueKey('rule-disconnected-target-$id'),
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.disconnectedDisplay),
              subtitle: Text(id, maxLines: 2, overflow: TextOverflow.ellipsis),
              value: true,
              onChanged: (_) {
                draft.targets.remove(id);
                onChanged();
              },
            ),
        ],
      ),
    );
  }
}
