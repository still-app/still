import 'dart:convert';
import 'dart:math';

import 'core_bridge.dart';

enum WallpaperTransactionState {
  prepared,
  nativeApplied,
  committed,
  inDoubt,
  abandoned,
  failed;

  static WallpaperTransactionState parse(String value) => switch (value) {
    'prepared' => prepared,
    'native_applied' => nativeApplied,
    'committed' => committed,
    'in_doubt' => inDoubt,
    'abandoned' => abandoned,
    'failed' => failed,
    _ => throw FormatException('Unknown wallpaper transaction state: $value'),
  };
}

enum WallpaperTransactionResolution {
  confirmedApplied('confirmed_applied'),
  abandoned('abandoned');

  const WallpaperTransactionResolution(this.wireName);
  final String wireName;
}

enum WallpaperTransactionCompensation {
  verifiedUnchanged('verified_unchanged'),
  verifiedRestored('verified_restored'),
  unverified('unverified');

  const WallpaperTransactionCompensation(this.wireName);
  final String wireName;
}

class WallpaperTransactionHistoryEntry {
  WallpaperTransactionHistoryEntry.fromJson(Map<String, Object?> json)
    : id = json['id']! as String,
      operationId = json['operation_id']! as String,
      kind = json['kind']! as String,
      assetId = json['asset_id']! as String,
      displayId = json['display_id'] as String?,
      ruleId = json['rule_id'] as String?,
      appliedAt = DateTime.parse(json['applied_at']! as String),
      succeeded = json['succeeded']! as bool,
      errorCode = json['error_code'] as String?;

  final String id, operationId, kind, assetId;
  final String? displayId, ruleId, errorCode;
  final DateTime appliedAt;
  final bool succeeded;
}

class WallpaperTransactionRecord {
  WallpaperTransactionRecord.fromJson(Map<String, Object?> json)
    : intent = _object(json['intent']),
      state = WallpaperTransactionState.parse(json['state']! as String),
      createdAt = DateTime.parse(json['created_at']! as String),
      updatedAt = DateTime.parse(json['updated_at']! as String),
      result = json['result'] == null ? null : _object(json['result']),
      failure = json['failure'] == null ? null : _object(json['failure']),
      historyEventIds = List.unmodifiable(
        (json['history_event_ids']! as List).cast<String>(),
      ),
      reason = json['reason'] as String?,
      recovered = json['recovered']! as bool {
    if (intent['operation_id'] is! String || intent['targets'] is! List) {
      throw const FormatException('Invalid wallpaper transaction record');
    }
    if (state == WallpaperTransactionState.nativeApplied ||
        state == WallpaperTransactionState.committed) {
      if (result?['applied_at'] is! String) {
        throw const FormatException('Native acknowledgement is missing');
      }
      DateTime.parse(result!['applied_at']! as String);
    }
  }

  final Map<String, Object?> intent;
  final WallpaperTransactionState state;
  final DateTime createdAt, updatedAt;
  final Map<String, Object?>? result;
  final Map<String, Object?>? failure;
  final List<String> historyEventIds;
  final String? reason;
  final bool recovered;

  String get operationId => intent['operation_id']! as String;
  bool get pending =>
      state != WallpaperTransactionState.committed &&
      state != WallpaperTransactionState.abandoned &&
      state != WallpaperTransactionState.failed;

  static Map<String, Object?> _object(Object? value) {
    if (value is! Map)
      throw const FormatException('Expected a transaction object');
    return _freeze(jsonDecode(jsonEncode(value))) as Map<String, Object?>;
  }

  static Object? _freeze(Object? value) {
    if (value is Map)
      return Map<String, Object?>.unmodifiable(
        value.map((key, value) => MapEntry(key as String, _freeze(value))),
      );
    if (value is List) return List<Object?>.unmodifiable(value.map(_freeze));
    return value;
  }
}

/// Persistence only: the existing WallpaperExecutionQueue owns native execution.
/// A failed prepare prevents native work; uncertain outcomes must never replay.
class WallpaperTransactionStore {
  WallpaperTransactionStore({required CoreBridge bridge}) : _bridge = bridge;
  final CoreBridge _bridge;

  static String newOperationId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  Future<Object?> _send(
    String command, [
    Map<String, Object?> arguments = const {},
  ]) {
    if (!_bridge.available) {
      throw const CoreBridgeUnavailableException(
        'Durable wallpaper transactions require the core',
      );
    }
    final payload = (jsonDecode(
      jsonEncode({'command': command, ...arguments}),
    ) as Map).cast<String, Object?>();
    return _bridge.request('wallpaper_transactions', payload);
  }

  Future<WallpaperTransactionRecord> _record(
    String command,
    Map<String, Object?> arguments,
  ) async {
    final value = await _send(command, arguments);
    if (value is! Map)
      throw const FormatException('Core returned no transaction record');
    return WallpaperTransactionRecord.fromJson(value.cast<String, Object?>());
  }

  Future<WallpaperTransactionRecord> prepare(Map<String, Object?> intent) =>
      _record('prepare', {'intent': intent});

  Future<WallpaperTransactionRecord> markNativeApplied(
    String operationId, {
    required DateTime appliedAt,
    Map<String, Object?>? afterState,
  }) => _record('mark_native_applied', {
    'operation_id': operationId,
    'result': {
      'applied_at': appliedAt.toUtc().toIso8601String(),
      'after_state': afterState,
    },
  });

  Future<WallpaperTransactionRecord> commit(String operationId) =>
      _record('commit', {'operation_id': operationId});

  Future<WallpaperTransactionRecord> abortPrepared(
    String operationId, {
    String? reason,
  }) => _record('abort_prepared', {
    'operation_id': operationId,
    'reason': reason,
  });

  Future<WallpaperTransactionRecord> recordFailure(
    String operationId, {
    required DateTime failedAt,
    required String errorCode,
    required WallpaperTransactionCompensation compensation,
    Object? diagnostic,
  }) => _record('record_failure', {
    'operation_id': operationId,
    'failure': {
      'failed_at': failedAt.toUtc().toIso8601String(),
      'error_code': errorCode,
      'compensation': compensation.wireName,
      'diagnostic': diagnostic,
    },
  });

  Future<WallpaperTransactionRecord> reconcile(
    String operationId, {
    required String driverIdentity,
    required Map<String, Object?> observation,
  }) => _record('reconcile', {
    'operation_id': operationId,
    'driver_identity': driverIdentity,
    'observation': observation,
  });

  Future<WallpaperTransactionRecord> resolve(
    String operationId, {
    required WallpaperTransactionResolution resolution,
    DateTime? appliedAt,
  }) => _record('resolve', {
    'operation_id': operationId,
    'resolution': resolution.wireName,
    'applied_at': appliedAt?.toUtc().toIso8601String(),
  });

  Future<List<WallpaperTransactionRecord>> listPending() async {
    final value = await _send('list_pending');
    if (value is! List)
      throw const FormatException(
        'Core returned an invalid pending transaction list',
      );
    return List.unmodifiable(
      value.map(
        (item) => WallpaperTransactionRecord.fromJson(
          (item as Map).cast<String, Object?>(),
        ),
      ),
    );
  }

  Future<List<WallpaperTransactionHistoryEntry>> history({
    int limit = 100,
  }) async {
    if (limit < 1 || limit > 100) {
      throw RangeError.range(limit, 1, 100, 'limit');
    }
    final value = await _send('history', {'limit': limit});
    if (value is! Map || value['history'] is! List) {
      throw const FormatException(
        'Core returned an invalid transaction history',
      );
    }
    return List.unmodifiable(
      (value['history']! as List).map(
        (item) => WallpaperTransactionHistoryEntry.fromJson(
          (item as Map).cast<String, Object?>(),
        ),
      ),
    );
  }

  Future<void> clearHistory() async {
    await _send('clear_history');
  }

  Future<WallpaperTransactionRecord?> get(String operationId) async {
    final value = await _send('get', {'operation_id': operationId});
    if (value == null) return null;
    if (value is! Map)
      throw const FormatException(
        'Core returned an invalid transaction record',
      );
    return WallpaperTransactionRecord.fromJson(value.cast<String, Object?>());
  }
}
