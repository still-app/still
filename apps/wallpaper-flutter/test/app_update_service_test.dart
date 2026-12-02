import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/services/app_update_service.dart';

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
}
