import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/pages/page_components.dart';

class AutomationPolicyPreview extends StatelessWidget {
  const AutomationPolicyPreview({
    super.key,
    required this.document,
    required this.displayNames,
  });
  final Map<String, Object?> document;
  final Map<String, String> displayNames;

  String _reason(AppLocalizations l10n, Map decision) =>
      switch (decision['reason']) {
        'automation_paused' => l10n.automationDecisionPaused,
        'policy_disabled' => l10n.automationDecisionDisabled,
        'not_due' => l10n.automationDecisionNotDue,
        'overridden' => l10n.automationDecisionOverridden,
        'display_not_available' => l10n.automationDecisionDisplayUnavailable,
        'no_candidate' => l10n.automationDecisionNoCandidate,
        'selected' => l10n.automationDecisionSelected(
          (decision['candidateCount'] as num?)?.toInt() ?? 0,
        ),
        _ => l10n.automationDecisionUnknown,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context);
    final decisions = (document['decisions'] as List? ?? const [])
        .whereType<Map>()
        .toList();
    final actions = (document['actions'] as List? ?? const []).whereType<Map>();
    final titles = {
      for (final action in actions) action['ruleId']: action['title'],
    };
    return Column(
      key: const ValueKey('automation-policy-preview'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.automationPreviewTitle, style: theme.textTheme.titleSmall),
        const SizedBox(height: 6),
        Text(l10n.automationPreviewHint, style: theme.textTheme.bodySmall),
        const SizedBox(height: 12),
        if (decisions.isEmpty)
          Text(l10n.automationPreviewEmpty)
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: ListView.separated(
              shrinkWrap: true,
              primary: false,
              itemCount: decisions.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final decision = decisions[index];
                final ids = (decision['displayIds'] as List? ?? const [])
                    .whereType<String>();
                final displays = ids
                    .map((id) => displayNames[id] ?? id)
                    .join(', ');
                final title = titles[decision['ruleId']];
                return TonalSection(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        decision['name']?.toString() ?? '',
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      Text(_reason(l10n, decision)),
                      if (decision['reason'] == 'selected' &&
                          title is String &&
                          title.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(l10n.automationSelectedImage(title)),
                      ],
                      if (decision['reason'] == 'selected' ||
                          ids.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          displays.isEmpty ? l10n.allDisplays : displays,
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
