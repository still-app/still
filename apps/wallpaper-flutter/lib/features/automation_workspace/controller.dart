import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/automation_config.dart';
import '../../models/rotation_rule.dart';
import '../../services/automation_configuration_files.dart';
import '../../services/automation_controller.dart';
import 'configuration_draft.dart';
import 'legacy_preferences.dart';
import 'policy_edits.dart';
import 'view_state.dart';

export 'legacy_preferences.dart';
export 'view_state.dart';

/// Owns automation editing and its legacy migration inputs. The injected
/// runtime remains the sole policy document, timer and native execution queue.
final class AutomationWorkspaceController extends ChangeNotifier {
  AutomationWorkspaceController({
    required this.runtime,
    required this.newId,
    required this.persistState,
    required this.persistSettings,
    Map<String, String> Function()? displayAliases,
    AutomationConfigurationFiles? files,
  }) : _displayAliases = displayAliases ?? _noAliases {
    configurationDraft = AutomationConfigurationDraft(
      controller: runtime,
      files: files,
    );
    runtime.addListener(_changed);
  }
  final AutomationController runtime;
  final String Function() newId;
  final VoidCallback persistState, persistSettings;
  final Map<String, String> Function() _displayAliases;
  late final AutomationConfigurationDraft configurationDraft;
  LegacyRotationPreferences _legacy = const LegacyRotationPreferences();
  final Set<Future<void>> _pending = {};
  bool _editing = false, _accepting = true, _disposed = false;
  String? _error;
  DateTime? _lastWakeAt;
  static Map<String, String> _noAliases() => const {};
  LegacyRotationPreferences get legacy => _legacy;

  AutomationWorkspaceView get view {
    final config = runtime.config;
    final basic = config?.defaultPolicy?.rule;
    final interval = basic?.triggers
        .where((value) => value.kind == RotationTriggerKind.interval)
        .firstOrNull
        ?.value;
    return AutomationWorkspaceView(
      coreAvailable: runtime.core.available,
      available: _accepting && runtime.available,
      accepting: _accepting && runtime.accepting && !_disposed,
      busy: _editing,
      applying: runtime.applying,
      enabled: config == null ? _legacy.enabled : runtime.enabled,
      enabledPolicyCount:
          config?.policies.where((value) => value.rule.enabled).length ?? 0,
      defaultPolicy: basic,
      interval: interval is num
          ? Duration(seconds: interval.toInt())
          : _legacy.interval,
      favoritesOnly: basic?.sources.length == 1
          ? basic!.sources.single.kind == RotationCandidateKind.favorites
          : config == null && _legacy.favoritesOnly,
      shuffle:
          basic?.selectionMode == RotationSelectionMode.random ||
          config == null && _legacy.shuffle,
      favoriteWeight: basic?.favoriteWeight ?? _legacy.favoriteWeight,
      sourcesEditable: basic != null && basicSourcesEditable(basic),
      rules: config?.explicitPolicies.map((value) => value.rule) ?? const [],
      error: _error ?? runtime.error,
    );
  }

  void restoreLegacy({
    bool? enabled,
    Duration? interval,
    bool? favoritesOnly,
    bool? shuffle,
  }) {
    _legacy = _legacy.copyWith(
      enabled: enabled,
      interval: interval,
      favoritesOnly: favoritesOnly,
      shuffle: shuffle,
    );
    _changed();
  }

  void noteManualPause() {
    _legacy = _legacy.copyWith(enabled: false);
    persistState();
    _changed();
  }

  Future<void> initialize() async {
    await runtime.initialize(_legacy.migration);
    if (runtime.config != null) await refreshRules();
  }

  Future<T> _track<T>(Future<T> operation) {
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending.add(settled);
    unawaited(settled.whenComplete(() => _pending.remove(settled)));
    return operation;
  }

  Future<bool> _edit(Future<bool> Function() operation) {
    if (!view.accepting || !runtime.core.available || _editing)
      return Future.value(false);
    return _track(() async {
      _editing = true;
      _error = null;
      _changed();
      try {
        final saved = await operation();
        if (!saved) _error = runtime.error ?? 'automation_save_failed';
        return saved;
      } catch (failure) {
        _error = failure.toString();
        return false;
      } finally {
        _editing = false;
        _changed();
      }
    }());
  }

  /// Master intents must reach the runtime immediately, even while an older
  /// editor save or native operation is in flight. It owns supersession.
  Future<bool> setEnabled(bool enabled) {
    if (!view.accepting) return Future.value(false);
    return _track(runtime.setEnabled(enabled, startImmediately: true));
  }

  Future<void> rotateNow() {
    if (!view.accepting) return Future.value();
    return _track(runtime.rotateNow());
  }

  Future<bool> _basic({
    int? intervalSeconds,
    bool? favoritesOnly,
    bool? shuffle,
    int? favoriteWeight,
  }) => _edit(
    () => runtime.update((config) {
      final basic = config.defaultPolicy;
      if (basic == null) throw StateError('default_rotation_policy_missing');
      return config.upsert(
        editBasicPolicy(
          basic,
          intervalSeconds: intervalSeconds,
          favoritesOnly: favoritesOnly,
          shuffle: shuffle,
          favoriteWeight: favoriteWeight,
        ),
      );
    }),
  );

  Future<bool> setInterval(Duration value) async {
    if (!view.accepting || value.inSeconds < 5) return false;
    if (runtime.config != null) return _basic(intervalSeconds: value.inSeconds);
    _legacy = _legacy.copyWith(interval: value);
    persistSettings();
    _changed();
    return true;
  }

  Future<bool> setFavoritesOnly(bool value) async {
    if (!view.accepting) return false;
    if (runtime.config != null)
      return view.sourcesEditable ? _basic(favoritesOnly: value) : false;
    _legacy = _legacy.copyWith(favoritesOnly: value);
    persistSettings();
    _changed();
    return true;
  }

  Future<bool> setShuffle(bool value) async {
    if (!view.accepting) return false;
    if (runtime.config != null) return _basic(shuffle: value);
    _legacy = _legacy.copyWith(shuffle: value);
    persistSettings();
    _changed();
    return true;
  }

  Future<bool> setFavoriteWeight(int value) async {
    if (!view.accepting) return false;
    final clamped = value.clamp(1, 10);
    if (runtime.config != null) return _basic(favoriteWeight: clamped);
    _legacy = _legacy.copyWith(favoriteWeight: clamped);
    persistSettings();
    _changed();
    return true;
  }

  RotationRuleRecord newRule() {
    final rules = view.rules;
    return RotationRuleRecord(
      id: newId(),
      name: '',
      enabled: true,
      priority: rules.isEmpty
          ? 0
          : rules.map((rule) => rule.priority).reduce((a, b) => a > b ? a : b) +
                1,
      targetDisplayIds: const [],
      triggerKind: RotationTriggerKind.interval,
      triggerValue: 1800,
      candidateKind: RotationCandidateKind.localLibrary,
      selectionMode: RotationSelectionMode.random,
      avoidRecentCount: 10,
      placement: 'fill',
      adaptation: const {'type': 'display_default'},
      updatedAt: DateTime.now().toUtc(),
    );
  }

  Future<bool> createDefaultPolicy() => _edit(
    () => runtime.update((config) {
      if (config.defaultPolicy != null) return config;
      return config.withDefaultPolicy(
        AutomationPolicy.fromJson(
          newRule()
              .copyWith(
                name: 'Default rotation',
                priority: -2147483648,
                triggerValue: _legacy.interval.inSeconds,
                avoidRecentCount: 1,
              )
              .toJson(),
        ),
      );
    }),
  );

  Future<bool> saveRule(
    RotationRuleRecord rule, {
    RotationRuleRecord? baseline,
  }) {
    if (rule.name.trim().isEmpty) return Future.value(false);
    final opened =
        baseline ??
        runtime.config?.policies
            .where((value) => value.rule.id == rule.id)
            .firstOrNull
            ?.rule;
    return _edit(
      () => runtime.update((config) {
        final latest = config.policies
            .where((value) => value.rule.id == rule.id)
            .firstOrNull;
        // Both regular and additional schedules edit the existing raw policy;
        // upsert preserves the document's defaultPolicyId and extension data.
        return config.upsert(
          mergeRuleEdit(latest: latest, edited: rule, baseline: opened),
        );
      }),
    );
  }

  Future<bool> setRuleEnabled(RotationRuleRecord rule, bool enabled) =>
      saveRule(rule.copyWith(enabled: enabled), baseline: rule);
  Future<bool> removeRule(String id) => _edit(
    () => runtime.update((config) {
      if (id == config.defaultPolicyId)
        throw StateError('default_policy_is_not_an_explicit_rule');
      return config.remove(id);
    }),
  );

  Future<bool> refreshRules() => _edit(() async {
    if (!await runtime.reload(schedule: false)) return false;
    final aliases = _displayAliases();
    if (!runtime.config!.policies.any(
      (policy) => policy.rule.targetDisplayIds.any(aliases.containsKey),
    ))
      return true;
    return runtime.update(
      (latest) => latest.copyWith(
        policies: [
          for (final policy in latest.policies)
            AutomationPolicy.fromJson({
              ...policy.toJson(),
              'target_display_ids': [
                for (final id in policy.rule.targetDisplayIds)
                  aliases[id] ?? id,
              ],
            }),
        ],
      ),
    );
  });

  Future<void> handleWake() async {
    if (!view.accepting || !runtime.core.available) return;
    final now = DateTime.now();
    if (_lastWakeAt case final previous?
        when now.difference(previous) < const Duration(seconds: 5))
      return;
    _lastWakeAt = now;
    await runtime.reload(schedule: false);
    await runtime.event('wake', scheduleNext: false);
    await runtime.event('timer');
  }

  /// Sync decodes its envelope outside this domain; these are canonical edits.
  Future<void> applyRemoteRule({
    required String id,
    required bool deleted,
    Map<String, Object?>? payload,
  }) async {
    if (!view.accepting || !runtime.core.available)
      throw StateError('Local rule core is unavailable');
    final saved = await runtime.update((config) {
      if (id == config.defaultPolicyId)
        throw const FormatException(
          'The local default policy is not a shared rule',
        );
      if (deleted) return config.remove(id);
      if (payload == null || payload['id'] != id)
        throw const FormatException('Invalid rotation rule payload');
      final existing = config.policies
          .where((policy) => policy.rule.id == id)
          .firstOrNull;
      final normalized = <String, Object?>{
        ...payload,
        'target_display_ids':
            existing?.rule.targetDisplayIds ?? const <String>[],
      };
      return config.upsert(AutomationPolicy.fromJson(normalized));
    });
    if (!saved) throw StateError(runtime.error ?? 'automation_save_failed');
  }

  Future<void> applySharedPreferences({
    int? intervalSeconds,
    bool? favoritesOnly,
    bool? shuffle,
    int? favoriteWeight,
  }) async {
    if (!view.accepting)
      throw StateError('Automation is paused for maintenance');
    final seconds =
        intervalSeconds != null &&
            intervalSeconds >= 5 &&
            intervalSeconds <= 86400
        ? intervalSeconds
        : null;
    final weight =
        favoriteWeight != null && favoriteWeight >= 1 && favoriteWeight <= 10
        ? favoriteWeight
        : null;
    if (seconds == null &&
        favoritesOnly == null &&
        shuffle == null &&
        weight == null)
      return;
    if (runtime.config == null && !runtime.core.available) {
      _legacy = _legacy.copyWith(
        interval: seconds == null ? null : Duration(seconds: seconds),
        favoritesOnly: favoritesOnly,
        shuffle: shuffle,
        favoriteWeight: weight,
      );
      persistSettings();
      _changed();
      return;
    }
    if (!await _basic(
      intervalSeconds: seconds,
      favoritesOnly: favoritesOnly,
      shuffle: shuffle,
      favoriteWeight: weight,
    ))
      throw StateError(_error ?? runtime.error ?? 'automation_save_failed');
  }

  Future<void> suspend() async {
    _accepting = false;
    _changed();
    // Close both ingress paths before waiting: a held file dialog must not
    // leave automatic timers running while the application is quiescing.
    final draftStopped = configurationDraft.suspend();
    final runtimeStopped = runtime.suspend();
    await Future.wait([draftStopped, runtimeStopped]);
    await Future.wait(_pending.toList());
  }

  Future<void> resume() async {
    if (_disposed) return;
    await runtime.resume();
    configurationDraft.resume();
    _accepting = true;
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    runtime.removeListener(_changed);
    configurationDraft.dispose();
    runtime.dispose();
    super.dispose();
  }
}
