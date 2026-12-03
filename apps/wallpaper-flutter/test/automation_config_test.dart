import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/automation_config.dart';
import 'package:still_desktop/models/rotation_rule.dart';

Map<String, Object?> _policy(String id) => {
  'id': id,
  'name': 'Morning landscape',
  'enabled': true,
  'priority': 4,
  'target_display_ids': ['screen-1', 'screen-2'],
  'triggers': [
    {'type': 'interval_seconds', 'value': 30},
    {'type': 'daily_time', 'value': '09:15'},
    {'type': 'on_wake'},
  ],
  'sources': [
    {'type': 'favorites'},
    {'type': 'subscription', 'value': 'earth-instance'},
  ],
  'selection_mode': 'sequential',
  'avoid_recent_count': 10,
  'placement': 'fit',
  'updated_at': '2026-11-23T01:00:00.000Z',
  'deleted_at': null,
  'adaptation': {'type': 'display_default'},
  'futureSelection': {
    'weights': [2, 5],
  },
};

Map<String, Object?> _configuration() => {
  'schemaVersion': 1,
  'enabled': true,
  'defaultPolicyId': 'default-policy',
  'rules': [_policy('default-policy'), _policy('explicit-policy')],
  'pluginOptions': {
    'example.weighting': {
      'profile': 'balanced',
      'weights': [2, 5],
    },
  },
};

void main() {
  test('round trips advanced metadata and isolates caller-owned JSON', () {
    final input = _configuration();
    final config = AutomationConfig.fromJson(input);
    final expected = _configuration();
    ((input['pluginOptions'] as Map)['example.weighting'] as Map)['profile'] =
        'mutated';
    (input['rules'] as List).clear();
    expect(config.toJson(), expected);

    final exported = config.toJson();
    ((exported['rules'] as List).first as Map)['name'] = 'Mutated export';
    ((exported['pluginOptions'] as Map)['example.weighting']
            as Map)['weights'] =
        <int>[];
    expect(config.toJson(), expected);
    expect(config.defaultPolicy!.rule.id, 'default-policy');
    expect(config.explicitPolicies.single.rule.id, 'explicit-policy');
    expect(() => config.policies.clear(), throwsUnsupportedError);
  });

  test(
    'basic policy edits retain other triggers, sources and plugin metadata',
    () {
      final original = AutomationConfig.fromJson(_configuration());
      final policy = original.defaultPolicy!;
      final edited = original.upsert(
        policy.withRule(
          policy.rule.copyWith(
            name: 'Edited name',
            triggerValue: 120,
            candidateKind: RotationCandidateKind.localLibrary,
          ),
        ),
      );
      final json = edited.defaultPolicy!.toJson();
      expect(json['triggers'], [
        {'type': 'interval_seconds', 'value': 120},
        {'type': 'daily_time', 'value': '09:15'},
        {'type': 'on_wake'},
      ]);
      expect(json['sources'], [
        {'type': 'local_library'},
        {'type': 'subscription', 'value': 'earth-instance'},
      ]);
      expect(json['futureSelection'], policy.toJson()['futureSelection']);
      expect(json['target_display_ids'], ['screen-1', 'screen-2']);
      expect(edited.defaultPolicy!.usesDisplayDefault, isTrue);
      expect(
        edited.toJson()['pluginOptions'],
        original.toJson()['pluginOptions'],
      );
      expect(
        edited.explicitPolicies.single.toJson(),
        original.explicitPolicies.single.toJson(),
      );
      expect(original.defaultPolicy!.rule.triggerValue, 30);
    },
  );

  test(
    'explicit processing and native placement remain distinct policy choices',
    () {
      final config = AutomationConfig.fromJson(_configuration());
      final policy = config.defaultPolicy!;
      final processor = policy.withRule(
        policy.rule.copyWith(
          adaptation: {
            'type': 'processor',
            'plugin_id': 'org.example.enhance',
            'option_id': 'upscale-blur',
          },
        ),
      );
      expect(processor.usesDisplayDefault, isFalse);
      expect(processor.processorChoiceKey, 'org.example.enhance::upscale-blur');
      final native = processor.withRule(
        processor.rule.copyWith(nativePlacement: true, placement: 'center'),
      );
      expect(native.processorChoiceKey, isNull);
      expect(native.usesDisplayDefault, isFalse);
      expect(native.toJson().containsKey('adaptation'), isFalse);
      expect(native.rule.placement, 'center');
      expect(
        native.toJson()['futureSelection'],
        policy.toJson()['futureSelection'],
      );
    },
  );

  test(
    'replacing or removing the default leaves unrelated policies intact',
    () {
      final original = AutomationConfig.fromJson(_configuration());
      final extra = AutomationPolicy.fromJson(_policy('new-default'));
      final replaced = original.withDefaultPolicy(extra);
      expect(replaced.defaultPolicyId, 'new-default');
      expect(replaced.policies, hasLength(3));
      final removed = replaced.remove('new-default');
      expect(removed.defaultPolicyId, isNull);
      expect(
        removed.policies.map((policy) => policy.toJson()),
        original.policies.map((policy) => policy.toJson()),
      );
      expect(
        removed.toJson()['pluginOptions'],
        original.toJson()['pluginOptions'],
      );
    },
  );

  test('resume grace survives unrelated edits and clears only explicitly', () {
    final grace = DateTime.parse('2030-01-01T08:00:30+08:00');
    final original = AutomationConfig.fromJson(_configuration());
    final resumed = original.copyWith(resumeAfter: grace);
    expect(resumed.resumeAfter, DateTime.utc(2030, 1, 1, 0, 0, 30));
    expect(resumed.toJson()['resumeAfter'], '2030-01-01T00:00:30.000Z');
    final edited = resumed.copyWith(enabled: false);
    final reopened = AutomationConfig.fromJson(edited.toJson());
    expect(reopened.resumeAfter, resumed.resumeAfter);
    expect(reopened.copyWith(clearResumeAfter: true).resumeAfter, isNull);
    expect(resumed.resumeAfter, isNotNull);
    expect(
      reopened.toJson()['pluginOptions'],
      original.toJson()['pluginOptions'],
    );
  });

  test('rejects malformed documents without inventing a default policy', () {
    for (final invalid in [
      {..._configuration(), 'schemaVersion': 2},
      {..._configuration(), 'enabled': 'yes'},
      {..._configuration(), 'rules': null},
    ]) {
      expect(() => AutomationConfig.fromJson(invalid), throwsFormatException);
    }
    final empty = AutomationConfig.fromJson({
      'schemaVersion': 1,
      'enabled': false,
      'rules': <Object?>[],
    });
    expect(empty.defaultPolicy, isNull);
    expect(empty.policies, isEmpty);
  });

  test(
    'favoriteWeight defaults to 1, clamps to 1..10, and omits default 1',
    () {
      final policy = AutomationPolicy.fromJson(_policy('p1'));
      expect(policy.rule.favoriteWeight, 1);
      expect(policy.toJson().containsKey('favorite_weight'), isFalse);

      final weighted = policy.withRule(policy.rule.copyWith(favoriteWeight: 5));
      expect(weighted.rule.favoriteWeight, 5);
      expect(weighted.toJson()['favorite_weight'], 5);

      final clamped = RotationRuleRecord.fromJson({
        ..._policy('p2'),
        'favorite_weight': 99,
      });
      expect(clamped.favoriteWeight, 10);

      final reset = weighted.withRule(
        weighted.rule.copyWith(favoriteWeight: 1),
      );
      expect(reset.rule.favoriteWeight, 1);
      expect(reset.toJson().containsKey('favorite_weight'), isFalse);
    },
  );
}
