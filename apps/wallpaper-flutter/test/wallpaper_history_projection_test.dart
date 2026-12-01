import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/app_state_models.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/wallpaper_history_projection.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';

WallpaperTransactionHistoryEntry event({
  bool success = true,
  String kind = 'desktop',
  String? rule,
}) => WallpaperTransactionHistoryEntry.fromJson({
  'id': 'stable-event',
  'operation_id': 'operation',
  'kind': kind,
  'asset_id': 'asset',
  'display_id': 'disconnected-DP',
  'rule_id': rule,
  'applied_at': '2030-01-01T00:00:00Z',
  'succeeded': success,
  'error_code': success ? null : 'native_application_failed',
});

WallpaperHistoryEntry cached({
  String id = 'stable-event',
  String? operation = 'operation',
}) => WallpaperHistoryEntry(
  id: id,
  operationId: operation,
  wallpaperId: 'asset',
  action: HistoryAction.desktop,
  displayTarget: 1,
  occurredAt: DateTime.utc(2029),
  success: false,
  error: 'old error',
  title: 'Preserved title',
  assetPath: '/original.png',
);

void main() {
  test('confirmation replaces the same event, preserves its removed-picture metadata and remains idempotent', () {
    final first = projectWallpaperHistory(
      journal: [event()],
      cached: [cached()],
      assets: const [],
      displays: const [],
    );
    final second = projectWallpaperHistory(
      journal: [event()],
      cached: first,
      assets: const [],
      displays: const [],
    );
    expect(second, hasLength(1));
    expect(second.single.id, 'stable-event');
    expect(second.single.success, true);
    expect(second.single.error, null);
    expect(second.single.title, 'Preserved title');
    expect(second.single.assetPath, '/original.png');
    expect(second.single.displayTarget, null);
    expect(second.single.displayId, 'disconnected-DP');
  });

  test('clearing the ledger removes cached projections while preserving independent legacy history', () {
    final result = projectWallpaperHistory(
      journal: const [],
      cached: [
        cached(),
        cached(id: 'legacy', operation: null),
      ],
      assets: const [],
      displays: const [],
    );
    expect(result.map((record) => record.id), ['legacy']);
  });

  test(
    'rule, lock-screen and reconnected-display semantics come from the journal',
    () {
      const displays = [
        DisplayDescriptor(
          id: 'disconnected-DP',
          name: 'Monitor',
          width: 3840,
          height: 2160,
          scale: 2,
          isPrimary: true,
        ),
      ];
      final rotation = projectWallpaperHistory(
        journal: [event(rule: 'rule')],
        cached: const [],
        assets: const [],
        displays: displays,
      ).single;
      expect(rotation.action, HistoryAction.rotation);
      expect(rotation.displayTarget, 1);
      final lock = projectWallpaperHistory(
        journal: [event(kind: 'undo_lock_screen')],
        cached: const [],
        assets: const [],
        displays: displays,
      ).single;
      expect(lock.action, HistoryAction.lockScreen);
      expect(lock.displayTarget, null);
    },
  );

  test('portable cache identifies projections across restart without breaking old records', () {
    final value = PersistedHistoryItem(
      id: 'stable-event',
      operationId: 'operation',
      displayId: 'DP-1',
      wallpaperId: 'asset',
      action: 'desktop',
      occurredAt: DateTime.utc(2030),
    );
    final restored = PersistedHistoryItem.fromJson(value.toJson());
    expect(restored.operationId, 'operation');
    expect(restored.displayId, 'DP-1');
    final legacy = Map<String, Object?>.of(value.toJson())
      ..remove('operationId')
      ..remove('displayId');
    expect(PersistedHistoryItem.fromJson(legacy).operationId, null);
  });
}
