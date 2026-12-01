import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/application_resources.dart';

void main() {
  test('Windows resources follow the executable, including Unicode paths', () {
    final resources = ApplicationResources.discover(
      executablePath: r'C:\应用\Still\still_desktop.exe',
      operatingSystem: 'windows',
    );
    expect(resources.root.path, r'C:\应用\Still\');
    expect(resources.pluginPackages.path, r'C:\应用\Still\plugin-packages');
  });

  test(
    'Linux resources follow the resolved executable in the release bundle',
    () {
      final resources = ApplicationResources.discover(
        executablePath: '/opt/Still 图库/still_desktop',
        operatingSystem: 'linux',
      );
      expect(resources.root.path, '/opt/Still 图库/');
      expect(resources.pluginPackages.path, '/opt/Still 图库/plugin-packages');
    },
  );

  test('macOS distribution packages are beside the app, as released', () {
    final resources = ApplicationResources.discover(
      executablePath: '/Applications/Still 图库/still_desktop.app/Contents/MacOS/still_desktop',
      operatingSystem: 'macos',
    );
    expect(resources.root.path, '/Applications/Still 图库/');
    expect(
      resources.pluginPackages.path,
      '/Applications/Still 图库/plugin-packages',
    );
  });

  test('non-bundle macOS test hosts use only their executable directory', () {
    final resources = ApplicationResources.discover(
      executablePath: '/sdk/flutter_tester',
      operatingSystem: 'macos',
    );
    expect(resources.pluginPackages.path, '/sdk/plugin-packages');
  });

  test(
    'default discovery follows this process, without creating resources',
    () {
      final resources = ApplicationResources.discover();
      final explicit = ApplicationResources.discover(
        executablePath: Platform.resolvedExecutable,
        operatingSystem: Platform.operatingSystem,
      );
      expect(resources.root.path, explicit.root.path);
      expect(resources.pluginPackages.path, explicit.pluginPackages.path);
    },
  );
}
