import 'dart:convert';

import 'rotation_rule.dart';

Map<String, Object?> _copy(Map<String, Object?> value) =>
    (jsonDecode(jsonEncode(value)) as Map).cast<String, Object?>();

/// The core validates this document before returning or committing it. Keep
/// its complete JSON so editing one basic field cannot erase advanced options.
class AutomationConfig {
  AutomationConfig.fromJson(Map<String, Object?> value) : _json = _copy(value) {
    if (_json['schemaVersion'] != 1 ||
        _json['enabled'] is! bool ||
        _json['rules'] is! List) {
      throw const FormatException('Invalid automation configuration');
    }
    policies = List.unmodifiable(
      (_json['rules'] as List).map(
        (item) =>
            AutomationPolicy.fromJson((item as Map).cast<String, Object?>()),
      ),
    );
  }

  final Map<String, Object?> _json;
  late final List<AutomationPolicy> policies;
  bool get enabled => _json['enabled']! as bool;
  DateTime? get resumeAfter =>
      DateTime.tryParse(_json['resumeAfter']?.toString() ?? '');
  String? get defaultPolicyId => _json['defaultPolicyId'] as String?;
  AutomationPolicy? get defaultPolicy =>
      policies.where((policy) => policy.rule.id == defaultPolicyId).firstOrNull;
  List<AutomationPolicy> get explicitPolicies => policies
      .where((policy) => policy.rule.id != defaultPolicyId)
      .toList(growable: false);

  AutomationConfig copyWith({
    bool? enabled,
    DateTime? resumeAfter,
    bool clearResumeAfter = false,
    List<AutomationPolicy>? policies,
  }) => AutomationConfig.fromJson({
    ..._json,
    if (enabled != null) 'enabled': enabled,
    if (clearResumeAfter)
      'resumeAfter': null
    else if (resumeAfter != null)
      'resumeAfter': resumeAfter.toUtc().toIso8601String(),
    if (policies != null)
      'rules': policies.map((policy) => policy.toJson()).toList(),
  });

  AutomationConfig upsert(AutomationPolicy policy) {
    final found = policies.any((value) => value.rule.id == policy.rule.id);
    return copyWith(
      policies: [
        for (final value in policies)
          value.rule.id == policy.rule.id ? policy : value,
        if (!found) policy,
      ],
    );
  }

  AutomationConfig remove(String id) => AutomationConfig.fromJson({
    ...toJson(),
    if (defaultPolicyId == id) 'defaultPolicyId': null,
    'rules': policies
        .where((policy) => policy.rule.id != id)
        .map((policy) => policy.toJson())
        .toList(),
  });

  AutomationConfig withDefaultPolicy(AutomationPolicy policy) =>
      AutomationConfig.fromJson({
        ...upsert(policy).toJson(),
        'defaultPolicyId': policy.rule.id,
      });

  Map<String, Object?> toJson() => _copy(_json);
}

class AutomationPolicy {
  AutomationPolicy.fromJson(Map<String, Object?> value)
    : _json = _copy(value),
      rule = RotationRuleRecord.fromJson(value);

  final Map<String, Object?> _json;
  final RotationRuleRecord rule;
  bool get usesDisplayDefault =>
      (_json['adaptation'] as Map?)?['type'] == 'display_default';
  String? get processorChoiceKey {
    final adaptation = _json['adaptation'];
    if (adaptation is! Map || adaptation['type'] != 'processor') return null;
    return '${adaptation['plugin_id']}::${adaptation['option_id']}';
  }

  AutomationPolicy withRule(RotationRuleRecord value) {
    final json = {..._json, ...value.toLocalJson()};
    if (value.adaptation == null) json.remove('adaptation');
    if (value.favoriteWeight <= 1) json.remove('favorite_weight');
    return AutomationPolicy.fromJson(json);
  }

  Map<String, Object?> toJson() => _copy(_json);
}

class AutomationDocument {
  AutomationDocument.fromJson(Map<String, Object?> json)
    : config = AutomationConfig.fromJson(
        (json['config'] as Map).cast<String, Object?>(),
      ),
      revision = json['revision']! as String;
  final AutomationConfig config;
  final String revision;
}
