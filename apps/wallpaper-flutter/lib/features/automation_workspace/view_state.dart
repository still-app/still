import 'package:flutter/foundation.dart';

import '../../models/rotation_rule.dart';

@immutable
class AutomationWorkspaceView {
  AutomationWorkspaceView({
    required this.coreAvailable,
    required this.available,
    required this.accepting,
    required this.busy,
    required this.applying,
    required this.enabled,
    required this.enabledPolicyCount,
    required this.defaultPolicy,
    required this.interval,
    required this.favoritesOnly,
    required this.shuffle,
    this.favoriteWeight = 1,
    required this.sourcesEditable,
    required Iterable<RotationRuleRecord> rules,
    required this.error,
  }) : rules = List.unmodifiable(rules);
  final bool coreAvailable, available, accepting, busy, applying, enabled;
  final int enabledPolicyCount, favoriteWeight;
  final RotationRuleRecord? defaultPolicy;
  final Duration interval;
  final bool favoritesOnly, shuffle, sourcesEditable;
  final List<RotationRuleRecord> rules;
  final String? error;
}
