import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_session/history.dart';
import 'package:still_desktop/models/app_state_models.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/wallpaper_history_projection.dart';
import 'package:still_desktop/services/wallpaper_operations_service.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';

import 'support/ui_test_core.dart';
import 'support/ui_test_platform.dart';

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

  test('resolves Windows Default_Monitor fallback ID and displayAliases', () {
    const displays = [
      DisplayDescriptor(
        id: r'\\?\DISPLAY#AUS2719#5&1faef57&0&UID4356#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}',
        name: 'VG27AQL5A',
        width: 2560,
        height: 1440,
        scale: 1,
        isPrimary: true,
      ),
    ];
    final fallbackEvent = WallpaperTransactionHistoryEntry.fromJson({
      'id': 'fallback-event',
      'operation_id': 'op-fallback',
      'kind': 'desktop',
      'asset_id': 'asset',
      'display_id': r'\\?\DISPLAY#Default_Monitor#1&c528b8a&0&UID256#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}',
      'rule_id': 'rule-1',
      'applied_at': '2030-01-01T00:00:00Z',
      'succeeded': true,
      'error_code': null,
    });
    final projected = projectWallpaperHistory(
      journal: [fallbackEvent],
      cached: const [],
      assets: const [],
      displays: displays,
    ).single;
    expect(projected.displayTarget, 1);
    expect(projected.displayName, 'VG27AQL5A');

    final aliased = resolveHistoryDisplay(
      'old-monitor-id',
      displays,
      aliases: {
        'old-monitor-id': r'\\?\DISPLAY#AUS2719#5&1faef57&0&UID4356#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}',
      },
    );
    expect(aliased, (target: 1, name: 'VG27AQL5A'));
  });

  test('reprojectDisplays resolves cached entries once displays arrive', () {
    final root = Directory.systemTemp.createTempSync(
      'still-history-reproject-',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    var currentDisplays = <DisplayDescriptor>[];
    final operations = WallpaperOperationsService(
      application: FakeWallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
        platform: RecordingNativePlatform(),
      ),
      core: MemoryCoreBridge(),
      onChanged: () {},
    );
    final history = WallpaperHistory(
      operations: operations,
      assets: () => const [],
      displays: () => currentDisplays,
      newId: () => 'id-1',
      persist: () {},
    );
    addTearDown(history.dispose);
    history.restore([
      PersistedHistoryItem(
        id: 'e1',
        operationId: 'op-1',
        displayId: r'\\?\DISPLAY#Default_Monitor#1&c528b8a&0&UID256#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}',
        wallpaperId: 'asset',
        action: 'rotation',
        occurredAt: DateTime.utc(2030),
      ),
    ]);
    expect(history.entries.single.displayTarget, isNull);
    currentDisplays = const [
      DisplayDescriptor(
        id: r'\\?\DISPLAY#AUS2719#5&1faef57&0&UID4356#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}',
        name: 'VG27AQL5A',
        width: 2560,
        height: 1440,
        scale: 1,
        isPrimary: true,
      ),
    ];
    history.reprojectDisplays();
    expect(history.entries.single.displayTarget, 1);
    expect(history.entries.single.displayName, 'VG27AQL5A');
  });

  test('resolveHistoryAsset matches cross-device entries by contentHash, sourceUri, and title', () {
    const localAsset = WallpaperAsset(
      id: 'local-uuid',
      title: 'Noctilucent Clouds over Sweden',
      assetPath: '/cache/clouds.jpg',
      sourceUri: 'https://unsplash.com/photos/clouds-123/?utm_source=Still&utm_medium=referral',
      source: WallpaperSource('org.wallpaper.source.unsplash', 'Unsplash'),
      sourceDetail: 'Unsplash',
      width: 2560,
      height: 1440,
      fileSize: '1.2 MB',
      author: 'Ada',
      license: 'Unsplash License',
      palette: [],
      contentHash: 'ABC123',
    );
    expect(
      resolveHistoryAsset(
        assets: [localAsset],
        id: 'remote-uuid',
        contentHash: 'abc123',
      )?.id,
      'local-uuid',
    );
    expect(
      resolveHistoryAsset(
        assets: [localAsset],
        id: 'remote-uuid',
        sourceUri: 'https://unsplash.com/photos/clouds-123?utm_source=Other&utm_medium=web',
      )?.id,
      'local-uuid',
    );
    expect(
      resolveHistoryAsset(
        assets: [localAsset],
        id: 'remote-uuid',
        sourceUri: 'https://unsplash.com/photos/different',
        title: '  noctilucent clouds over sweden ',
      )?.id,
      'local-uuid',
    );
  });
}
