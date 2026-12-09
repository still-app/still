import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/account_workspace/controller.dart';
import 'package:still_desktop/features/account_workspace/sync_data.dart';
import 'package:still_desktop/features/account_workspace/views/workspace_page.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/app_state_models.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/sync_coordinator.dart';
import 'package:still_desktop/services/sync_service.dart';

import 'support/ui_test_sync.dart';

class _Transport extends FakeSyncService implements ConfigurableSyncService {
  bool ready = true, denied = false;
  Completer<void>? pullGate, loginGate;
  final enteredPull = Completer<void>(), enteredLogin = Completer<void>();
  final List<SyncChange> sent = [];
  int configurations = 0, deviceReads = 0;
  @override
  bool get available => ready;
  @override
  Future<void> configure(SyncServiceConfiguration configuration) async {
    configurations++;
    ready = true;
  }

  @override
  Future<SyncAccountSession> signIn() async {
    if (!enteredLogin.isCompleted) enteredLogin.complete();
    await loginGate?.future;
    return super.signIn();
  }

  @override
  Future<List<SyncDevice>> listDevices() async {
    deviceReads++;
    return super.listDevices();
  }

  @override
  Future<SyncPushResult> pushChanges(List<SyncChange> changes) async {
    sent.addAll(changes);
    return super.pushChanges(changes);
  }

  @override
  Future<SyncPullResult> pullChanges({
    required int cursor,
    int limit = 200,
  }) async {
    if (!enteredPull.isCompleted) enteredPull.complete();
    await pullGate?.future;
    if (denied)
      throw const SyncServiceException(
        'reauthorization_required',
        reauthorizationRequired: true,
      );
    return super.pullChanges(cursor: cursor, limit: limit);
  }
}

class _Data implements AccountSyncData {
  int commits = 0;
  @override
  Future<List<SyncEntity>> readSnapshot() async => const [
    SyncEntity(type: 'favorite', id: 'picture', payload: {'favorite': true}),
    SyncEntity(type: 'preference', id: 'general', payload: {'locale': 'en'}),
  ];
  @override
  Future<void> applyRemote(RemoteSyncChange change) async {}
  @override
  Future<void> persistRemote() async {
    commits++;
  }
}

class _AccountData extends FakeAccountDataSyncService {
  bool refuseDeletion = true;
  @override
  Future<void> deleteCloudAccount() async {
    if (refuseDeletion)
      throw const SyncServiceException('billing_account_in_use');
    await super.deleteCloudAccount();
  }
}

void main() {
  late Directory root;
  late _Transport transport;
  late _Data data;
  late AccountWorkspaceController owner;
  late List<AccountSyncPreferences> persisted;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('still-account-workspace-');
    transport = _Transport();
    data = _Data();
    persisted = [];
    owner = AccountWorkspaceController(
      paths: PortablePaths.discover(root: root.path),
      service: transport,
      data: data,
      onPreferencesChanged: persisted.add,
      onError: (_, __) {},
    );
  });
  tearDown(() async {
    await owner.suspend();
    owner.dispose();
    await root.delete(recursive: true);
  });

  test('restored intent filters protocol changes and survives reauthorization loss', () async {
    await transport.signIn();
    owner.restorePreferences(
      AccountSyncPreferences(
        enabled: true,
        categories: {
          for (final c in SyncCategory.values) c: c == SyncCategory.favorites,
        },
      ),
    );
    await owner.initialize();
    await owner.synchronizeNow();
    expect(transport.sent.map((change) => change.entityType), ['favorite']);
    expect(data.commits, greaterThan(0));
    expect(owner.lastSyncAt, isNotNull);
    transport.denied = true;
    await owner.synchronizeNow();
    expect(owner.signedIn, isFalse);
    expect(owner.syncEnabled, isFalse);
    expect(owner.preferences.enabled, isTrue);
    expect(owner.syncError, 'reauthorization_required');
    expect(persisted, isEmpty);
  });

  test('maintenance drains accepted replication and rejects other account commands', () async {
    await transport.signIn();
    owner.restorePreferences(AccountSyncPreferences(enabled: true));
    await owner.initialize();
    final baseline = transport.deviceReads;
    final gate = Completer<void>();
    transport.pullGate = gate;
    final operation = owner.synchronizeNow();
    await transport.enteredPull.future;
    var drained = false;
    final drain = owner.suspend().then((_) => drained = true);
    expect(owner.accepting, isFalse);
    await owner.refreshSyncDevices();
    expect(
      await owner.configureSyncService(
        cloudBaseUrl: 'https://cloud.test',
        issuer: 'https://issuer.test',
        clientId: 'client',
      ),
      isFalse,
    );
    await Future<void>.value();
    expect(drained, isFalse);
    gate.complete();
    await operation;
    await drain;
    expect(data.commits, 1);
    expect(transport.configurations, 0);
    expect(transport.deviceReads, baseline);
    owner.resume();
    expect(owner.accepting, isTrue);
  });

  test('maintenance includes post-login preference commit before acknowledging drain', () async {
    final gate = Completer<void>();
    transport.loginGate = gate;
    final operation = owner.signIn();
    await transport.enteredLogin.future;
    final drain = owner.suspend();
    gate.complete();
    await drain;
    expect(owner.signedIn, isTrue);
    expect(persisted.single.enabled, isTrue);
    expect(transport.deviceReads, 0);
    await operation;
  });

  test(
    'explicit sign-out clears replication intent and the old journal',
    () async {
      await owner.signIn();
      await owner.synchronizeNow();
      final file = File(PortablePaths.discover(root: root.path).syncStateFile);
      expect(await file.exists(), isTrue);
      await owner.signOut();
      expect(owner.signedIn, isFalse);
      expect(owner.preferences.enabled, isFalse);
      expect(await file.exists(), isFalse);
      await owner.synchronizeNow();
      expect(await file.exists(), isFalse);
    },
  );

  test('export and cloud deletion use the account owner and preserve rejected deletion', () async {
    owner.dispose();
    final service = _AccountData();
    owner = AccountWorkspaceController(
      paths: PortablePaths.discover(root: root.path),
      service: service,
      data: data,
      onPreferencesChanged: persisted.add,
      onError: (_, __) {},
    );
    await owner.signIn();
    await owner.exportCloudAccountData();
    expect(owner.accountDataNotice, contains('still-cloud-account.json'));
    expect(service.exportCalls, 1);
    expect(await owner.deleteCloudAccount(), isFalse);
    expect(owner.accountDataError, 'billing_account_in_use');
    expect(owner.signedIn, isTrue);
    expect(owner.preferences.enabled, isTrue);
    service.refuseDeletion = false;
    expect(await owner.deleteCloudAccount(), isTrue);
    expect(service.deleteCalls, 1);
    expect(owner.accountDataNotice, 'deleted');
    expect(owner.signedIn, isFalse);
    expect(owner.preferences.enabled, isFalse);
    expect(data.commits, 0);
  });

  test('allSyncDevices preserves revoked entries while syncDevices excludes them and revoke marks revoked', () async {
    owner.dispose();
    final service = _DevicesFakeSyncService([
      SyncDevice(
        id: 'dev-local',
        name: 'Local',
        platform: 'windows',
        clientVersion: '0.1.5',
        lastSeenAt: DateTime.utc(2026, 12, 9, 10),
        revoked: false,
      ),
      SyncDevice(
        id: 'dev-active-mac',
        name: 'MacBook',
        platform: 'macos',
        clientVersion: '0.1.5',
        lastSeenAt: DateTime.utc(2026, 12, 9, 9),
        revoked: false,
      ),
      SyncDevice(
        id: 'dev-revoked-legacy',
        name: 'Old Mac',
        platform: 'macos',
        clientVersion: '0.1.4',
        lastSeenAt: DateTime.utc(2026, 12, 8, 9),
        revoked: true,
      ),
    ]);
    owner = AccountWorkspaceController(
      paths: PortablePaths.discover(root: root.path),
      service: service,
      data: data,
      onPreferencesChanged: persisted.add,
      onError: (_, __) {},
    );
    await owner.signIn();
    expect(owner.syncDevices.map((d) => d.id), ['dev-local', 'dev-active-mac']);
    expect(
      owner.allSyncDevices.map((d) => d.id),
      unorderedEquals(['dev-local', 'dev-active-mac', 'dev-revoked-legacy']),
    );

    final revoked = await owner.revokeSyncDevice('dev-active-mac');
    expect(revoked, isTrue);
    expect(owner.syncDevices.map((d) => d.id), ['dev-local']);
    expect(
      owner.allSyncDevices.firstWhere((d) => d.id == 'dev-active-mac').revoked,
      isTrue,
    );
  });

  testWidgets(
    'service configuration draft survives cancel and page remount without submitting',
    (tester) async {
      transport.ready = false;
      await tester.binding.setSurfaceSize(const Size(1200, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Widget page() => MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: AccountWorkspacePage(controller: owner)),
      );
      await tester.pumpWidget(page());
      await tester.tap(find.byKey(const ValueKey('configure-sync-service')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('sync-cloud-url')),
        'https://cloud.example.test',
      );
      await tester.enterText(
        find.byKey(const ValueKey('sync-oidc-issuer')),
        'https://identity.example.test',
      );
      await tester.enterText(
        find.byKey(const ValueKey('sync-oidc-client-id')),
        'desktop-client',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(page());
      await tester.tap(find.byKey(const ValueKey('configure-sync-service')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextFormField>(find.byKey(const ValueKey('sync-cloud-url')))
            .controller!
            .text,
        'https://cloud.example.test',
      );
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('sync-oidc-issuer')),
            )
            .controller!
            .text,
        'https://identity.example.test',
      );
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('sync-oidc-client-id')),
            )
            .controller!
            .text,
        'desktop-client',
      );
      expect(transport.configurations, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'background sync spins only sync-now-button and keeps account tools interactive',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late _GatedPullAccountService service;
      late AccountWorkspaceController localOwner;
      await tester.runAsync(() async {
        service = _GatedPullAccountService();
        localOwner = AccountWorkspaceController(
          paths: PortablePaths.discover(root: root.path),
          service: service,
          data: data,
          onPreferencesChanged: persisted.add,
          onError: (_, __) {},
        );
        await localOwner.initialize();
        await localOwner.signIn();
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: AccountWorkspacePage(controller: localOwner)),
          ),
        );
        await tester.pump();

        late Completer<void> pullGate;
        late Completer<void> enteredPull;
        late Future<void> syncFuture;
        await tester.runAsync(() async {
          pullGate = Completer<void>();
          enteredPull = Completer<void>();
          service.pullGate = pullGate;
          service.enteredPull = enteredPull;
          syncFuture = localOwner.synchronizeNow();
          await enteredPull.future;
        });
        await tester.pump();

        expect(localOwner.syncing, isTrue);
        expect(localOwner.authBusy, isFalse);

        // Sync button spins inside sync-now-button, NOT inside Hero actions.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('sync-now-button')),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
        expect(find.text('Sign out'), findsOneWidget);

        // Export & Delete buttons remain enabled during background sync.
        final exportBtn = tester.widget<ButtonStyleButton>(
          find.byKey(const ValueKey('export-account-data')),
        );
        final deleteBtn = tester.widget<ButtonStyleButton>(
          find.byKey(const ValueKey('delete-cloud-account')),
        );
        expect(exportBtn.onPressed, isNotNull);
        expect(deleteBtn.onPressed, isNotNull);

        await tester.runAsync(() async {
          pullGate.complete();
          await syncFuture;
        });
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        final gate = service.pullGate;
        if (gate != null && !gate.isCompleted) gate.complete();
        await tester.runAsync(() async {
          await localOwner.suspend();
          localOwner.dispose();
        });
      }
    },
  );
}

class _GatedPullAccountService extends FakeSyncService
    implements AccountDataSyncService {
  Completer<void>? pullGate;
  Completer<void>? enteredPull;
  final _accountData = FakeAccountDataSyncService();

  @override
  Future<SyncPullResult> pullChanges({
    required int cursor,
    int limit = 200,
  }) async {
    final entered = enteredPull;
    if (entered != null && !entered.isCompleted) entered.complete();
    await pullGate?.future;
    return super.pullChanges(cursor: cursor, limit: limit);
  }

  @override
  Future<SyncAccountExportInfo> exportAccountData() =>
      _accountData.exportAccountData();

  @override
  Future<void> deleteCloudAccount() => _accountData.deleteCloudAccount();
}

class _DevicesFakeSyncService extends FakeSyncService {
  _DevicesFakeSyncService(this._devices);

  final List<SyncDevice> _devices;

  @override
  String get deviceId => 'dev-local';

  @override
  Future<List<SyncDevice>> listDevices() async => List.of(_devices);

  @override
  Future<void> revokeDevice(String id) async {}
}
