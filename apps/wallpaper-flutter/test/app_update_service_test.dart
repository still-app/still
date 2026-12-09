import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/services/app_update_service.dart';
import 'package:still_desktop/services/core_bridge.dart';

class _FakeUpdateBridge implements CoreBridge {
  final List<(String, Map<String, Object?>)> calls = [];
  bool cancelCalled = false;
  bool shouldFailDownload = false;

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    calls.add((operation, arguments));
    if (operation == 'app_update') {
      switch (arguments['command']) {
        case 'inspect':
          return {
            'installKind': 'windows_installer',
            'executablePath': r'C:\Program Files\Still\still_desktop.exe',
            'installDir': r'C:\Program Files\Still',
            'writable': true,
            'canSelfUpdate': true,
            'packageManagerHint': null,
          };
        case 'download_and_stage':
          if (shouldFailDownload) {
            throw StateError('Update SHA-256 verification failed');
          }
          return {
            'stageId': 'stage-123',
            'stagedPath': r'C:\temp\still-setup.exe',
            'version': arguments['version'],
            'packageType': arguments['package_type'],
            'installKind': 'windows_installer',
          };
        case 'status':
          return {
            'active': true,
            'stage': 'downloading',
            'fraction': 0.5,
            'receivedBytes': 512,
            'totalBytes': 1024,
          };
        case 'cancel':
          cancelCalled = true;
          return {'cancelled': true};
        case 'launch_installer':
          return {'launched': true, 'pid': 1234};
      }
    }
    return const {};
  }
}

void main() {
  test('compareReleaseVersions orders semver and prereleases cleanly', () {
    expect(compareReleaseVersions('0.2.0', '0.1.0'), greaterThan(0));
    expect(compareReleaseVersions('v0.1.1', '0.1.0'), greaterThan(0));
    expect(compareReleaseVersions('0.1.0', '0.1.0'), 0);
    expect(compareReleaseVersions('0.1.0-beta.1', '0.1.0'), lessThan(0));
    expect(compareReleaseVersions('0.1.0', '0.2.0'), lessThan(0));
  });

  test('AppUpdateService detects newer release and resolves platform asset', () async {
    String? openedUrl;
    final service = AppUpdateService(
      currentVersion: '0.1.0',
      platformKey: 'windows',
      fetcher: (_) async => AppReleaseInfo.fromJson({
        'version': '0.2.0',
        'tag': 'v0.2.0',
        'releaseUrl': 'https://still.numolen.com/en/download/',
        'platforms': {
          'windows': {
            'url': 'https://still.numolen.com/releases/Still-0.2.0-windows-x64-portable.zip',
            'sha256': 'abc123',
            'packageType': 'zip',
          },
          'linux': {
            'url': 'https://still.numolen.com/releases/still-0.2.0-linux-x64-portable.tar.gz',
            'packageType': 'tar.gz',
          },
        },
      }),
      openUri: (url) async {
        openedUrl = url;
        return true;
      },
    );

    await service.checkForUpdates();
    expect(service.status, AppUpdateStatus.available);
    expect(service.availableRelease?.version, '0.2.0');
    expect(
      service.downloadUrl,
      'https://still.numolen.com/releases/Still-0.2.0-windows-x64-portable.zip',
    );
    expect(await service.openDownload(), isTrue);
    expect(
      openedUrl,
      'https://still.numolen.com/releases/Still-0.2.0-windows-x64-portable.zip',
    );
  });

  test('AppUpdateService reports upToDate and preserves errors only on manual checks', () async {
    final upToDate = AppUpdateService(
      currentVersion: '0.1.0',
      fetcher: (_) async =>
          const AppReleaseInfo(version: '0.1.0', tag: 'v0.1.0'),
    );
    await upToDate.checkForUpdates();
    expect(upToDate.status, AppUpdateStatus.upToDate);
    expect(upToDate.availableRelease, isNull);

    final failing = AppUpdateService(
      currentVersion: '0.1.0',
      fetcher: (_) async => throw Exception('offline'),
    );
    await failing.checkForUpdates(silent: true);
    expect(failing.status, AppUpdateStatus.idle);
    await failing.checkForUpdates(silent: false);
    expect(failing.status, AppUpdateStatus.error);
  });

  test('PersistedAppSettings defaults autoCheckUpdates to true and roundtrips false', () {
    final defaults = PersistedAppSettings.fromJson(const {});
    expect(defaults.autoCheckUpdates, isTrue);

    final disabled = PersistedAppSettings.fromJson(const {
      'autoCheckUpdates': false,
    });
    expect(disabled.autoCheckUpdates, isFalse);
    expect(disabled.toJson()['autoCheckUpdates'], isFalse);
  });

  test('AppUpdateService resolves SHA256SUMS fallback, stages update, and quits on install', () async {
    final bridge = _FakeUpdateBridge();
    var quitCalled = false;
    final expectedSha = 'a' * 64;
    final service = AppUpdateService(
      currentVersion: '0.1.0',
      coreBridge: bridge,
      rootPath: r'C:\Users\test\StillData',
      quitApp: () async => quitCalled = true,
      fetcher: (_) async => AppReleaseInfo.fromJson({
        'version': '0.2.0',
        'tag': 'v0.2.0',
        'platforms': {
          'windows-installer': {
            'url': 'https://still.numolen.com/releases/Still-0.2.0-windows-x64-setup.exe',
            'packageType': 'installer-exe',
          },
        },
      }),
      textFetcher: (uri) async {
        expect(
          uri.toString(),
          'https://still.numolen.com/releases/SHA256SUMS.txt',
        );
        return '$expectedSha  Still-0.2.0-windows-x64-setup.exe\n';
      },
    );
    addTearDown(service.dispose);

    await service.checkForUpdates();
    expect(service.status, AppUpdateStatus.available);
    expect(service.canSelfUpdate, isTrue);

    await service.downloadAndStageUpdate();
    expect(service.status, AppUpdateStatus.readyToInstall);
    expect(service.stagedUpdateId, 'stage-123');
    final downloadCall = bridge.calls.firstWhere(
      (c) => c.$1 == 'app_update' && c.$2['command'] == 'download_and_stage',
    );
    expect(downloadCall.$2['sha256'], expectedSha);

    await service.installAndRestart();
    expect(quitCalled, isTrue);
    expect(service.status, AppUpdateStatus.installing);
  });

  test(
    'AppUpdateService forwards explicit and derived GitHub fallbackUrls',
    () async {
      final bridge = _FakeUpdateBridge();
      final sha = 'b' * 64;
      final explicitService = AppUpdateService(
        currentVersion: '0.1.2',
        coreBridge: bridge,
        rootPath: r'C:\Users\test\StillData',
        fetcher: (_) async => AppReleaseInfo.fromJson({
          'version': '0.1.4',
          'tag': 'v0.1.4',
          'notesUrl': 'https://github.com/still-app/still/releases/tag/v0.1.4',
          'platforms': {
            'windows-installer': {
              'url': 'https://releases.still.numolen.com/v0.1.4/still-v0.1.4-windows-x64-setup.exe',
              'fallbackUrls': [
                'https://mirror.example.com/still-v0.1.4-windows-x64-setup.exe',
              ],
              'sha256': sha,
              'packageType': 'installer-exe',
            },
          },
        }),
      );
      addTearDown(explicitService.dispose);

      await explicitService.checkForUpdates();
      await explicitService.downloadAndStageUpdate();
      final explicitCall = bridge.calls.lastWhere(
        (c) => c.$1 == 'app_update' && c.$2['command'] == 'download_and_stage',
      );
      expect(explicitCall.$2['fallback_urls'], [
        'https://mirror.example.com/still-v0.1.4-windows-x64-setup.exe',
      ]);

      final derivedService = AppUpdateService(
        currentVersion: '0.1.2',
        coreBridge: bridge,
        rootPath: r'C:\Users\test\StillData',
        fetcher: (_) async => AppReleaseInfo.fromJson({
          'version': '0.1.3',
          'tag': 'v0.1.3',
          'notesUrl': 'https://github.com/still-app/still/releases/tag/v0.1.3',
          'platforms': {
            'windows-installer': {
              'url': 'https://releases.still.numolen.com/v0.1.3/still-v0.1.3-windows-x64-setup.exe',
              'sha256': sha,
              'packageType': 'installer-exe',
            },
          },
        }),
      );
      addTearDown(derivedService.dispose);

      await derivedService.checkForUpdates();
      await derivedService.downloadAndStageUpdate();
      final derivedCall = bridge.calls.lastWhere(
        (c) => c.$1 == 'app_update' && c.$2['command'] == 'download_and_stage',
      );
      expect(derivedCall.$2['fallback_urls'], [
        'https://github.com/still-app/still/releases/download/v0.1.3/still-v0.1.3-windows-x64-setup.exe',
      ]);
    },
  );
}
