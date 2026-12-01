import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart' as native;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/download_policy.dart';
import 'package:still_desktop/services/plugin_updates.dart';

class _EmptyAssets extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) =>
      Future.error(StateError('No bundled assets'));
}

class _MemoryAssets extends CachingAssetBundle {
  _MemoryAssets(this.files);
  final Map<String, List<int>> files;
  @override
  Future<ByteData> load(String key) async {
    final bytes = files[key];
    if (bytes == null) throw StateError('Missing asset $key');
    final data = Uint8List.fromList(bytes);
    return ByteData.sublistView(data);
  }
}

class _Bridge implements CoreBridge {
  String? settings;
  bool reject = false;
  final versions = {'org.example.source.photos': '1.0.0'};
  final calls = <Map<String, Object?>>[];
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    switch (operation) {
      case 'get_setting':
        return settings;
      case 'set_setting':
        settings = arguments['value'] as String;
        return null;
      case 'list_source_plugins':
        return {
          'plugins': [
            for (final entry in versions.entries)
              {
                'manifest': {'id': entry.key, 'version': entry.value},
              },
          ],
          'issues': <Object>[],
        };
      case 'sources':
        calls.add(Map.of(arguments));
        if (reject) throw StateError('Configuration migration failed');
        versions[arguments['id'] as String] = arguments['version'] as String;
        return {
          'descriptor': {
            'manifest': {
              'id': arguments['id'],
              'version': arguments['version'],
            },
          },
        };
    }
    throw StateError('Unexpected operation');
  }
}

Map<String, List<int>> _channel(String version) {
  final files = {
    for (final name in ['plugin.toml', 'plugin.wasm', 'logo.png', 'README.md'])
      name: utf8.encode('$name $version'),
  };
  return {
    'catalog.json': utf8.encode(
      jsonEncode({
        'schema_version': 1,
        'plugins': [
          {
            'id': 'org.example.source.photos',
            'version': version,
            'files': {
              for (final entry in files.entries)
                entry.key: sha256.convert(entry.value).toString(),
            },
          },
          {
            'id': 'org.example.source.not-installed',
            'version': '9.0.0',
            'files': <String, Object>{},
          },
        ],
      }),
    ),
    for (final entry in files.entries)
      'org.example.source.photos/${entry.key}': entry.value,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Windows temporary sharing lock does not turn an installed package into a failed update', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-sharing-update-',
    );
    final paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
    final kernel = ffi.DynamicLibrary.open('kernel32.dll');
    final open = kernel
        .lookupFunction<
          ffi.IntPtr Function(
            ffi.Pointer<native.Utf16>,
            ffi.Uint32,
            ffi.Uint32,
            ffi.Pointer<ffi.Void>,
            ffi.Uint32,
            ffi.Uint32,
            ffi.IntPtr,
          ),
          int Function(
            ffi.Pointer<native.Utf16>,
            int,
            int,
            ffi.Pointer<ffi.Void>,
            int,
            int,
            int,
          )
        >('CreateFileW');
    final close = kernel
        .lookupFunction<ffi.Int32 Function(ffi.IntPtr), int Function(int)>(
          'CloseHandle',
        );
    var handle = -1;
    var keepLocked = false;
    Timer? release;
    final released = Completer<void>();
    addTearDown(() async {
      release?.cancel();
      if (handle != -1) {
        close(handle);
        handle = -1;
      }
      await directory.delete(recursive: true);
    });
    final files = _channel('1.1.0');
    final updates = PluginUpdates(
      _Bridge()..versions.clear(),
      paths,
      assets: _EmptyAssets(),
      download: (url, max) async => files[url.path.substring(1)]!,
      install: (arguments) async {
        final path = '${arguments['package']}/plugin.wasm'.toNativeUtf16();
        try {
          // Allow reads/writes but not deletion of the staged module. The normal
          // installer callback has completed before staging cleanup starts.
          handle = open(path, 0x80000000, 3, ffi.nullptr, 3, 0x80, 0);
          expect(handle, isNot(-1));
        } finally {
          native.calloc.free(path);
        }
        if (!keepLocked) {
          release = Timer(const Duration(milliseconds: 180), () {
            expect(close(handle), isNot(0));
            handle = -1;
            released.complete();
          });
        }
        return <String, Object?>{'installed': true};
      },
    );
    addTearDown(updates.dispose);
    await updates.configure(channels: ['https://fixture.example/catalog.json']);
    await updates.browse();
    await updates.install(updates.catalog.single);
    expect(released.isCompleted, isTrue);
    expect(updates.busy, isFalse);
    expect(await Directory(paths.temporary).list().toList(), isEmpty);
    keepLocked = true;
    await expectLater(
      updates
          .install(updates.catalog.single)
          .timeout(const Duration(seconds: 5)),
      throwsA(
        isA<FileSystemException>().having(
          (error) => error.osError?.errorCode,
          'sharing violation',
          32,
        ),
      ),
    );
    expect(updates.busy, isFalse);
    expect(updates.pending, isNull);
    expect(close(handle), isNot(0));
    handle = -1;
  }, skip: !Platform.isWindows);
  test('discovery installs only an explicit selection, verifies bytes, and pins its publisher', () async {
    final directory = await Directory.systemTemp.createTemp('still-discover-');
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
    final bridge = _Bridge()..versions.clear();
    final catalogs = {
      'first.example': _channel('1.1.0'),
      'second.example': _channel('9.0.0'),
    };
    final reads = <Uri>[];
    final updates = PluginUpdates(
      bridge,
      paths,
      assets: _EmptyAssets(),
      download: (url, max) async {
        reads.add(url);
        return catalogs[url.host]![url.path.substring(1)]!;
      },
    );
    addTearDown(updates.dispose);
    await updates.configure(
      channels: [
        'https://first.example/catalog.json',
        'https://second.example/catalog.json',
      ],
    );
    await updates.browse();
    final selection = updates.catalog.single;
    expect(selection.channel, 'https://first.example/catalog.json');
    expect(reads.every((url) => url.path == '/catalog.json'), isTrue);
    expect(bridge.calls, isEmpty);
    final original =
        catalogs['first.example']!['org.example.source.photos/plugin.wasm']!;
    catalogs['first.example']!['org.example.source.photos/plugin.wasm'] = [0];
    await expectLater(updates.install(selection), throwsFormatException);
    expect(bridge.calls, isEmpty);
    expect(await Directory(paths.temporary).list().toList(), isEmpty);
    catalogs['first.example']!['org.example.source.photos/plugin.wasm'] =
        original;
    await updates.install(selection);
    expect(bridge.calls.single['command'], 'install_plugin');
    expect(bridge.calls.single['id'], selection.id);
    expect(bridge.versions.values.single, '1.1.0');
    expect(await Directory(paths.temporary).list().toList(), isEmpty);
    await updates.configure(
      channels: [
        'https://second.example/catalog.json',
        'https://first.example/catalog.json',
      ],
    );
    catalogs['first.example'] = _channel('1.2.0');
    expect(await updates.check(force: true), 1);
    expect(bridge.versions.values.single, '1.2.0');
  });
  test('Wi-Fi pauses remote updates quietly and retries without replacing installed packages', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-channel-wifi-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
    final bridge = _Bridge();
    var network = 'other';
    var requests = 0;
    var now = DateTime.utc(2026, 11, 22);
    final policy = DownloadPolicy(
      wifiOnly: () => true,
      networkType: () async => network,
    );
    final files = _channel('1.1.0');
    final updates = PluginUpdates(
      bridge,
      paths,
      assets: _EmptyAssets(),
      now: () => now,
      download: (url, max) async {
        await policy.check();
        requests++;
        return files[url.path.substring(1)]!;
      },
    );
    addTearDown(updates.dispose);
    await updates.configure(channels: ['https://example.com/catalog.json']);
    expect(await updates.check(), 0);
    expect(updates.waitingForWifi, isTrue);
    expect(updates.issues, isEmpty);
    expect(requests, 0);
    expect(bridge.calls, isEmpty);
    network = 'wifi';
    now = now.add(const Duration(minutes: 16));
    expect(await updates.check(), 1);
    expect(updates.waitingForWifi, isFalse);
    expect(bridge.versions.values.single, '1.1.0');
  });
  test('native updater rolls back a mismatched Wasm package without changing preferences', () async {
    final workspace = Directory.current.parent.parent.absolute.path;
    final libraryName = Platform.isWindows
        ? 'wallpaper_flutter_bridge.dll'
        : Platform.isMacOS
        ? 'libwallpaper_flutter_bridge.dylib'
        : 'libwallpaper_flutter_bridge.so';
    final explicitLibrary = Platform.environment['STILL_TEST_CORE_LIBRARY'];
    final library = File(
      explicitLibrary ?? '$workspace/target/debug/$libraryName',
    ).absolute;
    if (explicitLibrary == null && !library.existsSync()) {
      markTestSkipped('Build wallpaper-flutter-bridge before this test');
      return;
    }
    expect(
      library.existsSync(),
      isTrue,
      reason:
          'STILL_TEST_CORE_LIBRARY must identify an existing native library',
    );
    final directory = await Directory.systemTemp.createTemp(
      'still-native-update-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: directory.path);
    final bridge = NativeCoreBridge.discover(
      paths: paths,
      libraryPath: library.path,
    );
    final package = Directory(
      'assets/bundled-plugins/org.wallpaper.processor.image-fit',
    ).absolute;
    await expectLater(
      bridge.request('sources', {
        'command': 'install_plugin',
        'package': package.path,
        'id': 'org.example.source.substituted',
        'version': '0.1.0',
      }),
      throwsA(isA<CoreBridgeRequestException>()),
    );
    expect(
      (await bridge.request('list_source_plugins') as Map)['plugins'],
      isEmpty,
    );
    await bridge.request('sources', {
      'command': 'install_plugin',
      'package': package.path,
    });
    final initial = await bridge.request('list_source_plugins') as Map;
    final version =
        ((initial['plugins'] as List).single as Map)['manifest']['version'];
    await bridge.request('set_setting', {
      'key': 'image_processing.preferences',
      'value': 'preserved',
    });
    final installed = File(
      '${paths.root}/plugins/org.wallpaper.processor.image-fit/plugin.wasm',
    );
    final original = sha256.convert(await installed.readAsBytes());
    await expectLater(
      bridge.request('sources', {
        'command': 'update_plugin',
        'package': package.path,
        'id': 'org.wallpaper.processor.image-fit',
        'previous_version': version,
        'version': '9.0.0',
      }),
      throwsA(isA<CoreBridgeRequestException>()),
    );
    expect(
      sha256.convert(await installed.readAsBytes()).toString(),
      original.toString(),
    );
    expect(
      await bridge.request('get_setting', {
        'key': 'image_processing.preferences',
      }),
      'preserved',
    );
    final listed = await bridge.request('list_source_plugins') as Map;
    expect(listed['issues'], isEmpty);
    expect(
      ((listed['plugins'] as List).single as Map)['manifest']['version'],
      version,
    );
  });
  test('GitHub links normalize to a public HTTPS static channel; credentials and traversal are rejected', () {
    expect(
      normalizeChannel(
        'https://github.com/owner/repo/blob/channel/catalog.json',
      ).toString(),
      'https://raw.githubusercontent.com/owner/repo/channel/catalog.json',
    );
    for (final value in [
      'http://example.com/catalog.json',
      'https://token@example.com/catalog.json',
      'https://example.com/catalog.json?token=secret',
      'https://example.com/channel.zip',
    ]) {
      expect(() => normalizeChannel(value), throwsFormatException);
    }
  });
  test('updates honor channel priority, pin the publisher, throttle, and never install unselected plugins', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-channel-test-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
    final bridge = _Bridge();
    final catalogs = {
      'first.example': _channel('1.1.0'),
      'second.example': _channel('8.0.0'),
    };
    final reads = <Uri>[];
    var now = DateTime.utc(2026);
    Future<List<int>> download(Uri url, int max) async {
      reads.add(url);
      return catalogs[url.host]![url.path.substring(1)]!;
    }

    final updates = PluginUpdates(
      bridge,
      paths,
      assets: _EmptyAssets(),
      download: download,
      now: () => now,
    );
    addTearDown(updates.dispose);
    await updates.load();
    await updates.configure(
      channels: [
        'https://first.example/catalog.json',
        'https://second.example/catalog.json',
      ],
    );
    expect(await updates.check(), 1);
    expect(bridge.versions, {'org.example.source.photos': '1.1.0'});
    expect(bridge.calls.single['allow_new_permissions'], false);
    expect(bridge.calls.single['previous_version'], '1.0.0');
    expect(await Directory(paths.temporary).list().toList(), isEmpty);
    reads.clear();
    expect(await updates.check(), 0);
    expect(reads, isEmpty);
    catalogs['first.example'] = _channel('1.2.0');
    // Reordering does not transfer ownership to a different publisher.
    await updates.configure(
      channels: [
        'https://second.example/catalog.json',
        'https://first.example/catalog.json',
      ],
    );
    now = now.add(const Duration(hours: 7));
    expect(await updates.check(), 1);
    expect(bridge.versions.values.single, '1.2.0');
    final reopened = PluginUpdates(
      bridge,
      paths,
      assets: _EmptyAssets(),
      download: download,
      now: () => now,
    );
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.channels.first, 'https://second.example/catalog.json');
    expect(reopened.lastCheck, now);
    catalogs['first.example'] = _channel('1.3.0');
    bridge.reject = true;
    expect(await reopened.check(force: true), 0);
    expect(bridge.versions.values.single, '1.2.0');
    expect(reopened.issues.join(), contains('Configuration migration failed'));
    expect(await Directory(paths.temporary).list().toList(), isEmpty);
  });
  test('corrupted downloads never reach the installer and automatic updates can be disabled', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-channel-integrity-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
    final bridge = _Bridge();
    final files = _channel('1.2.0');
    files['org.example.source.photos/plugin.wasm'] = [0, 1, 2];
    var requests = 0;
    final updates = PluginUpdates(
      bridge,
      paths,
      assets: _EmptyAssets(),
      download: (url, max) async {
        requests++;
        return files[url.path.substring(1)]!;
      },
    );
    addTearDown(updates.dispose);
    await updates.configure(
      channels: ['https://example.com/catalog.json'],
      enabled: false,
    );
    expect(await updates.check(), 0);
    expect(requests, 0);
    expect(await updates.check(force: true), 0);
    expect(bridge.calls, isEmpty);
    expect(bridge.versions.values.single, '1.0.0');
    expect(updates.issues.join(), contains('checksum mismatch'));
  });
  test('browse preserves widget kind, i18n metadata, description, builtin flag, and logo_data_url', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-channel-i18n-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
    final bridge = _Bridge()..versions.clear();
    final logoBytes = File('../../plugins/image-fit/logo.png')
        .readAsBytesSync();
    final logoDataUrl = 'data:image/png;base64,${base64Encode(logoBytes)}';
    final validHash = 'b' * 64;
    final rawCatalog = utf8.encode(
      jsonEncode({
        'schema_version': 1,
        'plugins': [
          {
            'id': 'org.wallpaper.widget.widget-story',
            'version': '0.1.0',
            'name': 'Picture Story Widget',
            'description': 'Shows the story of your current wallpaper.',
            'name_i18n': {'en': 'Picture Story Widget', 'zh': '壁纸故事小组件'},
            'description_i18n': {
              'en': 'Shows the story of your current wallpaper.',
              'zh': '展示当前壁纸的背景故事。',
            },
            'kind': 'widget',
            'builtin': false,
            'logo_data_url': logoDataUrl,
            'files': {
              'plugin.toml': validHash,
              'plugin.wasm': validHash,
              'logo.png': validHash,
              'README.md': validHash,
            },
          },
        ],
      }),
    );
    final updates = PluginUpdates(
      bridge,
      paths,
      assets: _EmptyAssets(),
      download: (url, max) async => rawCatalog,
    );
    addTearDown(updates.dispose);
    await updates.configure(channels: ['https://example.com/catalog.json']);
    await updates.browse();
    expect(updates.catalogIssues, isEmpty);
    final entry = updates.catalog.single;
    expect(entry.kind, 'widget');
    expect(entry.builtin, isFalse);
    expect(entry.localizedName('zh'), '壁纸故事小组件');
    expect(entry.localizedDescription('zh'), '展示当前壁纸的背景故事。');
    expect(entry.logoBytes, isNotNull);
  });
  test('install stages and SHA-256 verifies optional i18n/<locale>.json files including zh-Hant and community locales', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-channel-i18n-stage-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
    final bridge = _Bridge()..versions.clear();
    final coreFiles = {
      for (final name in [
        'plugin.toml',
        'plugin.wasm',
        'logo.png',
        'README.md',
      ])
        name: utf8.encode('core $name'),
      'i18n/en.json': utf8.encode('{"name":"Demo","description":"Demo"}'),
      'i18n/zh-Hant.json': utf8.encode('{"name":"範例","description":"範例"}'),
      'i18n/nl.json': utf8.encode('{"name":"Demo NL","description":"Demo NL"}'),
    };
    final rawCatalog = utf8.encode(
      jsonEncode({
        'schema_version': 1,
        'plugins': [
          {
            'id': 'org.example.source.i18n',
            'version': '1.0.0',
            'name': 'Demo',
            'kind': 'source',
            'files': {
              for (final item in coreFiles.entries)
                item.key: sha256.convert(item.value).toString(),
            },
          },
        ],
      }),
    );
    final stagedFiles = <String>[];
    final updates = PluginUpdates(
      bridge,
      paths,
      assets: _EmptyAssets(),
      download: (url, max) async {
        if (url.path == '/catalog.json') return rawCatalog;
        final rel = url.path.replaceFirst('/org.example.source.i18n/', '');
        return coreFiles[rel]!;
      },
      install: (args) async {
        final stage = Directory(args['package'] as String);
        for (final entity in stage.listSync(recursive: true)) {
          if (entity is File) {
            stagedFiles.add(
              entity.path
                  .substring(stage.path.length + 1)
                  .replaceAll('\\', '/'),
            );
          }
        }
        return {
          'descriptor': {
            'manifest': {'id': args['id'], 'version': args['version']},
          },
        };
      },
    );
    addTearDown(updates.dispose);
    await updates.configure(channels: ['https://example.com/catalog.json']);
    await updates.browse();
    final entry = updates.catalog.single;
    expect(
      entry.files.keys,
      containsAll(['i18n/en.json', 'i18n/zh-Hant.json', 'i18n/nl.json']),
    );
    await updates.install(entry);
    expect(
      stagedFiles,
      containsAll([
        'plugin.toml',
        'plugin.wasm',
        'logo.png',
        'README.md',
        'i18n/en.json',
        'i18n/zh-Hant.json',
        'i18n/nl.json',
      ]),
    );
  });
  test('browse includes bundled catalog, prefers newer local/bundled semver over stale remote, and installs from assets', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-bundled-newer-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
    final packagesDir = await Directory('${directory.path}/plugin-packages')
        .create();
    final bridge = _Bridge()..versions.clear();

    final remoteFiles = _channel('1.0.0');
    final localFiles = _channel('1.2.0');
    await File('${packagesDir.path}/catalog.json')
        .writeAsBytes(localFiles['catalog.json']!);
    await Directory('${packagesDir.path}/org.example.source.photos')
        .create(recursive: true);
    for (final name in [
      'plugin.toml',
      'plugin.wasm',
      'logo.png',
      'README.md',
    ]) {
      await File('${packagesDir.path}/org.example.source.photos/$name')
          .writeAsBytes(localFiles['org.example.source.photos/$name']!);
    }

    final bundledCore = {
      for (final name in [
        'plugin.toml',
        'plugin.wasm',
        'logo.png',
        'README.md',
      ])
        name: utf8.encode('bundled $name 0.2.0'),
    };
    final bundledAssets = _MemoryAssets({
      'assets/bundled-plugins/catalog.json': utf8.encode(
        jsonEncode({
          'schema_version': 1,
          'plugins': [
            {
              'id': 'org.wallpaper.processor.super-resolution',
              'version': '0.2.0',
              'name': 'Still Super Resolution',
              'kind': 'image_processor',
              'builtin': true,
              'files': {
                for (final item in bundledCore.entries)
                  item.key: sha256.convert(item.value).toString(),
              },
            },
          ],
        }),
      ),
      for (final item in bundledCore.entries)
        'assets/bundled-plugins/org.wallpaper.processor.super-resolution/${item.key}':
            item.value,
    });

    final updates = PluginUpdates(
      bridge,
      paths,
      assets: bundledAssets,
      packages: packagesDir,
      download: (url, max) async => remoteFiles[url.path.substring(1)]!,
    );
    addTearDown(updates.dispose);
    await updates.configure(channels: ['https://stale.example/catalog.json']);
    await updates.browse();
    expect(updates.catalog.length, 2);
    final photos = updates.catalog.singleWhere(
      (e) => e.id == 'org.example.source.photos',
    );
    expect(photos.version, '1.2.0');
    expect(photos.channel, isNull);

    final superRes = updates.catalog.singleWhere(
      (e) => e.id == 'org.wallpaper.processor.super-resolution',
    );
    expect(superRes.bundled, isTrue);
    expect(superRes.builtin, isTrue);
    await updates.install(superRes);
    expect(
      bridge.versions['org.wallpaper.processor.super-resolution'],
      '0.2.0',
    );
  });
}
