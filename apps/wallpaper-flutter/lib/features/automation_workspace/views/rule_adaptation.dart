import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../editor_catalog.dart';
import 'rule_draft.dart';
import 'rule_labels.dart';

class RuleAdaptationFields extends StatelessWidget {
  const RuleAdaptationFields({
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
    final language = Localizations.localeOf(context).toLanguageTag();
    final unavailable =
        draft.adaptationKey != 'native' &&
        draft.adaptationKey != 'display_default' &&
        !catalog.processingChoices.any(
          (choice) => choice.key == draft.adaptationKey,
        );
    final unavailableLabel = draft.adaptationKey == 'preserved'
        ? l10n.ruleUnknownAdaptation
        : l10n.ruleMissingProcessor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const ValueKey('rule-image-adaptation'),
          initialValue: draft.adaptationKey,
          isExpanded: true,
          borderRadius: BorderRadius.zero,
          elevation: 0,
          decoration: InputDecoration(labelText: l10n.ruleImageAdaptation),
          items: [
            DropdownMenuItem(
              value: 'display_default',
              child: Text(
                l10n.ruleDisplayDefaultAdaptation,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            DropdownMenuItem(
              value: 'native',
              child: Text(
                l10n.ruleNativeAdaptation,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            for (final choice in catalog.processingChoices)
              DropdownMenuItem(
                value: choice.key,
                child: Text(
                  '${choice.label(language)} · ${catalog.processorNames[choice.pluginId] ?? choice.pluginId}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            if (unavailable)
              DropdownMenuItem(
                value: draft.adaptationKey,
                child: Text(unavailableLabel, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (value) {
            if (value != null) {
              draft.adaptationKey = value;
              onChanged();
            }
          },
        ),
        const SizedBox(height: 8),
        Text(
          unavailable ? unavailableLabel : l10n.ruleAdaptationHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (draft.adaptationKey == 'native') ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: const ValueKey('rule-native-placement'),
            initialValue: draft.placement,
            isExpanded: true,
            borderRadius: BorderRadius.zero,
            elevation: 0,
            decoration: InputDecoration(labelText: l10n.placement),
            items: [
              for (final placement in {draft.placement, ...catalog.placements})
                DropdownMenuItem(
                  value: placement,
                  child: Text(rulePlacementLabel(l10n, placement)),
                ),
            ],
            onChanged: (value) {
              if (value != null) {
                draft.placement = value;
                onChanged();
              }
            },
          ),
        ],
      ],
    );
  }
}
