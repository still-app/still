import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/state/still_app_state.dart';

import 'support/state_fixture_actions.dart';
import 'support/ui_test_core.dart';
import 'support/ui_test_persistence.dart';
import 'support/ui_test_platform.dart';

const _assetId = '3a46ba55-0289-4886-97bc-519d26b51d05';
const _policyId = 'example.source-frequency';

/// Exercises the actual State -> projection -> feed -> bridge path. Only the
/// native database/plugin boundary is substituted; no ordering lives here.
class _MembershipCore extends MemoryCoreBridge {
  _MembershipCore(this.path) {
    for (final id in memberships) {
      instances[id] = {
        'instance': {
          'id': id,
          'plugin_id': 'org.wallpaper.source.local-folders',
          'name': id == 'folder-a' ? '本地相册' : '旅行照片',
          'enabled': true,
          'use_proxy': false,
          'config': <String, Object?>{},
        },
        'contents': <Object?>[],
        'configuredSecrets': <String>[],
        'folders': <Object?>[],
      };
    }
  }
  final String path;
  List<String> memberships = ['folder-a', 'folder-b'];
  final orders = <Map<String, Object?>>[];
  final favoriteWrites = <bool>[];
  Map<String, String> overrides = {};
  int revision = 0;

  Map<String, Object?> get original => {
    'title': 'A real source photograph',
    'description': 'The actual source story remains available.',
    'author': 'Source photographer',
    'license': 'Source license',
    'sourceUri': 'https://example.com/photograph',
    'attributionText': 'Original source credit',
  };

  Map<String, Object?> get document => {
    'assetId': _assetId,
    'revision': '$revision',
    'original': original,
    'overrides': Map.of(overrides),
  };

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'snapshot') {
      return {
        'assets': [
          {
            'id': _assetId,
            'local_path': path,
            'source_plugin_id': 'org.wallpaper.source.local-folders',
            'title': original['title'],
            'description': original['description'],
            'source_page_url': original['sourceUri'],
            'width': 2560,
            'height': 1440,
            'content_hash': 'same-photo-bytes',
            'metadata': {'source_instance_id': null},
            'attribution': {
              'author': original['author'],
              'license': original['license'],
              'text': original['attributionText'],
            },
          },
        ],
        'sourceMemberships': [
          for (final id in memberships)
            {'assetId': _assetId, 'sourceInstanceId': id},
        ],
      };
    }
    if (operation == 'library_metadata') {
      if (arguments['command'] == 'list') return <Object?>[];
      expect(arguments['asset_id'], _assetId);
      expect(arguments['path'], path);
      if (arguments['command'] == 'save') {
        expect(arguments['expected_revision'], '$revision');
        for (final entry in (arguments['patch'] as Map).entries) {
          if (entry.value == null) {
            overrides.remove(entry.key);
          } else {
            overrides[entry.key as String] = entry.value as String;
          }
        }
        revision++;
      }
      return document;
    }
    if (operation == 'set_favorite') {
      expect(arguments['asset_id'], _assetId);
      favoriteWrites.add(arguments['favorite'] as bool);
      return null;
    }
    if (operation == 'content_policy') {
      if (arguments['command'] == 'list') {
        return {
          'active_plugin_id': _policyId,
          'plugins': [
            {
              'descriptor': {
                'manifest': {
                  'id': _policyId,
                  'name': 'Frequency',
                  'description': 'Source instance frequency',
                  'version': '1.0.0',
                },
                'content_policy': {
                  'scopes': ['gallery'],
                  'controls': <Object?>[],
                },
              },
              'enabled': true,
              'config': {
                'source_weights': {'folder-a': 1, 'folder-b': 9},
              },
            },
          ],
        };
      }
      expect(arguments['command'], 'order');
      orders.add(arguments);
      return {
        'ordered_ids': (arguments['candidates'] as List)
            .cast<Map>()
            .map((candidate) => candidate['id'])
            .toList(),
        'state': {'continued': true},
      };
    }
    return super.request(operation, arguments);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('State refresh carries every local source association through home ordering without losing edits or favorites', () async {
    final root = await Directory.systemTemp.createTemp(
      'still-state-membership-',
    );
    addTearDown(() => root.delete(recursive: true));
    final paths = PortablePaths.discover(root: '${root.path}/用户图库');
    await paths.ensureLayout();
    final image = await File('test/fixtures/images/iceland-coast.png')
        .copy('${paths.libraryItems}/原图.png');
    final bytes = await image.readAsBytes();
    final local = WallpaperAsset(
      id: _assetId,
      title: 'Original filename',
      assetPath: image.path,
      sourceUri: image.uri.toString(),
      source: WallpaperSource.local,
      sourceDetail: 'localLibrary',
      width: 128,
      height: 128,
      fileSize: '',
      author: '',
      license: '',
      palette: const [],
      thumbnailPath: image.path,
    );
    final core = _MembershipCore(image.path);
    final state = StillAppState(
      initialWallpapers: [local],
      coreBridge: core,
      wallpaperService: FakeWallpaperApplicationService(
        paths: paths,
        platform: const FakeWallpaperPlatform(),
      ),
      stateRepository: MemoryAppStateRepository(),
      localLibraryRepository: const EmptyLocalLibraryStore(),
      coreCacheStore: RecordingCoreCacheStore(),
      logSink: const MemoryLogSink(),
      startupService: MemoryStartupService(),
    );
    addTearDown(state.dispose);
    await state.sources.load();
    expect(state.sources.instances.map((instance) => instance.id), [
      'folder-a',
      'folder-b',
    ]);
    await state.library.metadata.load();
    await state.library.contentPolicy.load();
    await state.refreshSourceLibrary();
    expect(state.library.assets.single.id, _assetId);
    expect(state.library.view.visible.single.sourceInstanceIds, [
      'folder-a',
      'folder-b',
    ]);
    expect((core.orders.single['candidates'] as List).single, {
      'id': _assetId,
      'source_instance_id': 'folder-a',
      'source_instance_ids': ['folder-a', 'folder-b'],
    });
    state.library.select(_assetId);
    state.library.toggleFavorite(_assetId);
    await Future<void>.delayed(Duration.zero);
    expect(core.favoriteWrites, [true]);
    final document = await state.library.metadata.read(
      state.library.view.selected!,
    );
    await state.library.metadata.save(
      state.library.view.selected!,
      expectedRevision: document.revision,
      patch: {
        LibraryMetadataField.title: 'My title',
        LibraryMetadataField.author: 'My attribution note',
      },
    );

    core.memberships = ['folder-b'];
    await state.refreshSourceLibrary();
    final updated = state.library.assets.single;
    expect(updated.sourceInstanceId, 'folder-b');
    expect(updated.sourceInstanceIds, ['folder-b']);
    expect(updated.title, 'My title');
    expect(updated.author, 'My attribution note');
    expect(updated.description, core.original['description']);
    expect(updated.attributionText, core.original['attributionText']);
    expect(updated.favorite, isTrue);
    expect(updated.thumbnailPath, local.thumbnailPath);
    expect(state.library.view.selected?.id, _assetId);

    // A fresh home query must use current memberships rather than the primary
    // projected during the previous refresh; existing views are not shuffled.
    state.library.contentPolicy.resetFeed();
    await state.loadMoreHomeFeed();
    expect((core.orders.last['candidates'] as List).single, {
      'id': _assetId,
      'source_instance_id': 'folder-b',
      'source_instance_ids': ['folder-b'],
    });
    expect(core.orders.last['state'], isNull);
    expect(state.library.view.visible.single.id, _assetId);
    expect(state.library.view.visible.single.favorite, isTrue);
    expect(
      state.library.view.visible.single.description,
      core.original['description'],
    );
    expect(await image.readAsBytes(), bytes);
    expect(core.overrides, {
      'title': 'My title',
      'author': 'My attribution note',
    });
  });
}
