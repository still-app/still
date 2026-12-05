import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/library_workspace/feed_coordinator.dart';
import 'package:still_desktop/features/library_workspace/view_state.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/rotation_rule.dart';
import 'package:still_desktop/models/source_instance.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/automation_controller.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/gallery_feed.dart';
import 'package:still_desktop/services/source_manager.dart';

WallpaperAsset _asset(
  String id,
  String sourceId, {
  String? path,
  bool favorite = false,
}) => WallpaperAsset(
  id: id,
  title: 'Title $id',
  assetPath: path ?? '/tmp/$id.jpg',
  sourceUri: 'https://example.test/$id',
  source: WallpaperSource(sourceId, sourceId),
  sourcePluginId: sourceId,
  sourceInstanceId: sourceId,
  sourceInstanceIds: [sourceId],
  sourceDetail: sourceId,
  width: 1920,
  height: 1080,
  fileSize: '1 MB',
  author: 'Author',
  license: 'Public',
  palette: const [Color(0xFF223344)],
  favorite: favorite,
);

class _FakeBridge implements CoreBridge {
  _FakeBridge(this.automationConfig);

  Map<String, Object?> automationConfig;
  String? plannedRandomId;

  @override
  bool get available => false;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'get_automation') {
      return {'config': automationConfig, 'revision': 'rev-1'};
    }
    if (operation == 'plan_rules') {
      return {
        'actions': [
          {
            'ruleId': 'default-policy',
            'assetId': plannedRandomId ?? 'rust-fallback',
            'title': 'Fallback',
            'imagePath': '/tmp/fallback.jpg',
            'sourcePageUrl': null,
            'displayIds': ['screen-1'],
            'placement': 'fill',
            'adaptation': {'type': 'display_default'},
          },
        ],
        'nextCheckSeconds': 60,
        'decisions': <Object?>[],
      };
    }
    return <String, Object?>{};
  }
}

class _AvailableBridge extends _FakeBridge {
  _AvailableBridge(super.automationConfig);
  @override
  bool get available => true;
}

void main() {
  test(
    'interleaveAssetsBySource mixes wallpapers round-robin across sources',
    () {
      final assets = [
        _asset('b1', 'bing'),
        _asset('b2', 'bing'),
        _asset('b3', 'bing'),
        _asset('n1', 'nasa-apod'),
        _asset('n2', 'nasa-apod'),
        _asset('u1', 'unsplash'),
      ];
      final mixed = interleaveAssetsBySource(assets);
      expect(mixed.map((a) => a.id).toList(), [
        'b1',
        'n1',
        'u1',
        'b2',
        'n2',
        'b3',
      ]);
    },
  );

  test('GalleryFeed requests initial re-interleave when late sources finish startup', () async {
    final policy = ContentPolicyController(_FakeBridge(const {}));
    final feed = GalleryFeed(policy, pageSize: 24, shuffleSeed: 42);

    // Source 1 finishes first with 6 items.
    feed.reconcile([for (var i = 0; i < 6; i++) _asset('b$i', 'bing')]);
    await feed.loadMore();
    expect(feed.visible, hasLength(6));
    expect(feed.shouldReinterleaveInitialFeed, isFalse);

    // Sources 2 and 3 arrive shortly afterward during startup.
    feed.reconcile([
      for (var i = 0; i < 6; i++) _asset('b$i', 'bing'),
      for (var i = 0; i < 6; i++) _asset('n$i', 'nasa-apod'),
      for (var i = 0; i < 6; i++) _asset('u$i', 'unsplash'),
    ]);
    expect(feed.shouldReinterleaveInitialFeed, isTrue);

    feed.reset();
    await feed.loadMore();
    final firstThreeSources = feed.visible
        .take(3)
        .map((a) => a.sourceInstanceId)
        .toSet();
    expect(firstThreeSources, {'bing', 'nasa-apod', 'unsplash'});
  });

  test('PersistedAppSettings defaults rotationShuffle to false for row-by-row playback', () {
    final settings = PersistedAppSettings.fromJson(const {});
    expect(settings.rotationShuffle, isFalse);
  });

  test(
    'AutomationController forwards Rust planner sequential action directly',
    () async {
      final bridge = _AvailableBridge({
        'schemaVersion': 1,
        'enabled': true,
        'defaultPolicyId': 'default-policy',
        'rules': [
          {
            'id': 'default-policy',
            'name': 'Default rotation',
            'enabled': true,
            'priority': -2147483648,
            'target_display_ids': <String>[],
            'triggers': [
              {'type': 'interval_seconds', 'value': 30},
            ],
            'sources': [
              {'type': 'local_library'},
            ],
            'selection_mode': 'sequential',
            'avoid_recent_count': 0,
            'placement': 'fill',
            'updated_at': '2026-11-23T00:00:00.000Z',
            'deleted_at': null,
          },
        ],
      });
      // Rotation selection is owned by the Rust core planner (`plan_rules`).
      bridge.plannedRandomId = 'm_third';

      final applied = <String>[];
      final controller = AutomationController(
        core: bridge,
        configurationPath: 'automation.json',
        displayIds: () => const ['screen-1'],
        applyAction: (action, lease) async {
          applied.add(action.assetId);
        },
      );
      await controller.initialize({'enabled': true, 'shuffle': false});
      expect(
        controller.config?.defaultPolicy?.rule.selectionMode,
        RotationSelectionMode.sequential,
      );

      await controller.rotateNow();
      expect(applied, ['m_third']);
      controller.dispose();
    },
  );

  test('LibraryFeedCoordinator retains visible items without blanking during late-source re-interleave', () async {
    final policy = ContentPolicyController(_AvailableBridge(const {}));
    var changeCount = 0;
    final coordinator = LibraryFeedCoordinator(
      policy: policy,
      onChanged: () => changeCount++,
      shuffleSeed: 42,
    );

    const query = LibraryQuery();
    const sources = [
      WallpaperSource('bing', 'Bing'),
      WallpaperSource('nasa-apod', 'NASA APOD'),
      WallpaperSource('unsplash', 'Unsplash'),
    ];

    coordinator.reconcile(
      [for (var i = 0; i < 6; i++) _asset('b$i', 'bing')],
      query,
      sources,
    );
    await coordinator.loadSavedPage();
    expect(coordinator.visible, hasLength(6));

    // Late sources arrive: coordinator resets internal feed for re-interleaving
    // cleanly while keeping the previously rendered items visible until appended.
    coordinator.reconcile(
      [
        for (var i = 0; i < 6; i++) _asset('b$i', 'bing'),
        for (var i = 0; i < 6; i++) _asset('n$i', 'nasa-apod'),
        for (var i = 0; i < 6; i++) _asset('u$i', 'unsplash'),
      ],
      query,
      sources,
    );
    expect(coordinator.visible, hasLength(6));
    expect(coordinator.visible, isNotEmpty);

    await coordinator.revealStreamedBatch();
    expect(coordinator.visible, hasLength(18));
    expect(changeCount, greaterThan(0));
    coordinator.dispose();
    policy.dispose();
  });

  test('GalleryFeed lockSequence freezes prefix, deduplicates non-favorites, repeats favorites non-adjacently, and appends strictly to tail', () {
    final policy = ContentPolicyController(_AvailableBridge(const {}));
    final feed = GalleryFeed(policy, pageSize: 24, shuffleSeed: 17);
    addTearDown(policy.dispose);

    final initial = [
      for (var i = 0; i < 12; i++) _asset('b$i', 'bing', favorite: i == 0),
      for (var i = 0; i < 6; i++) _asset('u$i', 'unsplash'),
    ];
    // Feed an explicit persisted sequence containing a duplicate non-favorite
    // and consecutive favorites to verify sequence normalization, then lock.
    feed.setPersistedOrder(['b0', 'b0', 'u0', 'u0', 'b1', 'b2', 'u1', 'b0']);
    feed.reconcile(initial);
    feed.lockSequence();

    final lockedIds = feed.allMatched.map((a) => a.id).toList();
    // Non-favorite u0 appears only once.
    expect(lockedIds.where((id) => id == 'u0'), hasLength(1));
    // No adjacent duplicates even for favorites.
    for (var i = 1; i < lockedIds.length; i++) {
      expect(lockedIds[i], isNot(equals(lockedIds[i - 1])));
    }
    // Every item present is in the locked sequence.
    expect(lockedIds.toSet(), hasLength(initial.length));

    // Now append 3 brand-new wallpapers and reconcile again: earlier slots stay identical!
    final expanded = [
      ...initial,
      _asset('n1', 'nasa-apod'),
      _asset('n2', 'nasa-apod'),
      _asset('n3', 'nasa-apod'),
    ];
    feed.reconcile(expanded);
    final afterAppendIds = feed.allMatched.map((a) => a.id).toList();
    expect(afterAppendIds.take(lockedIds.length).toList(), equals(lockedIds));
    expect(afterAppendIds.skip(lockedIds.length).toSet(), {'n1', 'n2', 'n3'});
  });

  test('LibraryFeedCoordinator skips cold-start remote fetch when >= pageSize cached, and fetches near end when buffer shrinks', () async {
    final bridge = _RecordingSourceBridge();
    final policy = ContentPolicyController(bridge);
    final sources = SourceManager(bridge)
      ..instances = [
        const SourceInstance(
          id: 'bing-inst',
          pluginId: 'bing',
          name: 'Bing',
          enabled: true,
          pluginEnabled: true,
          useProxy: false,
          config: {},
          configuredSecrets: {},
          folders: [],
          contents: [
            SourceContent(
              id: 'daily',
              name: 'Daily',
              enabled: true,
              config: {},
            ),
          ],
        ),
      ];
    final coordinator = LibraryFeedCoordinator(
      policy: policy,
      onChanged: () {},
      shuffleSeed: 42,
    )..attach(sources);
    addTearDown(() {
      coordinator.dispose();
      sources.dispose();
      policy.dispose();
    });

    const query = LibraryQuery();
    const catalog = [WallpaperSource('bing', 'Bing')];
    // 26 cached items (>= pageSize 24): initial startup discovery must NOT hit remote source.
    coordinator.reconcile(
      [for (var i = 0; i < 26; i++) _asset('b$i', 'bing')],
      query,
      catalog,
    );
    await coordinator.startDiscovery();
    await coordinator.pending;

    expect(coordinator.visible, hasLength(24));
    expect(bridge.sourceCommands, isEmpty);

    // Scrolling near end leaves only 2 buffered items (< 24), so remote fetch triggers.
    await coordinator.ensureMore(nearEnd: true);
    await coordinator.pending;
    expect(bridge.sourceCommands, isNotEmpty);
    expect(bridge.sourceCommands, contains('preview'));
  });
}

class _RecordingSourceBridge extends _AvailableBridge {
  _RecordingSourceBridge() : super(const {});
  final sourceCommands = <String>[];

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'sources') {
      final cmd = arguments['command'] as String? ?? '';
      sourceCommands.add(cmd);
      if (cmd == 'preview') {
        return {
          'items': [
            {'id': 'remote-1'},
          ],
          'preview_token': 'tok-1',
          'next_cursor': null,
        };
      }
      if (cmd == 'import') {
        return {'imported': 1, 'reused': 0, 'failed': <String>[]};
      }
    }
    return super.request(operation, arguments);
  }
}
