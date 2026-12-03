// Opt-in, coordinated two-machine verification. See docs/verification/2026-11-30.
// Coordination files contain short-lived pairing invitations: keep them private.
@Tags(['manual'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/application/wallpaper_sync_auth.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_client.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_identity.dart';
import 'package:still_desktop/features/wallpaper_sync/media_io.dart';
import 'package:still_desktop/features/wallpaper_sync/models.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';

void main() {
  final env = Platform.environment;
  final enabled = env['STILL_TWO_ENDPOINT_LAN'] == '1';
  test(
    'two real endpoints pair, copy, deduplicate, revoke and reopen',
    () async {
      HttpOverrides.global = null;
      final role = env['STILL_LAN_ROLE']!;
      expect(['a', 'b'], contains(role));
      final root = Directory(env['STILL_LAN_ROOT']!).absolute;
      // Refuse to reuse a profile: a previous successful run must not hide work.
      expect(await Directory('${root.path}/profile').exists(), isFalse);
      final paths = PortablePaths.discover(root: '${root.path}/profile');
      await paths.ensureLayout();
      final control = Directory('${paths.permissions}/two-endpoint-control');
      await control.create(recursive: true);
      final report = <String, Object?>{
        'role': role,
        'platform': Platform.operatingSystem,
        'network':
            'two machines over existing private mesh; discovery disabled',
        'native_identity': true,
        'desktop_apply_exercised': false,
      };
      Future<void> signal(String name, [String text = 'ready']) async {
        await File('${control.path}/$name').writeAsString(text, flush: true);
      }

      Future<String> waitFile(String name) async {
        final deadline = DateTime.now().add(const Duration(minutes: 3));
        final file = File('${control.path}/$name');
        while (!await file.exists()) {
          if (DateTime.now().isAfter(deadline))
            throw StateError('Timed out: $name');
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        return file.readAsString();
      }

      Future<void> until(bool Function() predicate, String label) async {
        final deadline = DateTime.now().add(const Duration(seconds: 90));
        while (!predicate()) {
          if (DateTime.now().isAfter(deadline))
            throw StateError('Timed out: $label');
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }

      final native = NativeCoreBridge.discover(
        paths: paths,
        libraryPath: env['STILL_TEST_CORE_LIBRARY']!,
      );
      LibraryWorkspaceController makeLibrary() => LibraryWorkspaceController(
        core: native,
        localStore: LocalLibraryRepository(paths: paths),
        libraryItemsPath: paths.libraryItems,
        metadata: LibraryMetadataService(native),
        contentPolicy: ContentPolicyController(native),
      );
      await native.openProfileLease();
      var library = makeLibrary();
      WallpaperSyncController? sync;
      try {
        await library.initialize();
        final source = File(env['STILL_LAN_IMAGE']!);
        final hash = await computeFileSha256(source);
        final seed = await importSyncedWallpaper(
          library: library,
          temporaryDirectory: paths.temporary,
          filePath: source.path,
          sha256: hash,
          favorite: true,
          metadata: SyncWallpaperMetadata(
            title: 'Two-endpoint fixture $role',
            description: 'Private functional verification fixture $role',
            author: 'Test metadata $role',
            license: 'Test-only metadata',
            attributionText: 'Verification fixture; no external publication',
            sourceUri: 'https://example.org/still-verification/$role',
            sourceLabel: 'Verification',
          ),
        );
        final identity = await LanTlsIdentity.load(native);
        sync = WallpaperSyncController(
          paths: paths,
          deviceId: 'verify-$role',
          deviceName: 'Still verify $role',
          assets: () => library.assets,
          currentDesktopAsset: () => null,
          importFile:
              ({
                required filePath,
                required sha256,
                required metadata,
                required favorite,
              }) => importSyncedWallpaper(
                library: library,
                temporaryDirectory: paths.temporary,
                filePath: filePath,
                sha256: sha256,
                metadata: metadata,
                favorite: favorite,
              ),
          applySyncedDesktop: (
            asset, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async => throw StateError('Collection only'),
          setFavorite: (asset, favorite) async {
            expect(await library.setFavorite(asset.id, favorite), isTrue);
          },
          identityProvider: () => LanTlsIdentity.load(native),
          lanBindHost: env['STILL_LAN_HOST']!,
          enableLanDiscovery: false,
        );
        await sync.initialize();
        await sync.setLanEnabled(true);
        expect(sync.lanPort, isNotNull);
        await signal('listening', sync.lanPort.toString());
        final controller = sync;
        Future<void> sendSeed({bool reused = false}) async {
          final transfers = await controller.copyFavoritesToTargets(
            [seed],
            targetMode: WallpaperSyncTargetMode.selectedDevices,
            targetDeviceIds: ['verify-${role == 'a' ? 'b' : 'a'}'],
          );
          expect(transfers, hasLength(1));
          expect(
            transfers.single.transferPhase,
            reused
                ? SyncTransferPhase.reusedLocal
                : SyncTransferPhase.receivedVerified,
          );
          expect(transfers.single.transport, SyncTransportKind.lan);
          expect(transfers.single.applyPhase, SyncApplyPhase.notApplicable);
        }

        if (role == 'a') {
          await signal('request', await controller.createLanPairingRequest());
          final invitation = await waitFile('invitation');
          final peer = await controller.completeLanPairing(invitation);
          expect(peer.paired, isTrue);
          report['pairing'] = 'passed';
          await sendSeed();
          await sendSeed(reused: true);
          report['outbound_verified_and_duplicate_reused'] = true;
          await signal('a-sent');
          await waitFile('b-sent');
          await until(() => library.assets.length == 2, 'reverse collection');
          await controller.unpairLanPeer(peer.deviceId);
          await until(
            () => !controller.lanPeers.any((p) => p.paired),
            'local revoke',
          );
          final stale = LanHttpClient(identity: () => identity);
          try {
            await expectLater(
              stale.jsonRequest(
                peer: peer,
                method: 'GET',
                path: '/v2/lan/blobs/$hash',
              ),
              throwsA(
                anyOf(
                  isA<HandshakeException>(),
                  isA<SocketException>(),
                  isA<HttpException>(),
                  isA<LanTransportException>(),
                ),
              ),
            );
          } finally {
            stale.abortAll();
          }
          report['revoked_certificate_rejected'] = true;
          await signal('revoked');
          await waitFile('b-finished');
        } else {
          await signal(
            'invitation',
            await controller.acceptLanPairingRequest(await waitFile('request')),
          );
          await until(
            () => controller.lanPeers.any((p) => p.paired),
            'pairing',
          );
          report['pairing'] = 'passed';
          await waitFile('a-sent');
          await until(() => library.assets.length == 2, 'forward collection');
          await sendSeed();
          report['reverse_outbound_verified'] = true;
          await signal('b-sent');
          await waitFile('revoked');
          await until(
            () => !controller.lanPeers.any((p) => p.paired),
            'remote revoke',
          );
          report['remote_revocation'] = true;
        }
        expect(library.assets, hasLength(2));
        for (final asset in library.assets) {
          expect(asset.favorite, isTrue);
          expect(
            await computeFileSha256(File(asset.assetPath)),
            asset.contentHash,
          );
          expect(asset.title, startsWith('Two-endpoint fixture '));
          expect(
            asset.description,
            startsWith('Private functional verification'),
          );
          expect(asset.author, startsWith('Test metadata '));
          expect(
            asset.attributionText,
            'Verification fixture; no external publication',
          );
          expect(asset.license, 'Test-only metadata');
          expect(
            asset.sourceUri,
            startsWith('https://example.org/still-verification/'),
          );
        }
        report['two_native_assets_favorites_hashes_metadata'] = 'passed';
        await controller.suspend();
        controller.dispose();
        sync = null;
        await library.suspend();
        library.dispose();
        library = makeLibrary();
        await library.initialize();
        expect(library.assets, hasLength(2));
        expect(library.assets.every((a) => a.favorite), isTrue);
        expect(
          (await LanTlsIdentity.load(native)).fingerprint,
          identity.fingerprint,
        );
        report['native_library_reopen_and_identity_persistence'] = 'passed';
        report['passed'] = true;
        if (role == 'b') await signal('b-finished');
      } catch (error) {
        report['passed'] = false;
        report['error'] = error.toString();
        rethrow;
      } finally {
        if (sync != null) {
          await sync.suspend();
          sync.dispose();
        }
        await library.suspend();
        library.dispose();
        await native.closeUnusedProfileLease();
        await File('${root.path}/report.json').writeAsString(
          const JsonEncoder.withIndent('  ').convert(report),
          flush: true,
        );
      }
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 7)),
  );
}
