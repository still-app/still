// Opt-in integration against an isolated real server, never a production account.
@Tags(['manual'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/application/wallpaper_sync_auth.dart';
import 'package:still_desktop/features/account_workspace/controller.dart';
import 'package:still_desktop/features/account_workspace/sync_data.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/media_io.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/private_storage.dart';
import 'package:still_desktop/services/sync_coordinator.dart';
import 'package:still_desktop/services/sync_service.dart';

// This test verifies the real account controller/service and Cloud transport.
// Native workspace domain replication is deliberately not started or simulated.
class _NoDomainReplication implements AccountSyncData {
  @override
  Future<List<SyncEntity>> readSnapshot() =>
      throw UnsupportedError('No domain replication');
  @override
  Future<void> applyRemote(RemoteSyncChange change) =>
      throw UnsupportedError('No domain replication');
  @override
  Future<void> persistRemote() =>
      throw UnsupportedError('No domain replication');
}

void main() {
  final env = Platform.environment;
  test(
    'two clients use real self-hosted account, sync, media and revocation',
    () async {
      HttpOverrides.global = null;
      final role = env['STILL_CLOUD_ROLE']!;
      expect(['a', 'b'], contains(role));
      final root = Directory(env['STILL_CLOUD_CLIENT_ROOT']!).absolute;
      expect(await Directory('${root.path}/profile').exists(), isFalse);
      final paths = PortablePaths.discover(root: '${root.path}/profile');
      await paths.ensureLayout();
      final control = Directory('${paths.permissions}/two-endpoint-control');
      await ensurePrivateDirectory(control.path);
      await protectPrivateFile(
        env['STILL_CLOUD_FIXTURE_FILE']!,
        missingOk: false,
      );
      final fixture = jsonDecode(
        await File(env['STILL_CLOUD_FIXTURE_FILE']!).readAsString(),
      ) as Map;
      final url = fixture['url'] as String;
      final email = fixture['email'] as String;
      final password = fixture['password'] as String;
      final service = PortableOidcSyncService(paths: paths);
      final configuration = SyncServiceConfiguration(
        cloudBaseUrl: url,
        authMode: SyncAuthMode.password,
        allowInsecurePrivateNetwork: true,
      );
      await service.configure(configuration);
      final errors = <String>[];
      final account = AccountWorkspaceController(
        paths: paths,
        service: service,
        data: _NoDomainReplication(),
        onPreferencesChanged: (_) {},
        onError: (code, error) => errors.add(code),
      );
      final report = <String, Object?>{
        'platform': Platform.operatingSystem,
        'role': role,
        'mode': 'self_hosted',
        'private_http_opt_in': true,
        'https_exercised': false,
        'native_domain_replication_exercised': false,
      };
      Future<void> signal(
        String name, [
        Map<String, Object?> body = const {},
      ]) => writePrivateText('${control.path}/$name', jsonEncode(body));
      Future<Map<String, Object?>> waitFile(String name) async {
        final file = File('${control.path}/$name');
        final deadline = DateTime.now().add(const Duration(minutes: 3));
        while (!await file.exists()) {
          if (DateTime.now().isAfter(deadline))
            throw StateError('Timed out: $name');
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
        return (jsonDecode(await file.readAsString()) as Map)
            .cast<String, Object?>();
      }

      try {
        await signal('listening');
        final info = await service.probeServer(
          url,
          allowInsecurePrivateNetwork: true,
        );
        expect(info.isSelfHosted, isTrue);
        expect(info.supportsPassword, isTrue);
        expect(info.billingEnabled, isFalse);
        await account.initialize();
        if (role == 'a') {
          expect(
            await account.registerWithPassword(
              email: email,
              password: password,
              displayName: 'Private verification',
            ),
            isTrue,
          );
          await signal('registered', {'accountId': account.syncAccountId});
        } else {
          final registered = await waitFile('registered');
          expect(
            await account.signInWithPassword(email: email, password: password),
            isTrue,
          );
          expect(account.syncAccountId, registered['accountId']);
        }
        expect(account.signedIn, isTrue);
        expect(account.billingSupported, isFalse);
        expect(account.syncPlanName, 'self_hosted');
        report['real_account_controller_authentication'] = 'passed';
        final cloud = WallpaperSyncCloudTransport(
          auth: AccountWallpaperSyncCloudAuth(
            account: account,
            service: service,
          ),
        );
        final source = File(env['STILL_CLOUD_IMAGE']!);
        final hash = await computeFileSha256(source);
        await cloud.uploadBlob(
          sha256: hash,
          file: source,
          mimeType: 'image/png',
        );
        expect(await cloud.blobExists(hash), isTrue);
        final change = SyncChange(
          clientChangeId: role == 'a'
              ? '11111111-1111-4111-8111-111111111111'
              : '22222222-2222-4222-8222-222222222222',
          entityType: 'preference',
          entityId: 'verification.$role',
          operation: 'upsert',
          changedAt: DateTime.now().toUtc(),
          payload: {'value': 'verified-$role'},
        );
        final first = await service.pushChanges([change]);
        final duplicate = await service.pushChanges([change]);
        expect(first.acceptedIds, {change.clientChangeId});
        expect(duplicate.cursor, first.cursor);
        report['upload_and_idempotent_metadata_push'] = 'passed';
        Future<void> verifyRemote(Map<String, Object?> remote) async {
          final pull = await service.pullChanges(cursor: 0);
          expect(
            pull.changes.any(
              (c) =>
                  c.entityId == 'verification.${role == 'a' ? 'b' : 'a'}' &&
                  c.payload?['value'] == 'verified-${role == 'a' ? 'b' : 'a'}',
            ),
            isTrue,
          );
          final downloaded = File('${paths.temporary}/remote.png');
          final sink = downloaded.openWrite();
          try {
            await cloud.downloadBlob(
              sha256: remote['sha256'] as String,
              sink: sink,
            );
            await sink.flush();
          } finally {
            await sink.close();
          }
          expect(await computeFileSha256(downloaded), remote['sha256']);
          expect(await downloaded.length(), remote['bytes']);
          report['remote_metadata_pull_and_real_blob_hash'] = 'passed';
        }

        final own = <String, Object?>{
          'deviceId': service.deviceId,
          'sha256': hash,
          'bytes': await source.length(),
        };
        final issuedBeforeDeletion = await service.resolveAuthorizedEndpoint();
        Future<void> verifyDeletedToken() async {
          final response = await executeAuthorizedCloudHttp(
            clientFactory: HttpClient.new,
            baseUrl: issuedBeforeDeletion.baseUrl,
            bearerToken: issuedBeforeDeletion.accessToken,
            method: 'GET',
            path: '/v1/account',
          );
          expect(response.statusCode, 401);
          report['deleted_unexpired_access_token_rejected'] = 'passed';
        }

        if (role == 'b') {
          final a = await waitFile('a-ready');
          await verifyRemote(a);
          await signal('b-ready', own);
          await waitFile('revoked');
          await expectLater(
            service.pullChanges(cursor: 0),
            throwsA(
              isA<SyncServiceException>().having(
                (e) => e.statusCode,
                'status',
                403,
              ),
            ),
          );
          report['revoked_device_sync_rejected'] = 'passed';
          await account.signOut();
          expect(await service.restoreSession(), isNull);
          await signal('b-signed-out');
          await waitFile('deleted');
          await verifyDeletedToken();
          await expectLater(
            service.signInWithPassword(email: email, password: password),
            throwsA(
              isA<SyncServiceException>().having(
                (e) => e.statusCode,
                'status',
                401,
              ),
            ),
          );
          report['deleted_account_cannot_login'] = 'passed';
          await signal('b-finished');
        } else {
          await signal('a-ready', own);
          final b = await waitFile('b-ready');
          await verifyRemote(b);
          final devices = await service.listDevices();
          expect(devices.where((d) => !d.revoked), hasLength(2));
          expect(devices.map((d) => d.platform).toSet(), {'windows', 'macos'});
          report['two_real_platform_devices'] = 'passed';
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
            account.syncAccountId,
          );
          await restored.refreshAccount();
          report['concurrent_refresh_and_new_client_restore'] = 'passed';
          final exported = await service.exportAccountData();
          expect(exported.changeCount, 2);
          final export =
              jsonDecode(await File(exported.path).readAsString()) as Map;
          expect(export['format'], 'still-cloud-account-export');
          expect((export['changes'] as List), hasLength(2));
          report['streamed_account_export'] = 'passed';
          final outsiderPaths = PortablePaths.discover(
            root: '${root.path}/outsider',
          );
          await outsiderPaths.ensureLayout();
          final outsider = PortableOidcSyncService(paths: outsiderPaths);
          await outsider.configure(configuration);
          await outsider.registerWithPassword(
            email: 'other-$email',
            password: password,
          );
          expect((await outsider.pullChanges(cursor: 0)).changes, isEmpty);
          expect(await outsider.listDevices(), hasLength(1));
          final outsiderAuth = await outsider.resolveAuthorizedEndpoint();
          final hidden = await executeAuthorizedCloudHttp(
            clientFactory: HttpClient.new,
            baseUrl: outsiderAuth.baseUrl,
            bearerToken: outsiderAuth.accessToken,
            method: 'HEAD',
            path: '/v1/wallpaper-sync/blobs/$hash',
            headers: {'x-still-device-id': outsider.deviceId},
          );
          expect(hidden.statusCode, 404);
          await outsider.deleteCloudAccount();
          report['real_second_account_ownership_isolation'] = 'passed';
          await expectLater(
            service.revokeDevice(service.deviceId),
            throwsA(
              isA<SyncServiceException>().having(
                (e) => e.code,
                'code',
                'cannot_revoke_current_device',
              ),
            ),
          );
          await service.revokeDevice(b['deviceId'] as String);
          expect(
            (await service.listDevices())
                .singleWhere((d) => d.id == b['deviceId'])
                .revoked,
            isTrue,
          );
          await signal('revoked');
          await waitFile('b-signed-out');
          await service.deleteCloudAccount();
          expect(await service.restoreSession(), isNull);
          report['cloud_account_delete_and_local_session_clear'] = 'passed';
          await verifyDeletedToken();
          await signal('deleted');
          await waitFile('b-finished');
        }
        expect(errors, isEmpty);
        report['passed'] = true;
      } catch (error) {
        report['passed'] = false;
        // Do not serialize error messages: auth fixtures and tokens are private.
        report['failure_type'] = error.runtimeType.toString();
        rethrow;
      } finally {
        await account.suspend();
        account.dispose();
        await File('${root.path}/report.json').writeAsString(
          const JsonEncoder.withIndent('  ').convert(report),
          flush: true,
        );
      }
    },
    skip: env['STILL_TWO_ENDPOINT_CLOUD'] != '1',
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
