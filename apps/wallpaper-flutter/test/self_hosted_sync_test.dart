import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/account_workspace/controller.dart';
import 'package:still_desktop/features/account_workspace/metadata_override_sync.dart';
import 'package:still_desktop/features/account_workspace/sync_data.dart';
import 'package:still_desktop/features/account_workspace/views/billing_panel.dart';
import 'package:still_desktop/features/account_workspace/views/workspace_page.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/services/sync/portable_store.dart';
import 'package:still_desktop/services/sync_coordinator.dart';
import 'package:still_desktop/services/sync_service.dart';

void main() {
  group('private network HTTP policy and password configuration', () {
    late Directory directory;
    late PortablePaths paths;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('still-self-hosted-');
      paths = PortablePaths.discover(root: directory.path);
      await paths.ensureLayout();
    });

    tearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    test('enforces HTTPS for public hosts while allowing opt-in LAN HTTP', () {
      for (final privateUrl in const [
        'http://192.168.1.42:8080',
        'http://10.0.0.5:8080',
        'http://172.16.0.10:8080',
        'http://100.64.12.34:8080',
        'http://still-nas.local:8080',
      ]) {
        expect(
          () => validateSyncRemoteUri(Uri.parse(privateUrl)),
          throwsA(
            isA<SyncServiceException>().having(
              (e) => e.code,
              'code',
              'insecure_service_configuration',
            ),
          ),
        );
        expect(
          () => validateSyncRemoteUri(
            Uri.parse(privateUrl),
            allowPrivateNetwork: true,
          ),
          returnsNormally,
        );
      }

      for (final publicHttp in const [
        'http://still.example.com',
        'http://8.8.8.8:8080',
        'http://100.128.0.1:8080',
      ]) {
        expect(
          () => validateSyncRemoteUri(
            Uri.parse(publicHttp),
            allowPrivateNetwork: true,
          ),
          throwsA(
            isA<SyncServiceException>().having(
              (e) => e.code,
              'code',
              'insecure_service_configuration',
            ),
          ),
        );
      }
    });

    test('persists password mode without issuer or clientId', () async {
      final service = PortableOidcSyncService(paths: paths);
      await service.configure(
        const SyncServiceConfiguration(
          cloudBaseUrl: 'http://192.168.1.25:8080',
          authMode: SyncAuthMode.password,
          allowInsecurePrivateNetwork: true,
        ),
      );
      expect(service.available, isTrue);
      expect(service.configuredAuthMode, SyncAuthMode.password);
      expect(service.currentConfiguration?.allowInsecurePrivateNetwork, isTrue);

      final reloaded = PortableOidcSyncService(paths: paths);
      expect(reloaded.available, isTrue);
      expect(reloaded.configuredAuthMode, SyncAuthMode.password);
      expect(
        reloaded.currentConfiguration?.cloudBaseUrl,
        'http://192.168.1.25:8080',
      );
    });
  });

  group('self-hosted password auth and token rotation transport', () {
    late Directory directory;
    late PortablePaths paths;
    late HttpServer server;
    late String baseUrl;
    HttpClient realHttpClient() => HttpOverrides.runWithHttpOverrides(
      HttpClient.new,
      _PassthroughHttpOverrides(),
    );
    var clockNow = DateTime.utc(2026, 11, 26, 10, 0);
    var registerCalls = 0;
    var loginCalls = 0;
    var refreshCalls = 0;
    var logoutCalls = 0;
    String? lastLogoutToken;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'still-self-hosted-net-',
      );
      paths = PortablePaths.discover(root: directory.path);
      await paths.ensureLayout();
      clockNow = DateTime.utc(2026, 11, 26, 10, 0);
      registerCalls = 0;
      loginCalls = 0;
      refreshCalls = 0;
      logoutCalls = 0;
      lastLogoutToken = null;

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://${server.address.address}:${server.port}';

      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch (request.uri.path) {
          case '/v1/server-info':
            response.write(
              jsonEncode({
                'service': 'still-cloud',
                'version': '0.1.0',
                'mode': 'self_hosted',
                'authModes': ['password'],
                'registrationEnabled': true,
                'inviteCodeRequired': false,
                'billingEnabled': false,
                'oidc': null,
                'syncEntities': [
                  'favorite',
                  'history',
                  'rotation_rule',
                  'source',
                  'preference',
                  'metadata_override',
                  'taste_profile',
                ],
                'limits': {
                  'maxBlobBytes': 26214400,
                  'maxUserBlobQuotaBytes': 4294967296,
                  'maxPushChanges': 100,
                },
              }),
            );
          case '/v1/auth/register':
            registerCalls++;
            final body =
                jsonDecode(await utf8.decoder.bind(request).join()) as Map;
            response.statusCode = HttpStatus.created;
            response.write(
              jsonEncode({
                'accessToken': 'access-reg-$registerCalls',
                'refreshToken': 'refresh-reg-$registerCalls',
                'tokenType': 'Bearer',
                'expiresIn': 120,
                'user': {
                  'id': 'local:u-1',
                  'email': body['email'],
                  'displayName': body['displayName'],
                },
              }),
            );
          case '/v1/auth/login':
            loginCalls++;
            final body =
                jsonDecode(await utf8.decoder.bind(request).join()) as Map;
            if (body['password'] != 'correct-pass-123') {
              response.statusCode = HttpStatus.unauthorized;
              response.write(
                jsonEncode({
                  'error': {
                    'code': 'invalid_credentials',
                    'message': 'invalid email or password',
                  },
                }),
              );
              break;
            }
            response.write(
              jsonEncode({
                'accessToken': 'access-login-$loginCalls',
                'refreshToken': 'refresh-login-$loginCalls',
                'tokenType': 'Bearer',
                'expiresIn': 3600,
                'user': {
                  'id': 'local:u-1',
                  'email': body['email'],
                  'displayName': 'Self Hosted Owner',
                },
              }),
            );
          case '/v1/auth/refresh':
            refreshCalls++;
            final body =
                jsonDecode(await utf8.decoder.bind(request).join()) as Map;
            expect(body['refreshToken'], 'refresh-reg-1');
            response.write(
              jsonEncode({
                'accessToken': 'access-rotated-$refreshCalls',
                'refreshToken': 'refresh-rotated-$refreshCalls',
                'tokenType': 'Bearer',
                'expiresIn': 3600,
                'user': {
                  'id': 'local:u-1',
                  'email': 'owner@home.test',
                  'displayName': null,
                },
              }),
            );
          case '/v1/auth/logout':
            logoutCalls++;
            final body =
                jsonDecode(await utf8.decoder.bind(request).join()) as Map;
            lastLogoutToken = body['refreshToken'] as String?;
            response.statusCode = HttpStatus.noContent;
          case '/v1/account':
            response.write(
              jsonEncode({'id': 'local:u-1', 'email': 'owner@home.test'}),
            );
          case '/v1/entitlement':
            response.write(
              jsonEncode({
                'plan': 'self_hosted',
                'status': 'active',
                'source': 'self_hosted',
                'validUntil': null,
                'features': {'sync': true},
                'active': true,
              }),
            );
          case '/v1/billing':
            response.write(
              jsonEncode({
                'available': false,
                'canManage': false,
                'hasActiveSubscription': false,
              }),
            );
          case '/v1/devices':
            response.write(jsonEncode(const <Object?>[]));
          case final path when path.startsWith('/v1/devices/'):
            final deviceId = Uri.decodeComponent(path.split('/').last);
            final body =
                jsonDecode(await utf8.decoder.bind(request).join()) as Map;
            response.write(
              jsonEncode({
                'deviceId': deviceId,
                'name': body['name'],
                'platform': body['platform'],
                'clientVersion': body['clientVersion'],
                'createdAt': '2026-11-26T10:00:00Z',
                'lastSeenAt': '2026-11-26T10:00:00Z',
                'revokedAt': null,
              }),
            );
          default:
            response.statusCode = HttpStatus.notFound;
            response.write(
              jsonEncode({
                'error': {'code': 'not_found', 'message': 'not found'},
              }),
            );
        }
        await response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    test('probes server, registers, refreshes via rotation, resolves endpoint, and logs out', () async {
      final service = PortableOidcSyncService(
        paths: paths,
        httpClientFactory: realHttpClient,
        clock: () => clockNow,
      );
      final info = await service.probeServer(baseUrl);
      expect(info.isSelfHosted, isTrue);
      expect(info.preferredAuthMode, SyncAuthMode.password);
      expect(info.billingEnabled, isFalse);
      expect(info.syncEntities, contains('metadata_override'));
      expect(info.syncEntities, contains('taste_profile'));

      await service.configure(
        SyncServiceConfiguration(
          cloudBaseUrl: baseUrl,
          authMode: info.preferredAuthMode,
        ),
      );

      final registered = await service.registerWithPassword(
        email: 'owner@home.test',
        password: 'correct-pass-123',
      );
      expect(registered.accountId, 'local:u-1');
      expect(registered.displayName, 'owner@home.test');
      expect(registered.planName, 'self_hosted');
      expect(registerCalls, 1);

      // Advance clock past access token expiry -> triggers refresh rotation
      clockNow = clockNow.add(const Duration(minutes: 5));
      final endpoint = await service.resolveAuthorizedEndpoint();
      expect(endpoint.baseUrl.toString(), baseUrl);
      expect(endpoint.accessToken, 'access-rotated-1');
      expect(refreshCalls, 1);

      await service.signOut();
      expect(logoutCalls, 1);
      expect(lastLogoutToken, 'refresh-rotated-1');

      final loggedIn = await service.signInWithPassword(
        email: 'owner@home.test',
        password: 'correct-pass-123',
      );
      expect(loggedIn.accountId, 'local:u-1');
      expect(loginCalls, 1);
    });

    testWidgets(
      'detects self-hosted server, keeps Server Settings reachable, signs in via password dialog, hides billing and signed-out checkboxes',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1440, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final service = PortableOidcSyncService(
          paths: paths,
          httpClientFactory: realHttpClient,
        );
        final controller = AccountWorkspaceController(
          paths: paths,
          service: service,
          data: _EmptySyncData(),
          onPreferencesChanged: (_) {},
          onError: (_, __) {},
        );
        addTearDown(() async {
          await controller.suspend();
          controller.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: AccountWorkspacePage(controller: controller)),
          ),
        );
        await tester.pumpAndSettle();

        // Signed out: 5 category checkboxes are hidden to keep page clean.
        expect(find.byType(CheckboxListTile), findsNothing);
        expect(
          find.byKey(const ValueKey('configure-sync-service')),
          findsOneWidget,
        );

        // Open Server Settings, enter URL, click Detect -> auto-selects password mode.
        await tester.tap(find.byKey(const ValueKey('configure-sync-service')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('sync-cloud-url')),
          baseUrl,
        );
        await tester.tap(find.byKey(const ValueKey('detect-sync-server')));
        await _pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('detected-server-banner'))
              .evaluate()
              .isNotEmpty,
        );

        expect(
          find.byKey(const ValueKey('detected-server-banner')),
          findsOneWidget,
        );
        // OIDC fields are hidden in password mode!
        expect(find.byKey(const ValueKey('sync-oidc-issuer')), findsNothing);
        expect(find.byKey(const ValueKey('sync-oidc-client-id')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('save-sync-configuration')));
        await _pumpUntil(
          tester,
          () => controller.syncAvailable && !controller.syncBusy,
        );
        await tester.pumpAndSettle();

        // Server Settings button MUST remain reachable even after configuring!
        expect(
          find.byKey(const ValueKey('configure-sync-service')),
          findsOneWidget,
        );
        expect(controller.syncAvailable, isTrue);
        expect(controller.configuredAuthMode, SyncAuthMode.password);

        // Tap Sign in -> opens in-app Email + Password dialog.
        await tester.tap(
          find.widgetWithText(FilledButton, 'Sign in or create account'),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('password-auth-email')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('password-auth-email')),
          'owner@home.test',
        );
        await tester.enterText(
          find.byKey(const ValueKey('password-auth-password')),
          'correct-pass-123',
        );
        await tester.tap(find.byKey(const ValueKey('password-auth-submit')));
        await _pumpUntil(
          tester,
          () => controller.signedIn && !controller.syncBusy,
        );
        await tester.pumpAndSettle();

        expect(controller.signedIn, isTrue);
        expect(find.text('owner@home.test'), findsOneWidget);
        // Billing panel is hidden in self-hosted mode.
        expect(find.byType(CloudBillingPanel), findsNothing);
        // Sync category checkboxes appear once signed in.
        expect(find.byType(CheckboxListTile), findsNWidgets(5));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  test('syncs metadata_override, strips file: URIs, and matches by assetId or contentHash', () async {
    const assetA = WallpaperAsset(
      id: 'asset-local-a',
      title: 'Original A',
      assetPath: '/tmp/a.jpg',
      sourceUri: 'file:///tmp/a.jpg',
      source: WallpaperSource.local,
      sourceDetail: 'local',
      width: 1920,
      height: 1080,
      fileSize: '1 MB',
      author: 'A',
      license: 'CC0',
      contentHash: 'hash-aaa-111',
      palette: [Colors.black],
    );
    const assetB = WallpaperAsset(
      id: 'asset-local-b',
      title: 'Original B',
      assetPath: '/tmp/b.jpg',
      sourceUri: 'https://example.test/b',
      source: WallpaperSource('org.wallpaper.source.unsplash', 'Unsplash'),
      sourceDetail: 'unsplash',
      width: 1920,
      height: 1080,
      fileSize: '2 MB',
      author: 'B',
      license: 'Unsplash',
      contentHash: 'hash-bbb-222',
      palette: [Colors.white],
    );
    final assetsById = {assetA.id: assetA, assetB.id: assetB};

    final repo = _MemoryMetadataRepository({
      assetA.id: LibraryMetadataDocument(
        assetId: assetA.id,
        revision: 'rev-1',
        original: LibraryMetadataValues.fromAsset(assetA),
        overrides: const {
          LibraryMetadataField.title: 'Renamed Morning Peak',
          LibraryMetadataField.description: 'Custom note',
          LibraryMetadataField.sourceUri: 'file:///secret/local/path.jpg',
        },
      ),
    });
    final metadata = LibraryMetadataService(
      const UnavailableCoreBridge('test'),
      repository: repo,
    );
    addTearDown(metadata.dispose);
    await metadata.load();

    // Snapshot strips file: URI and includes contentHash.
    final entities = buildMetadataOverrideEntities(
      documents: metadata.documents,
      lookupAsset: (id) => assetsById[id],
    );
    expect(entities, hasLength(1));
    expect(entities.single.type, 'metadata_override');
    expect(entities.single.id, assetA.id);
    expect(entities.single.payload['contentHash'], 'hash-aaa-111');
    final exportedOverrides =
        entities.single.payload['overrides']! as Map<String, Object?>;
    expect(exportedOverrides['title'], 'Renamed Morning Peak');
    expect(exportedOverrides['description'], 'Custom note');
    expect(exportedOverrides.containsKey('sourceUri'), isFalse);

    // Remote upsert matches assetB via contentHash (different assetId!) and strips file: URI.
    await applyRemoteMetadataOverride(
      change: RemoteSyncChange(
        sequence: 10,
        deviceId: 'other-pc',
        clientChangeId: '44444444-4444-4444-8444-444444444444',
        entityType: 'metadata_override',
        entityId: 'different-device-id-for-b',
        operation: 'upsert',
        payload: const {
          'assetId': 'different-device-id-for-b',
          'contentHash': 'hash-bbb-222',
          'overrides': {
            'title': 'Synced Ocean Sunset',
            'description': 'Synced from laptop',
            'sourceUri': 'file:///must/be/stripped.png',
          },
        },
        changedAt: DateTime.utc(2026, 11, 26),
        receivedAt: DateTime.utc(2026, 11, 26),
      ),
      metadata: metadata,
      lookupById: (id) => assetsById[id],
      assets: assetsById.values,
    );

    final docB = metadata.document(assetB.id)!;
    expect(docB.overrides[LibraryMetadataField.title], 'Synced Ocean Sunset');
    expect(
      docB.overrides[LibraryMetadataField.description],
      'Synced from laptop',
    );
    expect(docB.overrides.containsKey(LibraryMetadataField.sourceUri), isFalse);

    // Remote delete clears assetA overrides by assetId.
    await applyRemoteMetadataOverride(
      change: RemoteSyncChange(
        sequence: 11,
        deviceId: 'other-pc',
        clientChangeId: '55555555-5555-4555-8555-555555555555',
        entityType: 'metadata_override',
        entityId: assetA.id,
        operation: 'delete',
        changedAt: DateTime.utc(2026, 11, 26, 1),
        receivedAt: DateTime.utc(2026, 11, 26, 1),
      ),
      metadata: metadata,
      lookupById: (id) => assetsById[id],
      assets: assetsById.values,
    );
    expect(metadata.document(assetA.id)!.overrides, isEmpty);
  });
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100 && !ready(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(ready(), isTrue);
}

class _PassthroughHttpOverrides extends HttpOverrides {}

class _EmptySyncData implements AccountSyncData {
  @override
  Future<void> applyRemote(RemoteSyncChange change) async {}

  @override
  Future<void> persistRemote() async {}

  @override
  Future<List<SyncEntity>> readSnapshot() async => const [];
}

class _MemoryMetadataRepository implements LibraryMetadataRepository {
  _MemoryMetadataRepository(this._docs);

  final Map<String, LibraryMetadataDocument> _docs;
  int _rev = 2;

  @override
  bool get available => true;

  @override
  Future<List<LibraryMetadataDocument>> load() async => _docs.values.toList();

  @override
  Future<LibraryMetadataDocument> read(WallpaperAsset asset) async =>
      _docs[asset.id] ??
      LibraryMetadataDocument(
        assetId: asset.id,
        revision: 'rev-0',
        original: LibraryMetadataValues.fromAsset(asset),
        overrides: const {},
      );

  @override
  Future<LibraryMetadataDocument> save(
    WallpaperAsset asset, {
    required String expectedRevision,
    required Map<LibraryMetadataField, String?> patch,
  }) async {
    final current = await read(asset);
    final next = Map<LibraryMetadataField, String>.of(current.overrides);
    for (final entry in patch.entries) {
      if (entry.value == null) {
        next.remove(entry.key);
      } else {
        next[entry.key] = entry.value!;
      }
    }
    final updated = LibraryMetadataDocument(
      assetId: asset.id,
      revision: 'rev-${_rev++}',
      original: current.original,
      overrides: next,
    );
    _docs[asset.id] = updated;
    return updated;
  }

  @override
  Future<LibraryMetadataDocument> clear(
    WallpaperAsset asset, {
    required String expectedRevision,
  }) async {
    final current = await read(asset);
    final updated = LibraryMetadataDocument(
      assetId: asset.id,
      revision: 'rev-${_rev++}',
      original: current.original,
      overrides: const {},
    );
    _docs[asset.id] = updated;
    return updated;
  }
}
