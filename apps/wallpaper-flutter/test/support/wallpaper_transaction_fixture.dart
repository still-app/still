import 'dart:convert';

import 'package:still_desktop/models/asset_identity.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';

/// In-memory journal and its sole history ledger, shared by application tests.
/// [recordedResults] observes accounting calls; clearing user history does not
/// erase those observations or the terminal journal records.
class WallpaperTransactionFixture {
  WallpaperTransactionFixture({
    required this.recordedResults,
    this.beforeCommit,
  });

  final List<Map<String, Object?>> recordedResults;
  final void Function()? beforeCommit;
  final Map<String, Map<String, Object?>> records = {};
  final Map<String, Map<String, Object?>> _history = {};

  Map<String, Object?> _copy(Map value) =>
      (jsonDecode(jsonEncode(value)) as Map).cast<String, Object?>();

  Object? handle(Map<String, Object?> arguments) {
    final command = arguments['command'];
    if (command == 'history') {
      final limit = arguments['limit'] as int? ?? 100;
      if (limit < 1 || limit > 100) {
        throw StateError('History limit must be between 1 and 100');
      }
      final rows = _history.values.toList()
        ..sort((left, right) {
          final byTime = (right['applied_at'] as String).compareTo(
            left['applied_at'] as String,
          );
          return byTime != 0
              ? byTime
              : (right['id'] as String).compareTo(left['id'] as String);
        });
      return {'history': rows.take(limit).map(_copy).toList()};
    }
    if (command == 'clear_history') {
      _history.clear();
      return null;
    }
    if (command == 'list_pending') {
      return records.values
          .where(
            (record) => const [
              'prepared',
              'native_applied',
              'in_doubt',
            ].contains(record['state']),
          )
          .map(_copy)
          .toList();
    }
    if (command == 'prepare') {
      final intent = (arguments['intent'] as Map).cast<String, Object?>();
      final id = intent['operation_id'] as String;
      for (final target in intent['targets'] as List) {
        final asset = (target as Map)['asset_id'] ?? intent['asset_id'];
        if (asset != null && (asset is! String || !isCoreAssetId(asset))) {
          throw StateError('Transaction history requires a core asset UUID');
        }
      }
      return records.putIfAbsent(id, () {
        final at = DateTime.now().toUtc().toIso8601String();
        return {
          'intent': _copy(intent),
          'state': 'prepared',
          'created_at': at,
          'updated_at': at,
          'result': null,
          'failure': null,
          'history_event_ids': [
            for (final target in intent['targets'] as List)
              if ((target as Map)['asset_id'] != null ||
                  intent['asset_id'] != null)
                WallpaperTransactionStore.newOperationId(),
          ],
          'reason': null,
          'recovered': false,
        };
      });
    }
    final id = arguments['operation_id'] as String;
    if (command == 'get') return records[id];
    final record = records[id]!;
    switch (command) {
      case 'mark_native_applied':
        record['result'] = _copy(arguments['result'] as Map);
        record['state'] = 'native_applied';
      case 'commit':
        if (record['state'] == 'committed') return record;
        beforeCommit?.call();
        if (record['state'] != 'native_applied') {
          throw StateError('Native acknowledgement required before commit');
        }
        _projectResults(record, succeeded: true);
        record['state'] = 'committed';
      case 'record_failure':
        record['failure'] = _copy(arguments['failure'] as Map);
        _projectResults(record, succeeded: false);
        record['state'] =
            (arguments['failure'] as Map)['compensation'] == 'unverified'
            ? 'in_doubt'
            : 'failed';
      case 'abort_prepared':
        record['state'] = 'abandoned';
      case 'reconcile':
        if (record['state'] == 'prepared') record['state'] = 'in_doubt';
      case 'resolve':
        if (arguments['resolution'] == 'abandoned') {
          record['state'] = 'abandoned';
        } else {
          record['state'] = 'native_applied';
          record['result'] = {'applied_at': arguments['applied_at']};
        }
      default:
        throw StateError('Unsupported transaction fixture command: $command');
    }
    return record;
  }

  void _projectResults(Map<String, Object?> record, {required bool succeeded}) {
    final intent = record['intent'] as Map;
    final result = (succeeded ? record['result'] : record['failure']) as Map;
    final historyIds = record['history_event_ids'] as List;
    var historyIndex = 0;
    for (final target in intent['targets'] as List) {
      final item = target as Map;
      final asset = item['asset_id'] ?? intent['asset_id'];
      if (asset == null) continue;
      final event = <String, Object?>{
        'id': historyIds[historyIndex++],
        'operation_id': intent['operation_id'],
        'kind': intent['kind'],
        'asset_id': asset,
        'display_id': item['display_id'],
        'rule_id': intent['rule_id'],
        'succeeded': succeeded,
        'applied_at': result[succeeded ? 'applied_at' : 'failed_at'],
        'error_code': succeeded ? null : result['error_code'],
      };
      final index = recordedResults.indexWhere(
        (entry) =>
            entry['operation_id'] == intent['operation_id'] &&
            entry['display_id'] == item['display_id'],
      );
      if (index < 0) {
        recordedResults.add(_copy(event));
      } else {
        recordedResults[index] = _copy(event);
      }
      _history[event['id'] as String] = event;
    }
  }
}
