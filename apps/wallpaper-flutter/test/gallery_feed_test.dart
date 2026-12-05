import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/gallery_feed.dart';

WallpaperAsset picture(
  String id,
  String instance, {
  String? hash,
  String? path,
  List<String> memberships = const [],
}) => WallpaperAsset(
  id: id,
  title: id,
  assetPath: path ?? '/library/$id.jpg',
  sourceUri: 'https://example.com/$id',
  source: const WallpaperSource('third.party.source', 'Example'),
  sourceInstanceId: instance,
  sourceInstanceIds: memberships,
  contentHash: hash,
  sourceDetail: '',
  width: 1920,
  height: 1080,
  fileSize: '',
  author: '',
  license: '',
  palette: const [],
);

class DeferredPolicy implements CoreBridge {
  final started = Completer<void>();
  final result = Completer<Object?>();
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) {
    if (!started.isCompleted) started.complete();
    return result.future;
  }
}

class DelayedSavedPolicy implements CoreBridge {
  final listStarted = Completer<void>();
  final savedConfiguration = Completer<Object?>();
  final orderStarted = Completer<void>();
  final orderedPage = Completer<Object?>();
  final commands = <String>[];

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) {
    expect(operation, 'content_policy');
    final command = arguments['command'] as String;
    commands.add(command);
    if (command == 'list') {
      listStarted.complete();
      return savedConfiguration.future;
    }
    if (command == 'order') {
      expect(arguments['limit'], 24);
      expect((arguments['candidates'] as List).length, 48);
      orderStarted.complete();
      return orderedPage.future;
    }
    throw StateError('Unexpected policy command $command');
  }
}

void main() {
  test('first page awaits saved policy and weighted ordering before exposing pictures', () async {
    final bridge = DelayedSavedPolicy();
    final policy = ContentPolicyController(bridge);
    addTearDown(policy.dispose);
    final feed = GalleryFeed(policy);
    feed.reconcile([
      for (var index = 0; index < 24; index++) ...[
        picture('a$index', 'instance-a'),
        picture('b$index', 'instance-b'),
      ],
    ]);
    expect(feed.visible, isEmpty);
    final loading = feed.loadMore();
    await bridge.listStarted.future;
    expect(bridge.commands, ['list']);
    expect(policy.visibleIds, isEmpty);
    expect(feed.visible, isEmpty);

    bridge.savedConfiguration.complete({
      'active_plugin_id': 'saved.weighted-policy',
      'plugins': [
        {
          'descriptor': {
            'manifest': {
              'id': 'saved.weighted-policy',
              'name': 'Saved weights',
              'description': 'Previously enabled ordering policy',
              'version': '1.0',
            },
            'content_policy': {
              'scopes': ['gallery'],
              'controls': <Object?>[],
            },
          },
          'enabled': true,
          'config': {
            'weights': {'instance-a': 1, 'instance-b': 10},
          },
        },
      ],
    });
    await bridge.orderStarted.future;
    expect(policy.activePluginId, 'saved.weighted-policy');
    expect(policy.configFor('saved.weighted-policy'), {
      'weights': {'instance-a': 1, 'instance-b': 10},
    });
    expect(bridge.commands, ['list', 'order']);
    expect(feed.visible, isEmpty);
    expect(policy.visibleIds, isEmpty);

    final weightedIds = [for (var index = 0; index < 24; index++) 'b$index'];
    bridge.orderedPage.complete({
      'ordered_ids': weightedIds,
      'state': {'credit': 0},
    });
    await loading;
    expect(feed.visible.map((asset) => asset.id), weightedIds);
    expect(policy.visibleIds, weightedIds);
  });

  test(
    'a page smaller than the source count does not starve later sources',
    () async {
      final policy = ContentPolicyController(const UnavailableCoreBridge());
      addTearDown(policy.dispose);
      final feed = GalleryFeed(policy, pageSize: 1);
      feed.reconcile([
        for (var row = 0; row < 4; row++)
          for (final source in ['a', 'b', 'c']) picture('$source$row', source),
      ]);
      for (var page = 0; page < 6; page++) {
        await feed.loadMore();
      }
      expect(feed.visible.map((asset) => asset.sourceInstanceId), [
        'a',
        'b',
        'c',
        'a',
        'b',
        'c',
      ]);
    },
  );
  test(
    'pages mix source instances locally and coalesce simultaneous appends',
    () async {
      final policy = ContentPolicyController(const UnavailableCoreBridge());
      addTearDown(policy.dispose);
      final feed = GalleryFeed(policy, pageSize: 2);
      feed.reconcile([
        picture('a1', 'a'),
        picture('a2', 'a'),
        picture('b1', 'b'),
        picture('b2', 'b'),
        picture('a3', 'a'),
        picture('b3', 'b'),
      ]);
      await Future.wait([feed.loadMore(), feed.loadMore()]);
      expect(feed.visible.map((asset) => asset.id), ['a1', 'b1']);
      expect(feed.hasBuffered, true);
      await feed.loadMore();
      expect(feed.visible.map((asset) => asset.id), ['a1', 'b1', 'a2', 'b2']);
      await feed.loadMore();
      expect(feed.hasBuffered, false);
    },
  );

  test(
    'deduplicates bytes and paths while retaining the visible representative',
    () async {
      final policy = ContentPolicyController(const UnavailableCoreBridge());
      addTearDown(policy.dispose);
      final feed = GalleryFeed(policy);
      final original = picture('original', 'a', hash: 'abc');
      feed.reconcile([original]);
      await feed.loadMore();
      feed.reconcile([
        picture('copy', 'b', hash: 'ABC'),
        picture('same-path', 'b', path: original.assetPath),
        original,
        picture('new', 'b'),
      ]);
      await feed.loadMore();
      expect(feed.visible.map((asset) => asset.id), ['original', 'new']);
      expect(feed.visible.first.sourceInstanceIds, ['a', 'b']);
      feed.reconcile([picture('new', 'b')]);
      expect(feed.visible.map((asset) => asset.id), ['new']);
    },
  );

  test('transitive identity merging retains every membership and preserves the visible identity', () async {
    final policy = ContentPolicyController(const UnavailableCoreBridge());
    addTearDown(policy.dispose);
    final feed = GalleryFeed(policy);
    final original = picture('shown', 'a', hash: 'abc');
    feed.reconcile([original]);
    await feed.loadMore();
    feed.reconcile([
      picture('path-copy', 'b', path: '/shared.jpg', hash: 'xyz'),
      picture('bridge', 'c', path: '/shared.jpg', hash: 'abc'),
      picture('shown', 'a', hash: 'abc', memberships: ['d']),
      picture('shown', 'e', hash: 'abc'),
    ]);
    await feed.loadMore();
    expect(feed.visible.single.id, 'shown');
    expect(feed.visible.single.sourceInstanceIds, ['a', 'b', 'c', 'd', 'e']);
    feed.reconcile([picture('shown', 'a', hash: 'abc')]);
    expect(feed.visible.single.sourceInstanceIds, ['a']);
  });

  test(
    'a deleted buffered picture cannot return through an old policy result',
    () async {
      final bridge = DeferredPolicy();
      final policy = ContentPolicyController(bridge)
        ..activePluginId = 'test.policy';
      addTearDown(policy.dispose);
      final feed = GalleryFeed(policy, pageSize: 1);
      feed.reconcile([picture('removed', 'a'), picture('retained', 'b')]);
      final loading = feed.loadMore();
      await bridge.started.future;
      feed.reconcile([picture('retained', 'b')]);
      bridge.result.complete({
        'ordered_ids': ['removed'],
        'state': null,
      });
      await loading;
      expect(feed.visible, isEmpty);
      expect(feed.hasBuffered, true);
      policy.activePluginId = null;
      await feed.loadMore();
      expect(feed.visible.single.id, 'retained');
    },
  );

  test('restored seen history deprioritizes previously seen wallpapers until unseen are exhausted', () async {
    final policy = ContentPolicyController(const UnavailableCoreBridge())
      ..restoreSeenHistory(['a0', 'a1']);
    addTearDown(policy.dispose);
    final feed = GalleryFeed(policy, pageSize: 2, shuffleSeed: 7);
    feed.reconcile([
      picture('a0', 'inst'),
      picture('a1', 'inst'),
      picture('a2', 'inst'),
      picture('a3', 'inst'),
    ]);
    await feed.loadMore();
    expect(feed.visible.map((a) => a.id).toSet(), {'a2', 'a3'});
    await feed.loadMore();
    expect(feed.visible.map((a) => a.id).toSet(), {'a0', 'a1', 'a2', 'a3'});
  });

  test(
    'prependEarlier loads non-duplicate earlier items above the forward feed',
    () async {
      final policy = ContentPolicyController(const UnavailableCoreBridge());
      addTearDown(policy.dispose);
      final feed = GalleryFeed(policy, pageSize: 2);
      feed.reconcile([for (var i = 0; i < 6; i++) picture('p$i', 'inst')]);
      await feed.loadMore();
      expect(feed.visible.map((a) => a.id).toList(), ['p0', 'p1']);
      expect(feed.hasEarlier, isTrue);

      final added = await feed.prependEarlier();
      expect(added, isTrue);
      expect(feed.earlierVisible.map((a) => a.id).toList(), ['p5', 'p4']);

      await feed.loadMore();
      final forwardIds = feed.visible.map((a) => a.id).toSet();
      final earlierIds = feed.earlierVisible.map((a) => a.id).toSet();
      expect(forwardIds.intersection(earlierIds), isEmpty);
      expect(forwardIds, {'p0', 'p1', 'p2', 'p3'});
    },
  );

  test('persisted order preserves sequence and ensureAssetVisible expands deep items', () async {
    final policy = ContentPolicyController(const UnavailableCoreBridge());
    addTearDown(policy.dispose);
    final feed = GalleryFeed(policy, pageSize: 2, shuffleSeed: 11);
    final catalog = [for (var i = 0; i < 10; i++) picture('w$i', 'src')];
    final expectedOrder = [
      'w7',
      'w2',
      'w9',
      'w0',
      'w4',
      'w1',
      'w6',
      'w3',
      'w8',
      'w5',
    ];
    feed.setPersistedOrder(expectedOrder);
    feed.reconcile(catalog);
    expect(feed.allMatched.map((a) => a.id).toList(), expectedOrder);

    await feed.loadMore();
    expect(feed.visible.map((a) => a.id).toList(), ['w7', 'w2']);

    expect(feed.ensureAssetVisible('w1'), isTrue);
    expect(feed.visible.map((a) => a.id).toList(), [
      'w7',
      'w2',
      'w9',
      'w0',
      'w4',
      'w1',
      'w6',
    ]);

    feed.reconcile([...catalog, picture('w10', 'src')]);
    expect(feed.allMatched.sublist(0, 10).map((a) => a.id), expectedOrder);
    expect(feed.allMatched.last.id, 'w10');
  });

  test('priorSeen orders favorites ahead and non-favorites from oldest-seen to most-recent', () async {
    final policy = ContentPolicyController(const UnavailableCoreBridge())
      ..restoreSeenHistory(['oldest', 'middle', 'recent-fav', 'newest']);
    addTearDown(policy.dispose);
    final feed = GalleryFeed(policy, pageSize: 10, shuffleSeed: 5);
    final fav = picture('recent-fav', 'inst').copyWith(favorite: true);
    feed.reconcile([
      picture('newest', 'inst'),
      fav,
      picture('middle', 'inst'),
      picture('oldest', 'inst'),
    ]);
    await feed.loadMore();
    expect(feed.visible.map((a) => a.id).toList(), [
      'recent-fav',
      'oldest',
      'middle',
      'newest',
    ]);
  });
}
