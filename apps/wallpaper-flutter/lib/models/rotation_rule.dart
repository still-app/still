import 'package:flutter/foundation.dart';

enum RotationTriggerKind {
  interval,
  dailyTime,
  startup,
  wake,
  displayConnected,
}

enum RotationCandidateKind { localLibrary, favorites, sourceInstance }

enum RotationSelectionMode { random, sequential }

@immutable
class RotationRuleTrigger {
  const RotationRuleTrigger(this.kind, [this.value]) : _local = null;
  const RotationRuleTrigger._(this.kind, this.value, this._local);
  factory RotationRuleTrigger.fromJson(Map<String, Object?> json) =>
      RotationRuleTrigger._(
        _triggerKind(json['type'] as String?),
        json['value'],
        Map.unmodifiable(json),
      );
  final RotationTriggerKind kind;
  final Object? value;
  final Map<String, Object?>? _local;
  RotationRuleTrigger copyWith({RotationTriggerKind? kind, Object? value}) =>
      RotationRuleTrigger._(
        kind ?? this.kind,
        value ?? this.value,
        kind == null || kind == this.kind ? _local : null,
      );
  // Portable serialization deliberately omits local extension fields.
  Map<String, Object?> toJson() => _triggerJson(kind, value);
  Map<String, Object?> toLocalJson() => {...?_local, ...toJson()};
  @override
  bool operator ==(Object other) =>
      other is RotationRuleTrigger &&
      kind == other.kind &&
      value == other.value;
  @override
  int get hashCode => Object.hash(kind, value);
}

@immutable
class RotationRuleSource {
  const RotationRuleSource(this.kind, [this.instanceId]) : _local = null;
  const RotationRuleSource._(this.kind, this.instanceId, this._local);
  factory RotationRuleSource.fromJson(Object? json) {
    final value = json is Map ? json['type'] : json;
    final kind = switch (value) {
      'local_library' => RotationCandidateKind.localLibrary,
      'favorites' => RotationCandidateKind.favorites,
      'subscription' => RotationCandidateKind.sourceInstance,
      _ => throw FormatException('Unknown rotation source $value'),
    };
    final id = json is Map ? json['value'] as String? : null;
    if (kind == RotationCandidateKind.sourceInstance &&
        (id == null || id.isEmpty))
      throw const FormatException('Missing rotation source instance');
    return RotationRuleSource._(
      kind,
      id,
      json is Map ? Map<String, Object?>.unmodifiable(json) : null,
    );
  }
  final RotationCandidateKind kind;
  final String? instanceId;
  final Map<String, Object?>? _local;
  Map<String, Object?> toJson() => switch (kind) {
    RotationCandidateKind.localLibrary => {'type': 'local_library'},
    RotationCandidateKind.favorites => {'type': 'favorites'},
    RotationCandidateKind.sourceInstance => {
      'type': 'subscription',
      'value': instanceId,
    },
  };
  Map<String, Object?> toLocalJson() => {...?_local, ...toJson()};
  @override
  bool operator ==(Object other) =>
      other is RotationRuleSource &&
      kind == other.kind &&
      instanceId == other.instanceId;
  @override
  int get hashCode => Object.hash(kind, instanceId);
}

@immutable
class RotationRuleRecord {
  const RotationRuleRecord({
    required this.id,
    required this.name,
    required this.enabled,
    required this.priority,
    required this.targetDisplayIds,
    required RotationTriggerKind triggerKind,
    required Object? triggerValue,
    required RotationCandidateKind candidateKind,
    required this.selectionMode,
    required this.avoidRecentCount,
    this.favoriteWeight = 1,
    required this.placement,
    required this.updatedAt,
    String? sourceInstanceId,
    this.deletedAt,
    List<RotationRuleTrigger>? triggers,
    List<RotationRuleSource>? sources,
    this.adaptation,
  }) : _triggerKind = triggerKind,
       _triggerValue = triggerValue,
       _candidateKind = candidateKind,
       _sourceInstanceId = sourceInstanceId,
       _triggers = triggers,
       _sources = sources;

  factory RotationRuleRecord.fromJson(Map<String, Object?> json) {
    final triggers = List<RotationRuleTrigger>.unmodifiable(
      (json['triggers'] as List).map(
        (value) => RotationRuleTrigger.fromJson(
          (value as Map).cast<String, Object?>(),
        ),
      ),
    );
    final sources = List<RotationRuleSource>.unmodifiable(
      (json['sources'] as List).map(RotationRuleSource.fromJson),
    );
    if (triggers.isEmpty || sources.isEmpty)
      throw const FormatException('Rule needs triggers and sources');
    final updatedAt = DateTime.tryParse(json['updated_at']?.toString() ?? '');
    return RotationRuleRecord(
      id: _requiredString(json, 'id'),
      name: _requiredString(json, 'name'),
      enabled: json['enabled'] == true,
      priority: json['priority'] is int ? json['priority']! as int : 0,
      targetDisplayIds: json['target_display_ids'] is List
          ? (json['target_display_ids'] as List).cast<String>().toList(
              growable: false,
            )
          : const [],
      triggerKind: triggers.first.kind,
      triggerValue: triggers.first.value,
      candidateKind: sources.first.kind,
      sourceInstanceId: sources.first.instanceId,
      triggers: triggers,
      sources: sources,
      adaptation: json['adaptation'] is Map
          ? Map<String, Object?>.from(json['adaptation'] as Map)
          : null,
      selectionMode: json['selection_mode'] == 'sequential'
          ? RotationSelectionMode.sequential
          : RotationSelectionMode.random,
      avoidRecentCount: json['avoid_recent_count'] is int
          ? json['avoid_recent_count']! as int
          : 0,
      favoriteWeight: json['favorite_weight'] is num
          ? (json['favorite_weight']! as num).round().clamp(1, 10)
          : 1,
      placement:
          const {
            'fill',
            'fit',
            'stretch',
            'center',
            'tile',
          }.contains(json['placement'])
          ? json['placement']! as String
          : 'fill',
      updatedAt: updatedAt?.toUtc() ?? DateTime.now().toUtc(),
      deletedAt: DateTime.tryParse(json['deleted_at']?.toString() ?? '')
          ?.toUtc(),
    );
  }

  final String id;
  final String name;
  final bool enabled;
  final int priority;
  final List<String> targetDisplayIds;
  final RotationTriggerKind _triggerKind;
  final Object? _triggerValue;
  final RotationCandidateKind _candidateKind;
  final RotationSelectionMode selectionMode;
  final int avoidRecentCount;
  final int favoriteWeight;
  final String placement;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final Map<String, Object?>? adaptation;
  final String? _sourceInstanceId;
  final List<RotationRuleTrigger>? _triggers;
  final List<RotationRuleSource>? _sources;
  List<RotationRuleTrigger> get triggers =>
      _triggers ?? [RotationRuleTrigger(_triggerKind, _triggerValue)];
  List<RotationRuleSource> get sources =>
      _sources ?? [RotationRuleSource(_candidateKind, _sourceInstanceId)];
  RotationTriggerKind get triggerKind => triggers.first.kind;
  Object? get triggerValue => triggers.first.value;
  RotationCandidateKind get candidateKind => sources.first.kind;
  String? get sourceInstanceId => sources.first.instanceId;

  RotationRuleRecord copyWith({
    String? name,
    bool? enabled,
    int? priority,
    List<String>? targetDisplayIds,
    RotationTriggerKind? triggerKind,
    Object? triggerValue,
    RotationCandidateKind? candidateKind,
    RotationSelectionMode? selectionMode,
    int? avoidRecentCount,
    int? favoriteWeight,
    String? placement,
    DateTime? updatedAt,
    List<RotationRuleTrigger>? triggers,
    List<RotationRuleSource>? sources,
    Map<String, Object?>? adaptation,
    bool nativePlacement = false,
  }) {
    final document = toLocalJson();
    if (name != null) document['name'] = name;
    if (enabled != null) document['enabled'] = enabled;
    if (priority != null) document['priority'] = priority;
    if (targetDisplayIds != null)
      document['target_display_ids'] = targetDisplayIds;
    if (selectionMode != null) document['selection_mode'] = selectionMode.name;
    if (avoidRecentCount != null)
      document['avoid_recent_count'] = avoidRecentCount;
    if (favoriteWeight != null) {
      document['favorite_weight'] = favoriteWeight.clamp(1, 10);
    }
    if (placement != null) document['placement'] = placement;
    if (nativePlacement) document.remove('adaptation');
    if (adaptation != null) document['adaptation'] = adaptation;
    if (updatedAt != null)
      document['updated_at'] = updatedAt.toUtc().toIso8601String();
    if (triggers != null) {
      document['triggers'] = triggers
          .map((value) => value.toLocalJson())
          .toList();
    } else if (triggerKind != null || triggerValue != null) {
      document['triggers'] = [
        this.triggers.first
            .copyWith(kind: triggerKind, value: triggerValue)
            .toLocalJson(),
        ...this.triggers.skip(1).map((value) => value.toLocalJson()),
      ];
    }
    if (sources != null) {
      document['sources'] = sources
          .map((value) => value.toLocalJson())
          .toList();
    } else if (candidateKind != null) {
      document['sources'] = [
        candidateKind == this.candidateKind
            ? this.sources.first.toLocalJson()
            : RotationRuleSource(candidateKind, sourceInstanceId).toJson(),
        ...this.sources.skip(1).map((value) => value.toLocalJson()),
      ];
    }
    return RotationRuleRecord.fromJson(document);
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'enabled': enabled,
    'priority': priority,
    'target_display_ids': targetDisplayIds,
    'triggers': triggers.map((value) => value.toJson()).toList(),
    'sources': sources.map((value) => value.toJson()).toList(),
    'selection_mode': selectionMode.name,
    'avoid_recent_count': avoidRecentCount,
    if (favoriteWeight > 1) 'favorite_weight': favoriteWeight.clamp(1, 10),
    'placement': placement,
    'updated_at': updatedAt.toUtc().toIso8601String(),
    'deleted_at': deletedAt?.toUtc().toIso8601String(),
    if (adaptation != null) 'adaptation': adaptation,
  };

  /// Local form edits retain nested metadata. Account sync uses [toJson].
  Map<String, Object?> toLocalJson() => {
    ...toJson(),
    'triggers': triggers.map((value) => value.toLocalJson()).toList(),
    'sources': sources.map((value) => value.toLocalJson()).toList(),
  };
}

String _requiredString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('Rotation rule is missing $key');
  }
  return value;
}

RotationTriggerKind _triggerKind(String? value) => switch (value) {
  'daily_time' => RotationTriggerKind.dailyTime,
  'on_startup' => RotationTriggerKind.startup,
  'on_wake' => RotationTriggerKind.wake,
  'on_display_connected' => RotationTriggerKind.displayConnected,
  'interval_seconds' => RotationTriggerKind.interval,
  _ => throw FormatException('Unknown rotation trigger $value'),
};

Map<String, Object?> _triggerJson(RotationTriggerKind kind, Object? value) =>
    switch (kind) {
      RotationTriggerKind.interval => {
        'type': 'interval_seconds',
        'value': value is int ? value : 1800,
      },
      RotationTriggerKind.dailyTime => {
        'type': 'daily_time',
        'value': value is String ? value : '09:00',
      },
      RotationTriggerKind.startup => {'type': 'on_startup'},
      RotationTriggerKind.wake => {'type': 'on_wake'},
      RotationTriggerKind.displayConnected => {'type': 'on_display_connected'},
    };
