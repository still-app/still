import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/source_instance.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/download_policy.dart';
import 'package:still_desktop/services/source_manager.dart';

class _SourceBridge implements CoreBridge {
  @override
  bool get available => true;
  final calls = <Map<String, Object?>>[];
  bool fail = false;
  bool partial = false;
  int deferredMs = 0;
  bool deferPreview = false;
  bool expireImport = false;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    calls.add(arguments);
    if (arguments['instance_id'] == 'broken')
      throw StateError('Source unavailable');
    switch (arguments['command']) {
      case 'preview':
        if (arguments['instance_id'] == 'good' && deferPreview)
          throw CoreBridgeRequestException('source_deferred:$deferredMs');
        if (fail) throw StateError('Network unavailable');
        return {
          'preview_token': arguments['cursor'] ?? 'first',
          'next_cursor': arguments['cursor'] == null ? 'page-2' : null,
        };
      case 'import':
        if (expireImport) {
          expireImport = false;
          throw const CoreBridgeRequestException(
            'Configuration changed or preview expired; refresh the content',
          );
        }
        final pageFailed = partial;
        return {
          'imported': pageFailed ? 0 : 2,
          'reused': pageFailed ? 0 : 1,
          'failed': pageFailed ? ['Image unavailable'] : <String>[],
          'retryAfterMs': arguments['instance_id'] == 'good' ? deferredMs : 0,
        };
    }
    throw StateError('Unexpected command');
  }
}

class _SlowSourceBridge extends _SourceBridge {
  final started = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (arguments['instance_id'] == 'other' &&
        arguments['command'] == 'preview') {
      started.complete();
      await resume.future;
    }
    return super.request(operation, arguments);
  }
}

SourceInstance _instance(
  String id, {
  bool enabled = true,
  bool pluginEnabled = true,
}) => SourceInstance(
  id: id,
  pluginId: 'plugin-$id',
  name: id,
  enabled: enabled,
  pluginEnabled: pluginEnabled,
  useProxy: false,
  config: const {},
  configuredSecrets: const {},
  folders: const [],
  contents: const [
    SourceContent(id: 'content', name: 'Collection', enabled: true, config: {}),
  ],
);

void main() {
  test(
    'an explicit save waits for feed admission and propagates its failure',
    () async {
      final manager = SourceManager(_SourceBridge());
      addTearDown(manager.dispose);
      final release = Completer<void>();
      final background = manager.run(() => release.future);
      var attempted = false;
      final save = manager.exclusive(() async {
        attempted = true;
        throw StateError('Save rejected');
      });
      expect(attempted, isFalse);
      final rejected = expectLater(save, throwsStateError);
      release.complete();
      await background;
      await rejected;
      expect(attempted, isTrue);
      expect(manager.busy, isFalse);
      expect(
        manager.error,
        isNull,
        reason: 'The explicit owner receives its error',
      );
    },
  );

  test(
    'maintenance rejects waiting saves before they can mutate data',
    () async {
      final manager = SourceManager(_SourceBridge());
      addTearDown(manager.dispose);
      final release = Completer<void>();
      final background = manager.run(() => release.future);
      var writes = 0;
      final waiting = manager.exclusive(() async => writes++);
      final rejected = expectLater(waiting, throwsStateError);
      final stopped = manager.suspend();
      release.complete();
      await Future.wait([background, rejected, stopped]);
      expect(writes, 0);
      manager.resume();
      await manager.exclusive(() async => writes++);
      expect(writes, 1);
    },
  );

  test(
    'plugin master off excludes Home without overwriting child selection',
    () async {
      final bridge = _SourceBridge();
      final manager = SourceManager(bridge);
      addTearDown(manager.dispose);
      manager.instances = [_instance('good', pluginEnabled: false)];
      expect(manager.instances.single.enabled, isTrue);
      expect(manager.canUpdateLibrary({'plugin-good'}), isFalse);
      await manager.updateLibrary({'plugin-good'});
      expect(bridge.calls, isEmpty);
    },
  );

  test(
    'completed downloads become visible before a slower source finishes',
    () async {
      final bridge = _SlowSourceBridge();
      var libraryChanges = 0;
      final manager = SourceManager(
        bridge,
        onLibraryChanged: () async {
          libraryChanges++;
        },
      )..instances = [_instance('good'), _instance('other')];
      addTearDown(manager.dispose);
      final update = manager.updateLibrary({'plugin-good', 'plugin-other'});
      await bridge.started.future;
      expect(manager.busy, isTrue);
      expect(libraryChanges, 1);
      bridge.resume.complete();
      await update;
      expect(libraryChanges, 2);
      expect(manager.libraryReport!.imported, 4);
    },
  );
  testWidgets(
    'a deferred first page resumes without restarting healthy sources',
    (tester) async {
      final bridge = _SourceBridge()
        ..deferPreview = true
        ..deferredMs = 1000;
      var now = DateTime.utc(2026, 1, 1);
      final manager = SourceManager(bridge, clock: () => now)
        ..instances = [_instance('good'), _instance('other')];
      addTearDown(manager.dispose);
      const selected = {'plugin-good', 'plugin-other'};
      await manager.updateLibrary(selected, onlyUnfetched: true);
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      bridge.deferPreview = false;
      bridge.deferredMs = 0;
      bridge.calls.clear();
      await manager.updateLibrary(selected, onlyUnfetched: true);
      expect(bridge.calls.map((call) => call['instance_id']).toSet(), {'good'});
      expect(manager.hasMore(selected), isTrue);
    },
  );
  test(
    'an asynchronous source failure keeps its initiating instance context',
    () async {
      final manager = SourceManager(_SourceBridge());
      addTearDown(manager.dispose);
      final response = Completer<void>();
      final pending = manager.run(
        () => response.future,
        context: 'artstation-instance',
      );
      expect(manager.operationContext, 'artstation-instance');
      response.completeError(StateError('artist is required'));
      await pending;
      expect(manager.error, contains('artist is required'));
      expect(manager.globalError, isNull);
      expect(manager.operationContext, 'artstation-instance');
      await manager.run(() async {}, context: 'earth-instance');
      expect(manager.error, isNull);
      expect(manager.operationContext, 'earth-instance');
    },
  );
  testWidgets(
    'an expired deferred preview refreshes its own page without becoming a source failure',
    (tester) async {
      final bridge = _SourceBridge();
      var now = DateTime.utc(2026, 1, 1);
      final manager = SourceManager(bridge, clock: () => now)
        ..instances = [_instance('good')];
      addTearDown(manager.dispose);
      const selected = {'plugin-good'};
      await manager.updateLibrary(selected);
      bridge.deferredMs = 1000;
      await manager.updateLibrary(selected, more: true);
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      bridge.deferredMs = 0;
      bridge.expireImport = true;
      await manager.updateLibrary(selected, more: true);
      expect(manager.libraryReport!.failures, isEmpty);
      expect(manager.waitingForSources, isTrue);
      now = now.add(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      bridge.calls.clear();
      await manager.updateLibrary(selected, more: true);
      expect(bridge.calls.map((call) => call['command']), [
        'preview',
        'import',
      ]);
      expect(bridge.calls.first['cursor'], 'page-2');
      expect(manager.error, isNull);
      expect(manager.hasMore(selected), isFalse);
    },
  );
  testWidgets(
    'quota waits preserve partial pages, leave other sources running and resume without another API request',
    (tester) async {
      final bridge = _SourceBridge();
      var now = DateTime.utc(2026, 1, 1);
      final manager = SourceManager(bridge, clock: () => now)
        ..instances = [_instance('good'), _instance('other')];
      addTearDown(manager.dispose);
      const selected = {'plugin-good', 'plugin-other'};
      await manager.updateLibrary(selected);
      bridge.deferredMs = 1000;
      await manager.updateLibrary(selected, more: true);
      expect(manager.waitingForSources, isTrue);
      expect(manager.hasMore(selected), isFalse);
      expect(manager.libraryReport!.failures, isEmpty);
      expect(
        bridge.calls.where(
          (call) =>
              call['instance_id'] == 'other' && call['command'] == 'import',
        ),
        hasLength(2),
      );
      bridge.calls.clear();
      await manager.updateLibrary(selected, more: true);
      expect(bridge.calls, isEmpty);
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(manager.waitingForSources, isFalse);
      expect(manager.hasMore(selected), isTrue);
      bridge.deferredMs = 0;
      await manager.updateLibrary(selected, more: true);
      expect(bridge.calls, hasLength(1));
      expect(bridge.calls.single['command'], 'import');
      expect(bridge.calls.single['preview_token'], 'page-2');
      expect(manager.hasMore(selected), isFalse);

      bridge.deferPreview = true;
      bridge.deferredMs = 1000;
      await manager.updateLibrary(selected);
      expect(manager.waitingForSources, isTrue);
      expect(manager.libraryReport!.failures, isEmpty);
      expect(manager.error, isNull);
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      bridge.deferPreview = false;
      bridge.deferredMs = 0;
      await manager.updateLibrary(selected);
      expect(manager.waitingForSources, isFalse);
      expect(manager.hasUnfetched(selected), isFalse);

      bridge.deferredMs = 1000;
      await manager.updateLibrary({'plugin-good'});
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(manager.hasUnfetched({'plugin-good'}), isFalse);
      expect(manager.hasMore({'plugin-good'}), isTrue);
      bridge.calls.clear();
      bridge.deferredMs = 0;
      await manager.updateLibrary({'plugin-good'}, more: true);
      expect(bridge.calls, hasLength(1));
      expect(bridge.calls.single['command'], 'import');
      expect(bridge.calls.single['preview_token'], 'first');
      bridge.deferPreview = true;
      bridge.deferredMs = 1000;
      await manager.run(
        () => manager.request('preview', {
          'instance_id': 'good',
          'content_id': 'content',
        }),
      );
      expect(manager.error, isNull);
      expect(manager.rateLimitNotice, isNotNull);
    },
  );
  test('Wi-Fi pauses without consuming the cursor or reporting a broken source, then resumes at the requested quality', () async {
    final bridge = _SourceBridge();
    var network = 'wifi';
    var wifiOnly = true;
    final manager = SourceManager(
      bridge,
      downloadPolicy: DownloadPolicy(
        wifiOnly: () => wifiOnly,
        quality: () => 'spaceSaver',
        networkType: () async => network,
      ),
    )..instances = [_instance('good')];
    addTearDown(manager.dispose);
    const selected = {'plugin-good'};
    await manager.updateLibrary(selected);
    expect(bridge.calls.last['quality'], 'space_saver');
    bridge.calls.clear();
    network = 'other';
    await manager.updateLibrary(selected, more: true);
    expect(bridge.calls, isEmpty);
    expect(manager.waitingForWifi, isTrue);
    expect(manager.error, isNull);
    expect(manager.libraryReport!.failures, isEmpty);
    expect(manager.hasMore(selected), isTrue);
    wifiOnly = false;
    manager.downloadPreferencesChanged();
    await manager.updateLibrary(selected, more: true);
    expect(manager.waitingForWifi, isFalse);
    expect(bridge.calls.first['cursor'], 'page-2');
    expect(manager.hasMore(selected), isFalse);
  });
  test('home updates only selected enabled sources and keeps independent pagination through failures', () async {
    final bridge = _SourceBridge();
    var libraryChanges = 0;
    final manager = SourceManager(
      bridge,
      onLibraryChanged: () async {
        libraryChanges++;
      },
    );
    addTearDown(manager.dispose);
    manager.instances = [
      _instance('broken'),
      _instance('good'),
      _instance('off', enabled: false),
      _instance('unselected'),
    ];
    const selected = {'plugin-broken', 'plugin-good', 'plugin-off'};
    await manager.updateLibrary(selected);
    expect(manager.libraryReport!.imported, 2);
    expect(manager.libraryReport!.failures, hasLength(1));
    expect(manager.hasMore(selected), isTrue);
    expect(manager.hasUnfetched(selected), isFalse);
    expect(
      bridge.calls.any(
        (call) =>
            call['instance_id'] == 'off' || call['instance_id'] == 'unselected',
      ),
      isFalse,
    );
    expect(libraryChanges, greaterThan(0));
    bridge.calls.clear();
    await manager.updateLibrary(selected, more: true);
    expect(bridge.calls.first['cursor'], 'page-2');
    expect(bridge.calls.every((call) => call['instance_id'] == 'good'), isTrue);
    expect(manager.hasMore(selected), isFalse);
    bridge.calls.clear();
    await manager.updateLibrary({'plugin-good'});
    expect(bridge.calls.first['cursor'], isNull);
  });

  test(
    'a failed next page remains retryable without skipping its cursor',
    () async {
      final bridge = _SourceBridge();
      final manager = SourceManager(bridge)..instances = [_instance('good')];
      addTearDown(manager.dispose);
      const selected = {'plugin-good'};
      await manager.updateLibrary(selected);
      bridge.partial = true;
      await manager.updateLibrary(selected, more: true);
      expect(manager.hasMore(selected), isFalse);
      expect(manager.libraryReport!.failures, hasLength(1));
      bridge.partial = false;
      bridge.calls.clear();
      await manager.updateLibrary(selected, more: true, retry: true);
      expect(bridge.calls.first['cursor'], 'page-2');
      expect(manager.hasMore(selected), isFalse);
    },
  );

  test('a single dead image in a successful batch does not stall infinite pagination', () async {
    final bridge = _PartialSuccessBridge();
    final manager = SourceManager(bridge)..instances = [_instance('good')];
    addTearDown(manager.dispose);
    const selected = {'plugin-good'};
    await manager.updateLibrary(selected);
    expect(manager.libraryReport!.imported, 11);
    expect(manager.libraryReport!.failures, isEmpty);
    expect(manager.hasMore(selected), isTrue);
    bridge.calls.clear();
    await manager.updateLibrary(selected, more: true);
    expect(bridge.calls.first['cursor'], 'page-2');
    expect(bridge.calls.first['limit'], 12);
  });

  test(
    'feed browse uses preview quality while direct import keeps downloadPolicy original',
    () async {
      final bridge = _SourceBridge();
      final manager = SourceManager(
        bridge,
        downloadPolicy: DownloadPolicy(quality: () => 'original'),
      )..instances = [_instance('good')];
      addTearDown(manager.dispose);

      await manager.updateLibrary({'plugin-good'});
      final feedImport = bridge.calls.firstWhere(
        (call) => call['command'] == 'import',
      );
      expect(feedImport['quality'], 'preview');

      bridge.calls.clear();
      await manager.request('import', {
        'instance_id': 'good',
        'content_id': 'c1',
        'preview_token': 'tok',
      });
      final directImport = bridge.calls.single;
      expect(directImport['quality'], 'original');
    },
  );

  test(
    'updateLibrary and searchOnline stream large pages in 4-item micro-batches',
    () async {
      final bridge = _StreamingBatchBridge(itemCount: 10);
      var libraryChanges = 0;
      final manager = SourceManager(
        bridge,
        downloadPolicy: DownloadPolicy(quality: () => 'original'),
        onLibraryChanged: () async {
          libraryChanges += 1;
        },
      )..instances = [_instance('good')];
      addTearDown(manager.dispose);

      manager.setSearchablePlugins(['plugin-good']);

      await manager.updateLibrary({'plugin-good'});
      expect(libraryChanges, 3);

      final importCalls = bridge.calls
          .where((call) => call['command'] == 'import')
          .toList();
      expect(importCalls.length, 3);
      expect(
        importCalls.map((call) => (call['offset'], call['batch_size'])).toList(),
        [(0, 4), (4, 4), (8, 4)],
      );
      expect(
        importCalls.every((call) => call['quality'] == 'preview'),
        isTrue,
      );

      bridge.calls.clear();
      libraryChanges = 0;
      final searchResult = await manager.searchOnline('mountains');
      expect(searchResult.imported, 10);
      expect(libraryChanges, 3);
      final searchImports = bridge.calls
          .where((call) => call['command'] == 'import')
          .toList();
      expect(
        searchImports.map((call) => (call['offset'], call['batch_size'])).toList(),
        [(0, 4), (4, 4), (8, 4)],
      );
      expect(
        searchImports.every((call) => call['quality'] == 'preview'),
        isTrue,
      );
    },
  );

  test(
    'updatingSource switches to still-running slower source when fast source finishes concurrently',
    () async {
      final bridge = _SlowSourceBridge();
      final fastDone = Completer<void>();
      final manager = SourceManager(
        bridge,
        maxConcurrentSources: 2,
        onLibraryChanged: () async {
          if (!fastDone.isCompleted) fastDone.complete();
        },
      )..instances = [_instance('other'), _instance('good')];
      addTearDown(manager.dispose);

      final update = manager.updateLibrary({'plugin-other', 'plugin-good'});
      await Future.wait([bridge.started.future, fastDone.future]);
      await Future<void>.delayed(Duration.zero);

      expect(manager.busy, isTrue);
      expect(manager.isInstanceBusy('good'), isFalse);
      expect(manager.isInstanceBusy('other'), isTrue);
      expect(manager.updatingSource, 'other · Collection');

      bridge.resume.complete();
      await update;
      expect(manager.updatingSource, isNull);
    },
  );
}

class _StreamingBatchBridge implements CoreBridge {
  _StreamingBatchBridge({required this.itemCount});

  final int itemCount;
  @override
  bool get available => true;
  final calls = <Map<String, Object?>>[];

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    calls.add(arguments);
    switch (arguments['command']) {
      case 'preview':
        return {
          'items': [
            for (var i = 0; i < itemCount; i++) {'id': 'item-$i'},
          ],
          'preview_token': 'stream-page',
          'next_cursor': 'next-page',
        };
      case 'import':
        final offset = arguments['offset'] as int? ?? 0;
        final batchSize = arguments['batch_size'] as int? ?? itemCount;
        final end = (offset + batchSize).clamp(0, itemCount);
        final count = end - offset;
        return {
          'imported': count,
          'reused': 0,
          'skipped': 0,
          'failed': const <String>[],
          'assetIds': [for (var i = offset; i < end; i++) 'asset-$i'],
          'retryAfterMs': 0,
        };
    }
    throw StateError('Unexpected command ${arguments['command']}');
  }
}

class _PartialSuccessBridge implements CoreBridge {
  @override
  bool get available => true;
  final calls = <Map<String, Object?>>[];
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    calls.add(arguments);
    switch (arguments['command']) {
      case 'preview':
        final cursor = arguments['cursor'] as String?;
        return {
          'items': [
            {'id': '${cursor ?? "p1"}-1'},
          ],
          'preview_token': cursor ?? 'page-1',
          'next_cursor': cursor == null ? 'page-2' : 'page-3',
        };
      case 'import':
        return {
          'imported': 11,
          'reused': 0,
          'failed': ['dead-item: HTTP 404'],
          'retryAfterMs': 0,
        };
    }
    throw StateError('Unexpected command');
  }
}
