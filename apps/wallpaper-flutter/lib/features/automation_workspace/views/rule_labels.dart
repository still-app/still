import '../../../l10n/l10n.dart';
import '../../../models/rotation_rule.dart';

String ruleSummary(
  AppLocalizations l10n,
  RotationRuleRecord rule,
  Map<String, String> displayNames,
  Map<String, String> sourceNames,
) {
  final triggers = rule.triggers
      .map((trigger) {
        final suffix = switch (trigger.kind) {
          RotationTriggerKind.interval =>
            ' ${l10n.secondsValue(trigger.value as int)}',
          RotationTriggerKind.dailyTime => ' ${trigger.value}',
          _ => '',
        };
        return '${ruleTriggerLabel(l10n, trigger.kind)}$suffix';
      })
      .join(' / ');
  final candidates = rule.sources
      .map(
        (source) => switch (source.kind) {
          RotationCandidateKind.localLibrary => l10n.candidateLocal,
          RotationCandidateKind.favorites => l10n.candidateFavorites,
          RotationCandidateKind.sourceInstance =>
            sourceNames[source.instanceId] ??
                l10n.ruleMissingSource(source.instanceId!),
        },
      )
      .join(', ');
  final targets = rule.targetDisplayIds.isEmpty
      ? l10n.allDisplays
      : rule.targetDisplayIds
            .map((id) => displayNames[id] ?? l10n.disconnectedDisplay)
            .join(', ');
  return '$triggers · $candidates · $targets';
}

String ruleTriggerLabel(AppLocalizations l10n, RotationTriggerKind kind) =>
    switch (kind) {
      RotationTriggerKind.interval => l10n.triggerInterval,
      RotationTriggerKind.dailyTime => l10n.triggerDaily,
      RotationTriggerKind.startup => l10n.triggerStartup,
      RotationTriggerKind.wake => l10n.triggerWake,
      RotationTriggerKind.displayConnected => l10n.triggerDisplay,
    };

String rulePlacementLabel(AppLocalizations l10n, String placement) =>
    switch (placement) {
      'fit' => l10n.fitContain,
      'center' => l10n.fitCenter,
      'stretch' => l10n.fitStretch,
      'tile' => l10n.fitTile,
      _ => l10n.fitFill,
    };

/// Only known editing conflicts have a product message; other failures retain
/// their actual diagnostic text.
String ruleErrorLabel(AppLocalizations l10n, Object error) {
  final message = error.toString();
  if (message.contains('automation_rule_changed_externally'))
    return l10n.ruleChangedElsewhere;
  if (message.contains('automation_rule_removed_externally'))
    return l10n.ruleRemovedElsewhere;
  if (message.contains('automation_rule_already_exists'))
    return l10n.ruleAlreadyExists;
  return message;
}
