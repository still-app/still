// Opt-in against the owned Keycloak/Cloud fixture. Browser login is real.
@Tags(['manual'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_http.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/private_storage.dart';
import 'package:still_desktop/services/sync/portable_store.dart';
import 'package:still_desktop/services/sync_service.dart';

void main() {
  final env = Platform.environment;
  test(
    'real Keycloak browser PKCE, claims, refresh and revoked-session recovery',
    () async {
      HttpOverrides.global = null;
      final root = Directory(env['STILL_OIDC_LIVE_ROOT']!).absolute;
      expect(await Directory('${root.path}/profile').exists(), isFalse);
      final fixture = jsonDecode(
        await File('${root.path}/fixture.json').readAsString(),
      ) as Map;
      final issuer = fixture['issuer'] as String;
      final cloud = Uri.parse(fixture['cloud'] as String);
      final paths = PortablePaths.discover(root: '${root.path}/profile');
      await paths.ensureLayout();
      final control = Directory('${root.path}/client/control');
      await ensurePrivateDirectory(control.path);
      final report = <String, Object?>{
        'platform': Platform.operatingSystem,
        'provider': 'real Keycloak 26.8.2',
        'loopback_http_only': true,
        'external_browser_launch_injected': true,
        'smtp_exercised': false,
        'public_https_exercised': false,
      };
      var negativeState = true;
      final negativeResponse = Completer<int>();
      final service = PortableOidcSyncService(
        paths: paths,
        openExternal: (url) async {
          final authorization = Uri.parse(url);
          expect(
            authorization.queryParameters['code_challenge_method'],
            'S256',
          );
          expect(authorization.queryParameters['code_challenge'], isNotEmpty);
          expect(authorization.queryParameters['state'], isNotEmpty);
          if (negativeState) {
            final callback =
                Uri.parse(authorization.queryParameters['redirect_uri']!)
                    .replace(
                      queryParameters: {
                        'state': 'incorrect-state',
                        'code': 'invalid-code',
                      },
                    );
            unawaited(() async {
              final client = HttpClient();
              try {
                final response = await (await client.getUrl(callback)).close();
                await response.drain<void>();
                negativeResponse.complete(response.statusCode);
              } catch (error, stack) {
                negativeResponse.completeError(error, stack);
              } finally {
                client.close(force: true);
              }
            }());
          } else {
            await writePrivateText('${control.path}/authorization-url', url);
          }
          return true;
        },
      );
      Future<Map<String, Object?>> form(
        String clientId,
        String username,
      ) async {
        final client = HttpClient();
        try {
          final request = await client.postUrl(
            Uri.parse('$issuer/protocol/openid-connect/token'),
          );
          request.headers.contentType = ContentType(
            'application',
            'x-www-form-urlencoded',
          );
          request.write(
            Uri(
              queryParameters: {
                'grant_type': 'password',
                'client_id': clientId,
                'username': username,
                'password': fixture['publicFixturePassword'] as String,
                'scope': 'openid email',
              },
            ).query,
          );
          final response = await request.close();
          final value = (jsonDecode(
            await utf8.decoder.bind(response).join(),
          ) as Map).cast<String, Object?>();
          return {'status': response.statusCode, ...value};
        } finally {
          client.close(force: true);
        }
      }

      Future<int> accountStatus(String token) async =>
          (await executeAuthorizedCloudHttp(
            clientFactory: HttpClient.new,
            baseUrl: cloud,
            bearerToken: token,
            method: 'GET',
            path: '/v1/account',
          )).statusCode;
      Map<String, Object?> jwtPart(String token, int part) => (jsonDecode(
        utf8.decode(
          base64Url.decode(base64Url.normalize(token.split('.')[part])),
        ),
      ) as Map).cast<String, Object?>();
      try {
        await service.configure(
          SyncServiceConfiguration(
            cloudBaseUrl: cloud.toString(),
            issuer: issuer,
            clientId: 'still-desktop',
          ),
        );
        final info = await service.probeServer(cloud.toString());
        expect(info.mode, 'hosted');
        expect(info.supportsOidc, isTrue);
        expect(info.supportsPassword, isFalse);
        expect(info.billingEnabled, isFalse);
        await expectLater(
          service.signIn(),
          throwsA(
            isA<SyncServiceException>().having(
              (e) => e.code,
              'code',
              'invalid_authorization_state',
            ),
          ),
        );
        expect(await negativeResponse.future, 400);
        expect(
          await SyncPortableStore(
            paths: paths,
            clock: DateTime.now,
          ).readSession(),
          isNull,
        );
        report['incorrect_callback_state_rejected_before_session_write'] =
            'passed';
        negativeState = false;
        final signedIn = await service.signIn();
        expect(signedIn.accountId, isNotEmpty);
        expect(signedIn.planName, 'preview');
        report['real_browser_pkce_and_loopback_code_exchange'] = 'passed';
        await File('${control.path}/authorization-url').delete();
        final auth = await service.resolveAuthorizedEndpoint();
        final claims = jwtPart(auth.accessToken, 1);
        expect(jwtPart(auth.accessToken, 0)['alg'], 'RS256');
        expect(claims['iss'], issuer);
        expect(claims['email_verified'], isTrue);
        expect(
          claims['aud'] is List ? claims['aud'] as List : [claims['aud']],
          contains('still-api'),
        );
        expect(await accountStatus(auth.accessToken), 200);
        final devices = await service.listDevices();
        expect(devices.single.id, service.deviceId);
        final change = SyncChange(
          clientChangeId: '33333333-3333-4333-8333-333333333333',
          entityType: 'preference',
          entityId: 'oidc-real-http',
          operation: 'upsert',
          payload: {'value': 'verified'},
          changedAt: DateTime.now().toUtc(),
        );
        final first = await service.pushChanges([change]);
        expect((await service.pushChanges([change])).cursor, first.cursor);
        expect((await service.exportAccountData()).changeCount, 1);
        report['real_signed_claims_device_sync_and_export'] = 'passed';
        final wrongAudience = await form(
          'verification-wrong-audience',
          'fixture-good',
        );
        expect(wrongAudience['status'], 200);
        expect(
          await accountStatus(wrongAudience['access_token'] as String),
          401,
        );
        final unverified = await form(
          'verification-protocol',
          'fixture-unverified',
        );
        expect(unverified['status'], 200);
        expect(
          jwtPart(unverified['access_token'] as String, 1)['email_verified'],
          isFalse,
        );
        expect(await accountStatus(unverified['access_token'] as String), 403);
        final blockedGrant = await form('still-desktop', 'fixture-good');
        expect(blockedGrant['status'], 400);
        expect(blockedGrant['error'], 'unauthorized_client');
        final parts = auth.accessToken.split('.');
        final altered = {...claims, 'sub': 'different-fixture-principal'};
        parts[1] = base64Url
            .encode(utf8.encode(jsonEncode(altered)))
            .replaceAll('=', '');
        expect(await accountStatus(parts.join('.')), 401);
        report['wrong_audience_unverified_email_modified_signature_rejected'] =
            'passed';
        report['desktop_password_grant_disabled'] = 'passed';
        final refreshed = await Future.wait(
          List.generate(
            4,
            (_) => service.resolveAuthorizedEndpoint(forceRefresh: true),
          ),
        );
        expect(refreshed.map((r) => r.accessToken).toSet(), hasLength(1));
        final restored = PortableOidcSyncService(paths: paths);
        expect(
          (await restored.restoreSession())?.accountId,
          signedIn.accountId,
        );
        await restored.refreshAccount();
        report['concurrent_real_refresh_and_new_client_restore'] = 'passed';
        final store = SyncPortableStore(paths: paths, clock: DateTime.now);
        final before = await store.readSession();
        // Keycloak's fixture lifetime is 90 seconds. Real elapsed time brings the
        // persisted grant inside the production client's one-minute refresh window.
        final refreshAt = before!.expiresAt.subtract(
          const Duration(seconds: 58),
        );
        final refreshWait = refreshAt.difference(DateTime.now().toUtc());
        if (refreshWait > Duration.zero)
          await Future<void>.delayed(refreshWait);
        await restored.resolveAuthorizedEndpoint();
        final current = await store.readSession();
        expect(current!.refreshToken, isNot(before.refreshToken));
        report['wall_clock_proactive_refresh_rotates_persisted_grant'] =
            'passed';
        final client = HttpClient();
        try {
          final request = await client.postUrl(
            Uri.parse('$issuer/protocol/openid-connect/revoke'),
          );
          request.headers.contentType = ContentType(
            'application',
            'x-www-form-urlencoded',
          );
          request.write(
            Uri(
              queryParameters: {
                'client_id': 'still-desktop',
                'token': current.refreshToken!,
                'token_type_hint': 'refresh_token',
              },
            ).query,
          );
          final response = await request.close();
          await response.drain<void>();
          expect(response.statusCode, 200);
        } finally {
          client.close(force: true);
        }
        final recovery = PortableOidcSyncService(
          paths: paths,
          clock: () => DateTime.now().toUtc().add(const Duration(minutes: 2)),
        );
        expect(await recovery.restoreSession(), isNull);
        expect(await store.readSession(), isNull);
        report['provider_revoked_grant_requires_reauthorization_and_clears_session'] =
            'passed';
        final expiredAt =
            DateTime.fromMillisecondsSinceEpoch(
              (claims['exp'] as int) * 1000,
              isUtc: true,
            ).add(
              const Duration(seconds: 32),
            ); // Cloud JWT validator has 30s leeway.
        final expiryWait = expiredAt.difference(DateTime.now().toUtc());
        await writePrivateText(
          '${control.path}/waiting-for-expiry',
          expiredAt.toIso8601String(),
        );
        if (expiryWait > Duration.zero) await Future<void>.delayed(expiryWait);
        expect(await accountStatus(auth.accessToken), 401);
        report['real_expired_signed_access_token_rejected'] = 'passed';
        await service.signOut();
        expect(await service.restoreSession(), isNull);
        report['local_signout_session_clear'] = 'passed';
        report['passed'] = true;
      } catch (error) {
        report['passed'] = false;
        report['failure_type'] = error.runtimeType.toString();
        rethrow;
      } finally {
        await File('${root.path}/report.json').writeAsString(
          const JsonEncoder.withIndent('  ').convert(report),
          flush: true,
        );
      }
    },
    skip: env['STILL_OIDC_LIVE'] != '1',
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
