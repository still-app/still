import '../../models/automation_config.dart';
import '../../models/rotation_rule.dart';

/// Edit the canonical raw policy. Basic controls must preserve other triggers,
/// advanced fields and opaque keys, including keys within unchanged lists.
AutomationPolicy editBasicPolicy(
  AutomationPolicy policy, {
  int? intervalSeconds,
  bool? favoritesOnly,
  bool? shuffle,
  int? favoriteWeight,
}) {
  final json = policy.toJson();
  if (intervalSeconds != null) {
    final triggers = List<Object?>.of(json['triggers']! as List);
    final index = triggers.indexWhere(
      (value) => (value as Map)['type'] == 'interval_seconds',
    );
    if (index < 0) {
      triggers.insert(0, {
        'type': 'interval_seconds',
        'value': intervalSeconds,
      });
    } else {
      triggers[index] = {
        ...Map<String, Object?>.from(triggers[index]! as Map),
        'value': intervalSeconds,
      };
    }
    json['triggers'] = triggers;
  }
  if (favoritesOnly != null &&
      basicSourcesEditable(policy.rule) &&
      (policy.rule.candidateKind == RotationCandidateKind.favorites) !=
          favoritesOnly) {
    json['sources'] = [
      {'type': favoritesOnly ? 'favorites' : 'local_library'},
    ];
  }
  if (shuffle != null)
    json['selection_mode'] = shuffle ? 'random' : 'sequential';
  if (favoriteWeight != null) {
    final clamped = favoriteWeight.clamp(1, 10);
    if (clamped == 1) {
      json.remove('favorite_weight');
    } else {
      json['favorite_weight'] = clamped;
    }
  }
  json['updated_at'] = DateTime.now().toUtc().toIso8601String();
  return AutomationPolicy.fromJson(json);
}

bool basicSourcesEditable(RotationRuleRecord rule) =>
    rule.sources.length == 1 &&
    const {
      RotationCandidateKind.localLibrary,
      RotationCandidateKind.favorites,
    }.contains(rule.sources.single.kind);

/// The baseline is the rule actually opened by the user. Unedited fields use
/// the latest canonical values; conflicting edits remain an unsaved draft.
AutomationPolicy mergeRuleEdit({
  required AutomationPolicy? latest,
  required RotationRuleRecord edited,
  required RotationRuleRecord? baseline,
}) {
  final after = edited.toLocalJson();
  if (baseline == null) {
    if (latest != null) throw StateError('automation_rule_already_exists');
    return AutomationPolicy.fromJson({
      ...after,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
  }
  if (latest == null) throw StateError('automation_rule_removed_externally');
  if (baseline.id != edited.id || latest.rule.id != edited.id)
    throw StateError('automation_rule_identity_changed');
  final before = baseline.toLocalJson();
  final current = latest.rule.toLocalJson();
  final result = latest.toJson();
  for (final key in {...before.keys, ...after.keys}) {
    if (const {'id', 'updated_at', 'deleted_at'}.contains(key) ||
        _same(before[key], after[key]))
      continue;
    if (!_same(before[key], current[key]) && !_same(after[key], current[key]))
      throw StateError('automation_rule_changed_externally:$key');
    if (after.containsKey(key)) {
      result[key] = after[key];
    } else {
      result.remove(key);
    }
  }
  result['updated_at'] = DateTime.now().toUtc().toIso8601String();
  return AutomationPolicy.fromJson(result);
}

bool _same(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map)
    return a.length == b.length &&
        a.keys.every((key) => b.containsKey(key) && _same(a[key], b[key]));
  if (a is List && b is List)
    return a.length == b.length &&
        Iterable<int>.generate(a.length).every((i) => _same(a[i], b[i]));
  return a == b;
}
