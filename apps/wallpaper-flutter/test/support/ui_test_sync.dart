import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/sync_service.dart';

class FakeSyncService implements SyncDataService {
  SyncAccountSession? session;
  final List<String> revokedDeviceIds = [];
  final List<SyncDevice> devices = [
    SyncDevice(
      id: 'widget-local-device',
      name: 'Workstation',
      platform: 'linux',
      clientVersion: '0.1.0',
      lastSeenAt: DateTime.utc(2026, 8, 5, 12),
      revoked: false,
    ),
    SyncDevice(
      id: 'widget-remote-device',
      name: 'Studio PC',
      platform: 'windows',
      clientVersion: '0.1.0',
      lastSeenAt: DateTime.utc(2026, 8, 4, 12),
      revoked: false,
    ),
  ];

  @override
  bool get available => true;

  @override
  String get deviceId => 'widget-local-device';

  @override
  Future<List<SyncDevice>> listDevices() async => List.of(devices);

  @override
  Future<SyncPullResult> pullChanges({
    required int cursor,
    int limit = 200,
  }) async => SyncPullResult(cursor: cursor, hasMore: false, changes: const []);

  @override
  Future<SyncPushResult> pushChanges(List<SyncChange> changes) async =>
      SyncPushResult(
        cursor: 0,
        acceptedIds: changes.map((change) => change.clientChangeId).toSet(),
      );

  @override
  Future<void> revokeDevice(String id) async {
    revokedDeviceIds.add(id);
    devices.removeWhere((device) => device.id == id);
  }

  @override
  Future<SyncAccountSession?> restoreSession() async => session;

  @override
  Future<SyncAccountSession> signIn() async =>
      session = const SyncAccountSession(
        accountId: 'account-1',
        displayName: 'Authorized account',
        planName: 'Still Sync',
      );

  @override
  Future<void> signOut() async => session = null;
}

class FakeAccountDataSyncService
    implements SyncService, AccountDataSyncService {
  SyncAccountSession? session;
  int exportCalls = 0;
  int deleteCalls = 0;

  @override
  bool get available => true;

  @override
  Future<SyncAccountSession?> restoreSession() async => session;

  @override
  Future<SyncAccountSession> signIn() async =>
      session = const SyncAccountSession(
        accountId: 'account-1',
        displayName: 'Authorized account',
        planName: 'Still Sync',
      );

  @override
  Future<void> signOut() async => session = null;

  @override
  Future<SyncAccountExportInfo> exportAccountData() async {
    exportCalls++;
    return SyncAccountExportInfo(
      path: '/portable/StillData/exports/still-cloud-account.json',
      createdAt: DateTime.utc(2026, 8, 5),
      bytes: 2048,
      changeCount: 4,
    );
  }

  @override
  Future<void> deleteCloudAccount() async {
    deleteCalls++;
    session = null;
  }
}
