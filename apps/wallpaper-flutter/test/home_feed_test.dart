import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/library_workspace/view_state.dart';
import 'package:still_desktop/models/content_policy.dart';
import 'package:still_desktop/models/source_instance.dart';
import 'package:still_desktop/models/source_plugin.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/state/still_app_state.dart';

import 'support/state_fixture_actions.dart';

WallpaperAsset asset(String source, int index) => WallpaperAsset(
  id: '$source-$index',
  title: source,
  assetPath: '/$source/$index.jpg',
  sourceUri: 'https://example.com/$index',
  source: WallpaperSource(source, source),
  sourceInstanceId: source,
  sourceDetail: '',
  width: 1920,
  height: 1080,
  fileSize: '',
  author: '',
  license: '',
  palette: const [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('large APOD history is buffered and later batches preserve displayed positions', () async {
    final root = Directory.systemTemp.createTempSync('still-feed-');
    final model = StillAppState(
      coreBridge: const UnavailableCoreBridge('offline test'),
      wallpaperService: WallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
      ),
      initialWallpapers: [
        for (var index = 0; index < 145; index++) asset('apod', index),
        for (var index = 0; index < 20; index++) asset('earth', index),
        for (var index = 0; index < 15; index++) asset('bing', index),
      ],
    );
    addTearDown(() {
      model.dispose();
      root.deleteSync(recursive: true);
    });
    expect(model.library.view.visible, hasLength(24));
    expect(
      model.library.view.visible.where(
        (item) => item.sourceInstanceId == 'apod',
      ),
      hasLength(8),
    );
    await model.loadMoreHomeFeed();
    final first = model.library.view.visible.map((item) => item.id).toList();
    await model.loadMoreHomeFeed();
    expect(model.library.view.visible.take(24).map((item) => item.id), first);
    expect(model.library.view.visible, hasLength(48));
    expect(model.library.view.feed.hasBuffered, isTrue);
    model.toggleLibrarySource(const WallpaperSource('apod', 'apod'));
    await Future<void>.delayed(Duration.zero);
    expect(
      model.library.view.visible.any((item) => item.sourceInstanceId == 'apod'),
      isFalse,
    );
    expect(model.library.view.visible, hasLength(24));
  });

  test(
    'new Bing images join the next batch ahead of an APOD backlog',
    () async {
      final controller = ContentPolicyController(
        const UnavailableCoreBridge('offline'),
      );
      addTearDown(controller.dispose);
      await controller.appendCandidates([
        for (var index = 0; index < 100; index++)
          ContentPolicyCandidate('a$index', sourceInstanceId: 'apod'),
        for (var index = 0; index < 2; index++)
          ContentPolicyCandidate('b$index', sourceInstanceId: 'bing'),
      ], limit: 4);
      final first = controller.visibleIds;
      final next = await controller.appendCandidates([
        for (var index = 2; index < 6; index++)
          ContentPolicyCandidate('b$index', sourceInstanceId: 'bing'),
      ], limit: 4);
      expect(next.where((id) => id.startsWith('b')), hasLength(2));
      expect(controller.visibleIds.take(4), first);
      expect(controller.visibleIds.toSet(), hasLength(8));
    },
  );

  test(
    'setup status uses inherited settings and saved credential presence',
    () {
      final plugin = SourcePlugin(
        id: 'test',
        name: 'test',
        description: '',
        version: '1',
        logoBytes: Uint8List(0),
        settings: [
          const PluginSetting(
            id: 'artist',
            label: 'Artist',
            type: PluginSettingType.text,
            required: true,
            width: PluginSettingWidth.full,
            defaultValue: null,
            choices: const [],
          ),
          const PluginSetting(
            id: 'key',
            label: 'Key',
            type: PluginSettingType.secret,
            required: true,
            width: PluginSettingWidth.full,
            defaultValue: null,
            choices: const [],
          ),
        ],
      );
      const instance = SourceInstance(
        id: 'one',
        pluginId: 'test',
        name: 'one',
        enabled: true,
        useProxy: false,
        config: {'artist': 'saved-artist'},
        configuredSecrets: {},
        folders: [],
        contents: [],
      );
      expect(instance.missingSettings(plugin).map((field) => field.id), [
        'key',
      ]);
      expect(
        instance
            .missingSettings(
              plugin,
              const SourceContent(
                id: 'content',
                name: 'content',
                enabled: true,
                config: {'artist': ''},
              ),
            )
            .map((field) => field.id),
        ['artist', 'key'],
      );
    },
  );

  test('Variety-style ban, landscape, display resolution and dark/light tone filters work cleanly', () async {
    final root = Directory.systemTemp.createTempSync('still-variety-filter-');
    const darkWide = WallpaperAsset(
      id: 'dark-4k',
      title: 'Dark 4K',
      assetPath: '/dark.jpg',
      sourceUri: 'https://example.com/1',
      source: WallpaperSource('wallhaven', 'Wallhaven'),
      sourceDetail: '',
      width: 3840,
      height: 2160,
      fileSize: '',
      author: '',
      license: '',
      palette: [Color(0xFF12161E), Color(0xFF1F2630)],
    );
    const lightWide = WallpaperAsset(
      id: 'light-hd',
      title: 'Light HD',
      assetPath: '/light.jpg',
      sourceUri: 'https://example.com/2',
      source: WallpaperSource('bing', 'Bing'),
      sourceDetail: '',
      width: 1920,
      height: 1080,
      fileSize: '',
      author: '',
      license: '',
      palette: [Color(0xFFEFEFEF), Color(0xFFDCE6F2)],
    );
    const portrait = WallpaperAsset(
      id: 'portrait-1',
      title: 'Portrait',
      assetPath: '/portrait.jpg',
      sourceUri: 'https://example.com/3',
      source: WallpaperSource('reddit', 'Reddit'),
      sourceDetail: '',
      width: 1200,
      height: 1800,
      fileSize: '',
      author: '',
      license: '',
      palette: [Color(0xFF202020)],
    );
    final model = StillAppState(
      coreBridge: const UnavailableCoreBridge('offline'),
      wallpaperService: WallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
      ),
      initialWallpapers: [darkWide, lightWide, portrait],
    );
    addTearDown(() {
      model.dispose();
      root.deleteSync(recursive: true);
    });
    expect(model.library.view.visible, hasLength(3));

    // Landscape filter hides portrait IMMEDIATELY without blanking out matching items
    await model.library.ensureMore();
    model.library.setQuery(const LibraryQuery(landscapeOnly: true));
    expect(
      model.library.view.visible.map((a) => a.id),
      unorderedEquals(['dark-4k', 'light-hd']),
    );

    // Dark tone filter keeps only dark-4k
    model.library.setQuery(
      const LibraryQuery(
        landscapeOnly: true,
        toneFilter: WallpaperToneFilter.dark,
      ),
    );
    await model.library.ensureMore();
    expect(model.library.view.visible.map((a) => a.id), ['dark-4k']);

    // Ban hides wallpaper and clearBanned restores it
    model.library.setQuery(const LibraryQuery());
    await model.library.ensureMore();
    model.library.banAsset('dark-4k');
    expect(model.library.view.bannedCount, 1);
    expect(
      model.library.view.visible.map((a) => a.id),
      isNot(contains('dark-4k')),
    );
    model.library.clearBanned();
    await model.library.ensureMore();
    expect(model.library.view.bannedCount, 0);
    expect(model.library.view.visible.map((a) => a.id), contains('dark-4k'));
  });
}
