import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';

String nativePath(String value) =>
    value.replaceAll('/', Platform.pathSeparator);

void main() {
  final explicitLibrary = Platform.environment['STILL_TEST_CORE_LIBRARY'];
  final library = File(
    explicitLibrary ??
        '../../target/debug/${Platform.isWindows
            ? 'wallpaper_flutter_bridge.dll'
            : Platform.isMacOS
            ? 'libwallpaper_flutter_bridge.dylib'
            : 'libwallpaper_flutter_bridge.so'}',
  ).absolute;
  if (explicitLibrary != null && !library.existsSync()) {
    throw StateError(
      'STILL_TEST_CORE_LIBRARY must identify an existing native library',
    );
  }
  if (explicitLibrary == null && !library.existsSync()) {
    test('shared Rust path resolver is installed', () {
      markTestSkipped(
        'Build wallpaper-flutter-bridge before the native resolver contract',
      );
    });
    return;
  }
  late Directory directory;
  late String executable;
  PortablePaths discover({
    String? root,
    Map<String, String> environment = const {},
    String? operatingSystem,
  }) => PortablePaths.discover(
    libraryPath: library.path,
    executablePath: executable,
    root: root,
    environment: environment,
    operatingSystem: operatingSystem,
  );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('still-path-contract-');
    executable = '${directory.path}${Platform.pathSeparator}still';
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test('a single remembered selection resolves populated roots and can be switched', () async {
    final preferred = Directory('${directory.path}/StillData'),
        legacy = Directory('${directory.path}/data');
    await preferred.create();
    await legacy.create();
    await File('${preferred.path}/state.json').writeAsString('desktop');
    await File('${legacy.path}/wallpaper.db').writeAsString('legacy');
    await rememberDataRoot(legacy.path, [preferred.path, legacy.path]);
    expect(discover().root, nativePath(legacy.path));
    await rememberDataRoot(preferred.path, [preferred.path, legacy.path]);
    expect(discover().root, nativePath(preferred.path));
    expect(await File('${legacy.path}/active-root.json').exists(), false);
    expect(await File('${legacy.path}/wallpaper.db').readAsString(), 'legacy');
    expect(
      await File('${preferred.path}/state.json').readAsString(),
      'desktop',
    );
  });

  test('damaged or conflicting selection markers require an explicit choice', () async {
    final preferred = Directory('${directory.path}/StillData'),
        legacy = Directory('${directory.path}/data');
    await preferred.create();
    await legacy.create();
    final marker = File('${preferred.path}/active-root.json');
    for (final source in [
      '{broken',
      '{"schemaVersion":2,"selectedRoot":"${directory.path.replaceAll('\\', '\\\\')}"}',
      '{"schemaVersion":1,"selectedRoot":"relative"}',
    ]) {
      await marker.writeAsString(source);
      expect(discover, throwsA(isA<PortableDataRootConflictException>()));
    }
    await rememberDataRoot(preferred.path, [preferred.path]);
    await rememberDataRoot(legacy.path, [legacy.path]);
    expect(discover, throwsA(isA<PortableDataRootConflictException>()));
    expect(discover(root: legacy.path).root, legacy.absolute.path);
  });

  test(
    'remembering never recursively deletes a marker-shaped directory',
    () async {
      final preferred = Directory('${directory.path}/StillData'),
          legacy = Directory('${directory.path}/data');
      await preferred.create();
      await legacy.create();
      final protected = File('${legacy.path}/active-root.json/user-file');
      await protected.parent.create();
      await protected.writeAsString('retain');
      await expectLater(
        rememberDataRoot(preferred.path, [legacy.path]),
        throwsA(isA<FileSystemException>()),
      );
      expect(await protected.readAsString(), 'retain');
      expect(await File('${preferred.path}/active-root.json').exists(), false);
    },
  );

  test('discovery is read only and defaults to StillData', () async {
    expect(
      discover().root,
      '${directory.path}${Platform.pathSeparator}StillData',
    );
    expect(await directory.list().toList(), isEmpty);
  });

  test('explicit root wins over the environment and existing roots', () async {
    final explicit = '${directory.path}/chosen';
    expect(
      discover(
        root: explicit,
        environment: {'STILL_DATA_DIR': '${directory.path}/environment'},
      ).root,
      Directory(explicit).absolute.path,
    );
    expect(
      discover(environment: {'STILL_DATA_DIR': '${directory.path}/environment'})
          .root,
      Directory('${directory.path}/environment').absolute.path,
    );
    expect(discover(environment: {'STILL_DATA_DIR': ''}).root, discover().root);
  });

  test('relative overrides use the working directory without creating it', () {
    expect(
      discover(root: 'data-path-audit').root,
      Directory('data-path-audit').absolute.path,
    );
    expect(
      discover(environment: {'STILL_DATA_DIR': 'env-data-path-audit'}).root,
      Directory('env-data-path-audit').absolute.path,
    );
  });

  test('empty CLI layouts cannot switch an existing desktop root', () async {
    final desktop = discover();
    await desktop.ensureLayout();
    await File(desktop.stateFile).writeAsString('original desktop state');
    for (final path in [
      'plugins',
      'sources',
      'favorites',
      'logs',
      'cache/sources',
      'temp',
    ]) {
      await Directory('${directory.path}/data/$path').create(recursive: true);
    }
    expect(discover().root, desktop.root);
    expect(
      await File(discover().stateFile).readAsString(),
      'original desktop state',
    );
  });

  test('a unique legacy root with persistent files is retained', () async {
    final legacy = File('${directory.path}/data/plugins/example/plugin.toml');
    await legacy.parent.create(recursive: true);
    await legacy.writeAsString('legacy plugin');
    expect(discover().root, nativePath(legacy.parent.parent.parent.path));
    await Directory('${directory.path}/StillData/library/items')
        .create(recursive: true);
    expect(discover().root, nativePath(legacy.parent.parent.parent.path));
  });

  test('a legacy database or recovery-only file is recognized', () async {
    final marker = File('${directory.path}/data/wallpaper.db');
    await marker.parent.create();
    await marker.writeAsString('database');
    expect(discover().root, nativePath(marker.parent.path));
    await marker.delete();
    await File('${marker.parent.path}/settings.json.bak')
        .writeAsString('recover me');
    expect(discover().root, nativePath(marker.parent.path));
  });

  test('two populated roots fail explicitly and remain untouched', () async {
    final preferred = File('${directory.path}/StillData/state.json');
    final legacy = File('${directory.path}/data/wallpaper.db');
    await preferred.parent.create();
    await legacy.parent.create();
    await preferred.writeAsString('desktop');
    await legacy.writeAsString('legacy');
    expect(
      discover,
      throwsA(
        isA<PortableDataRootConflictException>().having(
          (error) => error.toString(),
          'message',
          allOf(
            contains(nativePath(preferred.parent.path)),
            contains(nativePath(legacy.parent.path)),
            contains('STILL_DATA_DIR'),
            contains('--portable-root'),
          ),
        ),
      ),
    );
    expect(await preferred.readAsString(), 'desktop');
    expect(await legacy.readAsString(), 'legacy');
    expect(
      discover(root: preferred.parent.path).root,
      preferred.parent.absolute.path,
    );
  });

  test(
    'empty and unrelated legacy folders do not override the default',
    () async {
      await Directory('${directory.path}/data/plugins/empty')
          .create(recursive: true);
      await File('${directory.path}/data/unrelated.txt')
          .writeAsString('not Still data');
      await Directory('${directory.path}/data/cache').create();
      await File('${directory.path}/data/cache/generated')
          .writeAsString('cache');
      expect(discover().root, nativePath('${directory.path}/StillData'));
    },
  );

  test('macOS keeps data beside the application bundle', () {
    executable = '${directory.path}/Still.app/Contents/MacOS/still';
    expect(
      discover(operatingSystem: 'macos').root,
      nativePath('${directory.path}/StillData'),
    );
  });
}
