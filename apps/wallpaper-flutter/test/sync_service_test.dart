import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/sync/machine_identity.dart';
import 'package:still_desktop/services/sync/oidc_client.dart';
import 'package:still_desktop/services/sync/portable_store.dart';
import 'package:still_desktop/services/sync_service.dart';

void main() {
  late Directory directory;
  late PortablePaths paths;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('still-sync-');
    paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('deterministic device identity survives data clear and version changes', () async {
    final first = PortableOidcSyncService(paths: paths);
    final second = PortableOidcSyncService(paths: paths);

    expect(first.available, isFalse);
    expect(first.deviceId, second.deviceId);
    expect(File(paths.syncDeviceFile).parent.path, paths.permissions);

    // Real OS machine ID is readable and matches RFC 4122 v5 formatting.
    final rawMachineId = readHardwareMachineIdSync();
    expect(rawMachineId, isNotNull);
    expect(rawMachineId!.trim(), isNotEmpty);
    expect(
      first.deviceId,
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );

    // Simulating clearing app data or switching to another install/version root
    // produces the exact same deviceId on this physical machine.
    final alternateDir = await Directory.systemTemp.createTemp('still-alt-');
    addTearDown(() async {
      if (await alternateDir.exists())
        await alternateDir.delete(recursive: true);
    });
    final alternatePaths = PortablePaths.discover(root: alternateDir.path);
    await alternatePaths.ensureLayout();
    final afterClear = PortableOidcSyncService(paths: alternatePaths);
    expect(afterClear.deviceId, first.deviceId);

    // Legacy random UUID on disk is healed back to the canonical ID.
    await File(paths.syncDeviceFile).writeAsString(
      '{"schemaVersion":1,"deviceId":"00000000-0000-4000-8000-000000000000"}\n',
    );
    final healed = PortableOidcSyncService(paths: paths);
    expect(healed.deviceId, first.deviceId);

    final rememberedId = first.deviceId;
    File(paths.syncDeviceFile).renameSync('${paths.syncDeviceFile}.bak');
    final recovered = PortableOidcSyncService(paths: paths);
    expect(recovered.deviceId, rememberedId);
  });

  test(
    'deriveDeterministicDeviceId is platform-scoped and privacy-preserving',
    () {
      final winA = deriveDeterministicDeviceId(
        platform: 'windows',
        machineId: 'AAA-BBB-111',
      );
      final winB = deriveDeterministicDeviceId(
        platform: 'WINDOWS',
        machineId: ' aaa-bbb-111 ',
      );
      final macA = deriveDeterministicDeviceId(
        platform: 'macos',
        machineId: 'AAA-BBB-111',
      );
      expect(winA, winB);
      expect(macA, isNot(winA));
      expect(winA.toLowerCase(), isNot(contains('aaa-bbb-111')));
    },
  );

  for (final fixture in [
    (status: 400, code: 'invalid_grant', cleared: true),
    (status: 503, code: 'temporarily_unavailable', cleared: false),
  ]) {
    test(
      'OAuth ${fixture.code} refresh ${fixture.cleared ? 'clears' : 'preserves'} remembered grant',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final base = 'http://127.0.0.1:${server.port}';
        var refreshes = 0;
        server.listen((request) async {
          request.response.headers.contentType = ContentType.json;
          if (request.uri.path == '/.well-known/openid-configuration') {
            request.response.write(
              jsonEncode({
                'authorization_endpoint': '$base/authorize',
                'token_endpoint': '$base/token',
              }),
            );
          } else if (request.uri.path == '/token') {
            final form = Uri.splitQueryString(
              await utf8.decoder.bind(request).join(),
            );
            expect(form['grant_type'], 'refresh_token');
            expect(form['refresh_token'], 'public-test-refresh-fixture');
            refreshes++;
            request.response.statusCode = fixture.status;
            request.response.write(
              jsonEncode({
                'error': fixture.code,
                'error_description': 'Public OAuth protocol fixture',
              }),
            );
          } else {
            request.response.statusCode = 404;
            request.response.write('{}');
          }
          await request.response.close();
        });
        final service = PortableOidcSyncService(paths: paths);
        await service.configure(
          SyncServiceConfiguration(
            cloudBaseUrl: base,
            issuer: base,
            clientId: 'fixture-client',
          ),
        );
        final store = SyncPortableStore(paths: paths, clock: DateTime.now);
        await store.writeSession(
          StoredSyncSession(
            accessToken: 'public-test-access-fixture',
            refreshToken: 'public-test-refresh-fixture',
            expiresAt: DateTime.now().toUtc().subtract(
              const Duration(seconds: 1),
            ),
            account: const SyncAccountSession(
              accountId: 'fixture-account',
              displayName: 'Fixture',
            ),
          ),
        );
        final restored = await service.restoreSession();
        expect(refreshes, 1);
        if (fixture.cleared) {
          expect(restored, isNull);
          expect(await store.readSession(), isNull);
        } else {
          expect(restored?.accountId, 'fixture-account');
          expect(
            (await store.readSession())?.refreshToken,
            'public-test-refresh-fixture',
          );
        }
      },
    );
  }

  test(
    'writes self-hosted public configuration inside the portable root',
    () async {
      final service = PortableOidcSyncService(paths: paths);

      await service.configure(
        const SyncServiceConfiguration(
          cloudBaseUrl: 'http://127.0.0.1:8080',
          issuer: 'http://localhost:9090',
          clientId: 'still-desktop',
        ),
      );

      expect(service.available, isTrue);
      expect(File(paths.syncConfigurationFile).parent.path, paths.sync);
      final document = jsonDecode(
        await File(paths.syncConfigurationFile).readAsString(),
      ) as Map<String, Object?>;
      expect(document['schemaVersion'], 1);
      expect(document['clientId'], 'still-desktop');
      expect(document.containsKey('clientSecret'), isFalse);

      await expectLater(
        service.configure(
          const SyncServiceConfiguration(
            cloudBaseUrl: 'http://remote.example.com',
            issuer: 'https://identity.example.com',
            clientId: 'still-desktop',
          ),
        ),
        throwsA(
          isA<SyncServiceException>().having(
            (error) => error.code,
            'code',
            'insecure_service_configuration',
          ),
        ),
      );
    },
  );

  test(
    'authorizes with PKCE, remembers the grant and transports changes',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://${server.address.address}:${server.port}';
      var tokenRequests = 0;
      var registeredDevice = '';
      var registrationAttempts = 0;
      var registeredReactivate = false;
      var exportRequests = 0;
      var accountDeleted = false;
      String? pushedAuthorization;

      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch (request.uri.path) {
          case '/.well-known/openid-configuration':
            response.write(
              jsonEncode({
                'authorization_endpoint': '$base/authorize',
                'token_endpoint': '$base/token',
              }),
            );
          case '/token':
            tokenRequests++;
            final body = await utf8.decoder.bind(request).join();
            final form = Uri.splitQueryString(body);
            expect(form['client_id'], 'still-desktop-test');
            if (form['grant_type'] == 'authorization_code') {
              expect(form['code'], 'test-code');
              expect(form['code_verifier'], isNotEmpty);
            }
            response.write(
              jsonEncode({
                'access_token': 'access-$tokenRequests',
                'refresh_token': 'remembered-refresh',
                'expires_in': 3600,
                'token_type': 'Bearer',
              }),
            );
          case '/v1/account':
            expect(
              request.headers.value(HttpHeaders.authorizationHeader),
              'Bearer access-1',
            );
            if (request.method == 'DELETE') {
              expect(request.uri.queryParameters['confirm'], 'DELETE');
              accountDeleted = true;
              response.statusCode = HttpStatus.noContent;
            } else {
              response.write(
                jsonEncode({'id': 'account-1', 'email': 'still@example.com'}),
              );
            }
          case '/v1/account/export':
            exportRequests++;
            expect(request.uri.queryParameters['limit'], '20');
            expect(
              request.headers.value(HttpHeaders.authorizationHeader),
              'Bearer access-1',
            );
            if (exportRequests == 1) {
              expect(request.uri.queryParameters['cursor'], '0');
              expect(
                request.uri.queryParameters.containsKey('throughCursor'),
                isFalse,
              );
              response.write(
                jsonEncode({
                  'format': 'still-cloud-account-export-page',
                  'version': 1,
                  'exportedAt': '2026-08-05T02:00:00Z',
                  'throughCursor': 5,
                  'cursor': 4,
                  'hasMore': true,
                  'account': {'id': 'account-1', 'email': 'still@example.com'},
                  'entitlement': {'plan': 'pro', 'status': 'active'},
                  'devices': const <Object?>[],
                  'changes': [
                    {
                      'sequence': 4,
                      'deviceId': registeredDevice,
                      'clientChangeId': '11111111-1111-4111-8111-111111111111',
                      'entityType': 'favorite',
                      'entityId': 'wallpaper-1',
                      'operation': 'upsert',
                      'payload': {'favorite': true},
                      'changedAt': '2026-08-05T00:00:00Z',
                      'receivedAt': '2026-08-05T00:00:01Z',
                    },
                  ],
                }),
              );
            } else {
              expect(request.uri.queryParameters['cursor'], '4');
              expect(request.uri.queryParameters['throughCursor'], '5');
              response.write(
                jsonEncode({
                  'format': 'still-cloud-account-export-page',
                  'version': 1,
                  'exportedAt': '2026-08-05T02:00:01Z',
                  'throughCursor': 5,
                  'cursor': 5,
                  'hasMore': false,
                  'changes': [
                    {
                      'sequence': 5,
                      'deviceId': 'remote-device',
                      'clientChangeId': '22222222-2222-4222-8222-222222222222',
                      'entityType': 'favorite',
                      'entityId': 'wallpaper-2',
                      'operation': 'upsert',
                      'payload': {'favorite': true},
                      'changedAt': '2026-08-05T01:00:00Z',
                      'receivedAt': '2026-08-05T01:00:01Z',
                    },
                  ],
                }),
              );
            }
          case '/v1/entitlement':
            response.write(
              jsonEncode({
                'plan': 'pro',
                'status': 'active',
                'features': {'sync': true},
                'active': true,
              }),
            );
          case final path when path.startsWith('/v1/devices/'):
            registeredDevice = Uri.decodeComponent(path.split('/').last);
            if (request.method == 'DELETE') {
              response.statusCode = HttpStatus.noContent;
            } else {
              registrationAttempts++;
              final payload = jsonDecode(
                await utf8.decoder.bind(request).join(),
              );
              registeredReactivate = payload['reactivate'] == true;
              response.write(
                jsonEncode({
                  'deviceId': registeredDevice,
                  'name': payload['name'],
                  'platform': payload['platform'],
                  'clientVersion': payload['clientVersion'],
                  'createdAt': '2026-08-05T00:00:00Z',
                  'lastSeenAt': '2026-08-05T00:00:00Z',
                  'revokedAt': null,
                }),
              );
            }
          case '/v1/sync/push':
            pushedAuthorization = request.headers.value(
              HttpHeaders.authorizationHeader,
            );
            final payload = jsonDecode(await utf8.decoder.bind(request).join());
            expect(payload['deviceId'], registeredDevice);
            response.write(
              jsonEncode({
                'accepted': [
                  {
                    'clientChangeId': '11111111-1111-4111-8111-111111111111',
                    'sequence': 4,
                  },
                ],
                'cursor': 4,
              }),
            );
          case '/v1/sync/pull':
            expect(request.uri.queryParameters['deviceId'], registeredDevice);
            expect(request.uri.queryParameters['cursor'], '4');
            response.write(
              jsonEncode({
                'changes': [
                  {
                    'sequence': 5,
                    'deviceId': 'remote-device',
                    'clientChangeId': '22222222-2222-4222-8222-222222222222',
                    'entityType': 'favorite',
                    'entityId': 'wallpaper-2',
                    'operation': 'upsert',
                    'payload': {'favorite': true},
                    'changedAt': '2026-08-05T01:00:00Z',
                    'receivedAt': '2026-08-05T01:00:01Z',
                  },
                ],
                'cursor': 5,
                'hasMore': false,
              }),
            );
          case '/v1/devices':
            response.write(
              jsonEncode([
                {
                  'deviceId': registeredDevice,
                  'name': 'Test device',
                  'platform': 'linux',
                  'clientVersion': '0.1.0',
                  'createdAt': '2026-08-05T00:00:00Z',
                  'lastSeenAt': '2026-08-05T01:00:00Z',
                  'revokedAt': null,
                },
              ]),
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

      await File(paths.syncConfigurationFile).writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'cloudBaseUrl': base,
          'issuer': base,
          'clientId': 'still-desktop-test',
          'scopes': ['openid', 'email', 'offline_access'],
        }),
      );

      late Uri authorizationUri;
      final service = PortableOidcSyncService(
        paths: paths,
        openExternal: (uri) async {
          authorizationUri = Uri.parse(uri);
          unawaited(_completeLoopbackAuthorization(authorizationUri));
          return true;
        },
      );
      final session = await service.signIn();

      expect(session.accountId, 'account-1');
      expect(session.displayName, 'still@example.com');
      expect(session.planName, 'pro');
      expect(authorizationUri.queryParameters['code_challenge_method'], 'S256');
      expect(authorizationUri.queryParameters['code_challenge'], isNotEmpty);
      expect(authorizationUri.queryParameters['prompt'], isNull);
      expect(registrationAttempts, 1);
      expect(registeredReactivate, isTrue);
      expect(registeredDevice, service.deviceId);
      expect(await File(paths.syncSessionFile).exists(), isTrue);
      if (Platform.isLinux || Platform.isMacOS) {
        expect(FileStat.statSync(paths.permissions).mode & 0xfff, 0x1c0);
        expect(FileStat.statSync(paths.syncSessionFile).mode & 0xfff, 0x180);
        expect(FileStat.statSync(paths.syncDeviceFile).mode & 0xfff, 0x180);
      }

      final push = await service.pushChanges([
        SyncChange(
          clientChangeId: '11111111-1111-4111-8111-111111111111',
          entityType: 'favorite',
          entityId: 'wallpaper-1',
          operation: 'upsert',
          payload: const {'favorite': true},
          changedAt: DateTime.utc(2026, 8, 5),
        ),
      ]);
      expect(push.cursor, 4);
      expect(
        push.acceptedIds,
        contains('11111111-1111-4111-8111-111111111111'),
      );
      expect(pushedAuthorization, 'Bearer access-1');

      final pull = await service.pullChanges(cursor: 4);
      expect(pull.cursor, 5);
      expect(pull.hasMore, isFalse);
      expect(pull.changes.single.entityId, 'wallpaper-2');
      expect(pull.changes.single.payload, {'favorite': true});

      final hasRemote = await service.waitForRemoteChanges(
        cursor: 4,
        waitSeconds: 15,
      );
      expect(hasRemote, isTrue);

      final devices = await service.listDevices();
      expect(devices.single.id, registeredDevice);
      expect(devices.single.revoked, isFalse);

      final export = await service.exportAccountData();
      final exportFile = File(export.path);
      final exported =
          jsonDecode(await exportFile.readAsString()) as Map<String, Object?>;
      expect(exportRequests, 2);
      expect(exportFile.parent.path, paths.exports);
      expect(export.changeCount, 2);
      expect(export.bytes, greaterThan(0));
      expect(exported['format'], 'still-cloud-account-export');
      expect((exported['changes'] as List), hasLength(2));
      expect(await File('${export.path}.tmp').exists(), isFalse);

      await File(paths.syncSessionFile).rename('${paths.syncSessionFile}.bak');
      final restored = PortableOidcSyncService(
        paths: paths,
        openExternal: (_) => throw StateError('must not prompt'),
      );
      expect((await restored.restoreSession())?.accountId, 'account-1');
      if (Platform.isLinux || Platform.isMacOS) {
        expect(FileStat.statSync(paths.syncSessionFile).mode & 0xfff, 0x180);
      }
      expect(restored.deviceId, service.deviceId);

      await restored.deleteCloudAccount();
      expect(accountDeleted, isTrue);
      expect(await File(paths.syncSessionFile).exists(), isFalse);
    },
  );

  test('OIDC authorization URL supports registration prompt and kc_idp_hint and server info parses socialProviders', () {
    final config = SyncEndpointConfiguration(
      cloudBaseUrl: Uri.parse('https://still.numolen.com'),
      issuer: Uri.parse('https://id.numolen.com/realms/still'),
      clientId: 'still-desktop',
    );
    final registerUri = OidcAuthClient.buildAuthorizationUri(
      authorizationEndpoint: Uri.parse(
        'https://id.numolen.com/realms/still/protocol/openid-connect/auth',
      ),
      configuration: config,
      redirectUri: Uri.parse('http://127.0.0.1:43210/callback'),
      state: 'state-1',
      challenge: 'challenge-1',
      register: true,
      idpHint: 'Google',
    );
    expect(registerUri.queryParameters['prompt'], 'create');
    expect(registerUri.queryParameters['kc_idp_hint'], 'Google');
    expect(registerUri.queryParameters['client_id'], 'still-desktop');

    final plainUri = OidcAuthClient.buildAuthorizationUri(
      authorizationEndpoint: Uri.parse(
        'https://id.numolen.com/realms/still/protocol/openid-connect/auth',
      ),
      configuration: config,
      redirectUri: Uri.parse('http://127.0.0.1:43210/callback'),
      state: 'state-2',
      challenge: 'challenge-2',
    );
    expect(plainUri.queryParameters.containsKey('prompt'), isFalse);
    expect(plainUri.queryParameters.containsKey('kc_idp_hint'), isFalse);

    final info = SyncServerInfo.fromJson({
      'service': 'still-cloud',
      'version': '0.1.0',
      'mode': 'hosted',
      'authModes': ['oidc'],
      'registrationEnabled': false,
      'inviteCodeRequired': false,
      'billingEnabled': true,
      'socialProviders': ['Google', 'apple', ''],
      'syncEntities': ['wallpaper_asset'],
    });
    expect(info.socialProviders, ['google', 'apple']);
  });

  group('PortableOidcSyncService.reconcileDevices', () {
    Future<HttpServer> startMockCloud({
      required Map<String, Map<String, Object?>> devicesById,
      required List<({String method, String deviceId, bool? reactivate})> ops,
    }) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      unawaited(
        server.forEach((request) async {
          final path = request.uri.path;
          final raw = await utf8.decoder.bind(request).join();
          request.response.headers.contentType = ContentType.json;
          if (request.method == 'GET' && path == '/v1/devices') {
            request.response.statusCode = 200;
            request.response.write(jsonEncode(devicesById.values.toList()));
          } else if (request.method == 'PUT' &&
              path.startsWith('/v1/devices/')) {
            final id = Uri.decodeComponent(path.substring('/v1/devices/'.length));
            final body = jsonDecode(raw) as Map<String, Object?>;
            final reactivate = body['reactivate'] == true;
            ops.add((method: 'PUT', deviceId: id, reactivate: reactivate));
            final existing = devicesById[id];
            if (existing != null &&
                existing['revokedAt'] != null &&
                !reactivate) {
              request.response.statusCode = HttpStatus.forbidden;
              request.response.write(
                jsonEncode({
                  'error': {'code': 'forbidden', 'message': 'revoked'},
                }),
              );
            } else {
              final next = {
                'deviceId': id,
                'name': body['name'],
                'platform': body['platform'],
                'clientVersion': body['clientVersion'],
                'createdAt': '2026-12-09T00:00:00Z',
                'lastSeenAt': '2026-12-09T10:00:00Z',
                'revokedAt': null,
                if (body['p2pMetadata'] != null)
                  'p2pMetadata': body['p2pMetadata'],
              };
              devicesById[id] = next;
              request.response.statusCode = 200;
              request.response.write(jsonEncode(next));
            }
          } else if (request.method == 'DELETE' &&
              path.startsWith('/v1/devices/')) {
            final id = Uri.decodeComponent(path.substring('/v1/devices/'.length));
            ops.add((method: 'DELETE', deviceId: id, reactivate: null));
            final existing = devicesById[id];
            if (existing == null) {
              request.response.statusCode = HttpStatus.notFound;
            } else {
              devicesById[id] = {
                ...existing,
                'revokedAt': '2026-12-09T10:05:00Z',
              };
              request.response.statusCode = HttpStatus.noContent;
            }
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          await request.response.close();
        }),
      );
      return server;
    }

    Future<void> seedConfigAndSession(int port) async {
      final base = 'http://127.0.0.1:$port';
      await File(paths.syncConfigurationFile).writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'authMode': 'password',
          'cloudBaseUrl': base,
          'allowInsecurePrivateNetwork': true,
        }),
      );
      await File(paths.syncSessionFile).writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'data': {
            'accessToken': 'access-1',
            'refreshToken': 'refresh-1',
            'expiresAt': '2099-01-01T00:00:00Z',
            'account': {'accountId': 'acct-1', 'displayName': 'owner@test'},
          },
        }),
      );
    }

    test(
      'in-place upgrade from legacy UUIDv4 registers canonical UUIDv5 without reactivate, revokes superseded UUIDv4, and preserves peer devices',
      () async {
        const legacyId = '15ad3e80-e017-4b91-aa7b-237d612b8b8d';
        const canonicalId = 'd9d30b77-ea76-5c4b-adf5-8b6d5378ce27';
        const peerMacId = '941d8c9d-5314-5cf2-986e-2d64f175545f';

        await File(paths.syncDeviceFile).writeAsString(
          jsonEncode({'schemaVersion': 1, 'deviceId': legacyId}),
        );
        final devicesById = <String, Map<String, Object?>>{
          legacyId: {
            'deviceId': legacyId,
            'name': 'OTHER-NAME',
            'platform': Platform.operatingSystem,
            'clientVersion': '0.1.4',
            'lastSeenAt': '2026-12-08T10:00:00Z',
            'revokedAt': null,
          },
          peerMacId: {
            'deviceId': peerMacId,
            'name': 'MacBook',
            'platform': 'macos',
            'clientVersion': '0.1.5',
            'lastSeenAt': '2026-12-09T09:00:00Z',
            'revokedAt': null,
          },
        };
        final ops = <({String method, String deviceId, bool? reactivate})>[];
        final server = await startMockCloud(devicesById: devicesById, ops: ops);
        await seedConfigAndSession(server.port);

        final service = PortableOidcSyncService(
          paths: paths,
          hardwareDeviceIdProvider: () => canonicalId,
        );
        expect(service.deviceId, canonicalId);
        final storedBefore =
            jsonDecode(await File(paths.syncDeviceFile).readAsString())
                as Map<String, Object?>;
        expect(storedBefore['supersededDeviceId'], legacyId);

        final reconciled = await service.reconcileDevices();
        expect(
          ops.where((o) => o.method == 'PUT').single,
          (method: 'PUT', deviceId: canonicalId, reactivate: false),
        );
        expect(
          ops.where((o) => o.method == 'DELETE').map((o) => o.deviceId),
          [legacyId],
        );
        expect(devicesById[canonicalId]?['revokedAt'], isNull);
        expect(devicesById[legacyId]?['revokedAt'], isNotNull);
        expect(devicesById[peerMacId]?['revokedAt'], isNull);
        expect(reconciled.where((d) => !d.revoked).map((d) => d.id).toSet(), {
          canonicalId,
          peerMacId,
        });

        final storedAfter =
            jsonDecode(await File(paths.syncDeviceFile).readAsString())
                as Map<String, Object?>;
        expect(storedAfter.containsKey('supersededDeviceId'), isFalse);
      },
    );

    test(
      'already-overwritten UUIDv5 reconciles missing registration and revokes legacy UUIDv4 duplicates matching local cert or hostname while keeping other hosts',
      () async {
        const canonicalId = 'd9d30b77-ea76-5c4b-adf5-8b6d5378ce27';
        const hostDupId = '763673fb-bc30-4196-97b7-ae7c0a289b12';
        const certDupId = 'aaaa1111-2222-4333-8444-555566667777';
        const otherV4Id = 'bbbb1111-2222-4333-8444-555566667777';
        const peerV5Id = '941d8c9d-5314-5cf2-986e-2d64f175545f';
        final localCert = '0' * 64;

        await File(paths.syncDeviceFile).writeAsString(
          jsonEncode({'schemaVersion': 1, 'deviceId': canonicalId}),
        );
        await File(
          '${paths.permissions}${Platform.pathSeparator}wallpaper-sync-peers.json',
        ).writeAsString(
          jsonEncode({'schemaVersion': 1, 'localCertificateSha256': localCert}),
        );

        final devicesById = <String, Map<String, Object?>>{
          hostDupId: {
            'deviceId': hostDupId,
            'name': Platform.localHostname,
            'platform': Platform.operatingSystem,
            'clientVersion': '0.1.5',
            'lastSeenAt': '2026-12-09T09:00:00Z',
            'revokedAt': null,
          },
          certDupId: {
            'deviceId': certDupId,
            'name': 'Renamed Old Entry',
            'platform': Platform.operatingSystem,
            'clientVersion': '0.1.5',
            'lastSeenAt': '2026-12-08T09:00:00Z',
            'revokedAt': null,
            'p2pMetadata': {'certificateSha256': localCert},
          },
          otherV4Id: {
            'deviceId': otherV4Id,
            'name': 'TOTALLY-DIFFERENT-HOST',
            'platform': Platform.operatingSystem,
            'clientVersion': '0.1.4',
            'lastSeenAt': '2026-12-07T09:00:00Z',
            'revokedAt': null,
            'p2pMetadata': {'certificateSha256': 'f' * 64},
          },
          peerV5Id: {
            'deviceId': peerV5Id,
            'name': Platform.localHostname,
            'platform': Platform.operatingSystem,
            'clientVersion': '0.1.5',
            'lastSeenAt': '2026-12-09T09:00:00Z',
            'revokedAt': null,
          },
        };
        final ops = <({String method, String deviceId, bool? reactivate})>[];
        final server = await startMockCloud(devicesById: devicesById, ops: ops);
        await seedConfigAndSession(server.port);

        final service = PortableOidcSyncService(
          paths: paths,
          hardwareDeviceIdProvider: () => canonicalId,
        );
        final reconciled = await service.reconcileDevices();
        expect(devicesById[canonicalId]?['revokedAt'], isNull);
        expect(devicesById[hostDupId]?['revokedAt'], isNotNull);
        expect(devicesById[certDupId]?['revokedAt'], isNotNull);
        expect(devicesById[otherV4Id]?['revokedAt'], isNull);
        expect(devicesById[peerV5Id]?['revokedAt'], isNull);
        expect(reconciled.where((d) => !d.revoked).map((d) => d.id).toSet(), {
          canonicalId,
          otherV4Id,
          peerV5Id,
        });
      },
    );

    test(
      'explicitly revoked canonical UUIDv5 throws forbidden reauthorizationRequired without silent reactivation',
      () async {
        const canonicalId = 'd9d30b77-ea76-5c4b-adf5-8b6d5378ce27';
        await File(paths.syncDeviceFile).writeAsString(
          jsonEncode({'schemaVersion': 1, 'deviceId': canonicalId}),
        );
        final devicesById = <String, Map<String, Object?>>{
          canonicalId: {
            'deviceId': canonicalId,
            'name': Platform.localHostname,
            'platform': Platform.operatingSystem,
            'clientVersion': '0.1.5',
            'lastSeenAt': '2026-12-09T09:00:00Z',
            'revokedAt': '2026-12-09T10:00:00Z',
          },
        };
        final ops = <({String method, String deviceId, bool? reactivate})>[];
        final server = await startMockCloud(devicesById: devicesById, ops: ops);
        await seedConfigAndSession(server.port);

        final service = PortableOidcSyncService(
          paths: paths,
          hardwareDeviceIdProvider: () => canonicalId,
        );
        await expectLater(
          service.reconcileDevices(),
          throwsA(
            isA<SyncServiceException>()
                .having((e) => e.statusCode, 'statusCode', HttpStatus.forbidden)
                .having(
                  (e) => e.reauthorizationRequired,
                  'reauthorizationRequired',
                  isTrue,
                ),
          ),
        );
        expect(ops, isEmpty);
      },
    );
  });
}

Future<void> _completeLoopbackAuthorization(Uri authorizationUri) async {
  final redirect = Uri.parse(authorizationUri.queryParameters['redirect_uri']!);
  final callback = redirect.replace(
    queryParameters: {
      'code': 'test-code',
      'state': authorizationUri.queryParameters['state']!,
    },
  );
  final client = HttpClient();
  try {
    final request = await client.getUrl(callback);
    final response = await request.close();
    await response.drain<void>();
  } finally {
    client.close(force: true);
  }
}
