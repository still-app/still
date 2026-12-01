import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/account_workspace/widget_sync.dart';
import 'package:still_desktop/features/widgets_workspace/controller.dart';
import 'package:still_desktop/models/source_plugin.dart';
import 'package:still_desktop/models/widget_plugin.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/desktop_widget_surface.dart';
import 'package:still_desktop/services/story_translation_service.dart';
import 'package:still_desktop/services/sync_coordinator.dart';
import 'package:still_desktop/services/sync_service.dart';

void main() {
  test(
    'remote replay uses the real widget mutation queue and survives reload',
    () async {
      final core = _WidgetCommitCore();
      final locale = ValueNotifier<Locale?>(null);
      final translation = StoryTranslationService(core);
      final workspace = WidgetsWorkspaceController(
        bridge: core,
        surface: _NoDesktopSurface(),
        locale: locale,
        selectedAsset: () => null,
        currentDesktopAsset: () => null,
        translation: translation,
        newId: () => '00000000-0000-4000-8000-000000000001',
      );
      addTearDown(locale.dispose);
      addTearDown(translation.dispose);
      addTearDown(workspace.dispose);
      await workspace.initialize();
      Future<void> apply(RemoteSyncChange change) => applyRemoteWidgetChange(
        change: change,
        lookupPlugin: workspace.pluginById,
        lookupInstance: (id) =>
            workspace.instances.where((item) => item.id == id).firstOrNull,
        applyInstance: workspace.applyRemoteInstance,
        setPluginEnabled: workspace.setPluginEnabled,
      );
      await apply(_change(portableWidgetPayload(_instance(), _plugin)));
      expect(core.commits, 1);
      await workspace.reload();
      final roundTrip = workspace.instances.single;
      expect(roundTrip.binding, 'current_wallpaper');
      expect(roundTrip.style.fontSize, 21);
      expect(roundTrip.placement.displayId, 'device-screen');
      expect(roundTrip.toJson()['text_sources'], _instance()['text_sources']);
      expect(roundTrip.config['api_key'], 'local-secret');
      core.rejectWrites = true;
      await expectLater(
        apply(_change(portableWidgetPayload(_instance(), _plugin))),
        throwsStateError,
      );
      expect(core.commits, 1);
    },
  );
  test(
    'portable snapshot includes all presentation and normalized text content',
    () {
      final original = _instance();
      final projected = portableWidgetPayload(original, _plugin);
      expect(projected['config'], {'refresh': 3600, 'show_author': true});
      expect(projected['binding'], 'current_wallpaper');
      expect(projected['style'], original['style']);
      expect(
        projected['placement'],
        {...original['placement'] as Map}..remove('display_id'),
      );
      expect(projected['text_sources'], original['text_sources']);
      final encoded = jsonEncode(projected);
      expect(encoded, isNot(contains('local-secret')));
      expect(encoded, isNot(contains('device-screen')));
      expect(encoded, isNot(contains('download_cache')));
      expect((original['config'] as Map)['api_key'], 'local-secret');
    },
  );

  test(
    'plugin master and instance enabled states are independent entities',
    () {
      final entities = buildWidgetSyncEntities(
        instances: [WidgetInstance.fromJson(_instance())],
        plugins: [_plugin],
      );
      expect(entities.first.type, 'widget_plugin');
      expect(entities.first.payload, {'enabled': false});
      expect(entities.last.type, 'widget_instance');
      expect(entities.last.payload['enabled'], true);
    },
  );

  test(
    'a newly installed default-off plugin does not publish a false intent',
    () {
      final plugin = WidgetPluginDescriptor.fromJson({
        'enabled': false,
        'descriptor': {
          'manifest': {
            'id': 'fresh.widget',
            'name': 'Fresh widget',
            'version': '1.0.0',
          },
          'widget': const <String, Object?>{},
        },
      });
      expect(
        buildWidgetSyncEntities(instances: const [], plugins: [plugin]),
        isEmpty,
      );
    },
  );

  test('remote commit retains local screen and secret while applying all portable settings', () async {
    final local = WidgetInstance.fromJson(
      _instance(),
    ).copyWith(placement: const WidgetPlacement(displayId: 'my-local-screen'));
    Map<String, Object?>? saved;
    await applyRemoteWidgetChange(
      change: _change(portableWidgetPayload(_instance(), _plugin)),
      lookupPlugin: (_) => _plugin,
      lookupInstance: (_) => local,
      applyInstance: ({required id, required deleted, payload}) async {
        expect(deleted, isFalse);
        expect(id, 'quote-one');
        saved = payload;
      },
      setPluginEnabled: (_, _) async =>
          fail('instance sync must not toggle plugin'),
    );
    expect((saved!['placement'] as Map)['display_id'], 'my-local-screen');
    expect((saved!['config'] as Map)['api_key'], 'local-secret');
    expect(saved!['text_sources'], _instance()['text_sources']);
    expect(saved!['surface'], 'both');
    expect(saved!['binding'], 'current_wallpaper');
    expect(saved, isNot(contains('schemaVersion')));
  });

  test(
    'new device imports content using primary fallback, not sender monitor',
    () async {
      await applyRemoteWidgetChange(
        change: _change(portableWidgetPayload(_instance(), _plugin)),
        lookupPlugin: (_) => _plugin,
        lookupInstance: (_) => null,
        applyInstance: ({required id, required deleted, payload}) async {
          expect((payload!['placement'] as Map)['display_id'], isNull);
          expect((payload['config'] as Map), isNot(contains('api_key')));
          expect(payload['text_sources'], isNotEmpty);
        },
        setPluginEnabled: (_, _) async {},
      );
    },
  );

  test('native persistence failures propagate and missing plugins remain retryable', () async {
    final change = _change(portableWidgetPayload(_instance(), _plugin));
    var writes = 0;
    Future<void> writer({
      required String id,
      required bool deleted,
      Map<String, Object?>? payload,
    }) async {
      writes++;
      throw StateError('native disk failure');
    }

    await expectLater(
      applyRemoteWidgetChange(
        change: change,
        lookupPlugin: (_) => null,
        lookupInstance: (_) => null,
        applyInstance: writer,
        setPluginEnabled: (_, _) async {},
      ),
      throwsA(isA<SyncDeferredChangeException>()),
    );
    expect(writes, 0);
    await expectLater(
      applyRemoteWidgetChange(
        change: RemoteSyncChange(
          sequence: 2,
          deviceId: 'other-device',
          clientChangeId: '00000000-0000-4000-8000-000000000002',
          entityType: 'widget_plugin',
          entityId: 'example.quote',
          operation: 'upsert',
          payload: const {'enabled': true},
          changedAt: DateTime.utc(2026),
          receivedAt: DateTime.utc(2026),
        ),
        lookupPlugin: (_) => null,
        lookupInstance: (_) => null,
        applyInstance: writer,
        setPluginEnabled: (_, _) async {},
      ),
      throwsA(isA<SyncDeferredChangeException>()),
    );
    await expectLater(
      applyRemoteWidgetChange(
        change: change,
        lookupPlugin: (_) => _plugin,
        lookupInstance: (_) => null,
        applyInstance: writer,
        setPluginEnabled: (_, _) async {},
      ),
      throwsStateError,
    );
    expect(writes, 1);
  });

  test('buildWidgetSyncEntities skips orphaned instances whose plugin is uninstalled', () {
    final entities = buildWidgetSyncEntities(
      instances: [WidgetInstance.fromJson(_instance())],
      plugins: const [],
    );
    expect(entities, isEmpty);
  });

  test('coordinator defers missing widget plugin changes durably and replays once installed', () async {
    final root = await Directory.systemTemp.createTemp('still-widget-sync-');
    addTearDown(() => root.delete(recursive: true));
    final paths = PortablePaths.discover(root: root.path);
    await paths.ensureLayout();
    final transport = _FakeWidgetSyncTransport([
      RemoteSyncChange(
        sequence: 1,
        deviceId: 'device-a',
        clientChangeId: '00000000-0000-4000-8000-000000000010',
        entityType: 'widget_plugin',
        entityId: 'example.quote',
        operation: 'upsert',
        payload: const {'enabled': true},
        changedAt: DateTime.utc(2026, 1, 2),
        receivedAt: DateTime.utc(2026, 1, 2),
      ),
      RemoteSyncChange(
        sequence: 2,
        deviceId: 'device-a',
        clientChangeId: '00000000-0000-4000-8000-000000000011',
        entityType: 'widget_instance',
        entityId: 'quote-one',
        operation: 'upsert',
        payload: portableWidgetPayload(_instance(), _plugin),
        changedAt: DateTime.utc(2026, 1, 2),
        receivedAt: DateTime.utc(2026, 1, 2),
      ),
    ]);
    var pluginInstalled = false;
    bool? enabledApplied;
    Map<String, Object?>? instanceApplied;
    Future<void> apply(RemoteSyncChange change) => applyRemoteWidgetChange(
      change: change,
      lookupPlugin: (id) =>
          pluginInstalled && id == _plugin.id ? _plugin : null,
      lookupInstance: (_) => null,
      applyInstance: ({required id, required deleted, payload}) async {
        instanceApplied = payload;
      },
      setPluginEnabled: (id, enabled) async {
        if (id == _plugin.id) enabledApplied = enabled;
      },
    );

    final first = PortableSyncCoordinator(paths: paths, transport: transport);
    final deferredRun = await first.synchronize(
      enabledEntityTypes: const {'widget_plugin', 'widget_instance'},
      readSnapshot: () async => const [],
      applyRemote: apply,
      persistRemote: () async {},
    );
    expect(deferredRun.deferred, 2);
    expect(enabledApplied, isNull);
    expect(instanceApplied, isNull);
    expect(await first.currentCursor(), 2);

    // Simulate restart after installing the missing widget plugin.
    pluginInstalled = true;
    final second = PortableSyncCoordinator(paths: paths, transport: transport);
    final replayRun = await second.synchronize(
      enabledEntityTypes: const {'widget_plugin', 'widget_instance'},
      readSnapshot: () async => const [],
      applyRemote: apply,
      persistRemote: () async {},
    );
    expect(replayRun.deferred, 0);
    expect(replayRun.pulled, 2);
    expect(enabledApplied, isTrue);
    expect(instanceApplied?['id'], 'quote-one');
  });

  test('protected URLs and file pointers fail explicitly rather than losing sources', () {
    for (final url in [
      'file:///C:/private/quotes.txt',
      'https://user:pass@example.invalid/rss',
      'https://example.invalid/rss?access_token=private',
    ]) {
      final instance = _instance();
      ((instance['text_sources'] as Map)['quote'] as List).first['url'] = url;
      expect(
        () => portableWidgetPayload(instance, _plugin),
        throwsFormatException,
      );
    }
    final local = _instance();
    (local['config'] as Map)['refresh'] = r'C:\private\quote.txt';
    expect(() => portableWidgetPayload(local, _plugin), throwsFormatException);
  });

  test(
    'three imported files of 100 entries each synchronize without truncation',
    () async {
      final original = _instance();
      final sources = [
        for (var file = 0; file < 3; file++)
          {
            'type': 'imported',
            'id': 'file-$file',
            'label': 'File $file',
            'entries': [
              for (var index = 0; index < 100; index++)
                {'text': 'Quote $file-$index'},
            ],
          },
      ];
      original['text_sources'] = {'quote': sources};
      final entity = buildWidgetSyncEntities(
        instances: [WidgetInstance.fromJson(original)],
        plugins: [_plugin],
      ).singleWhere((entity) => entity.type == 'widget_instance');
      Map<String, Object?>? persisted;
      await applyRemoteWidgetChange(
        change: _change(entity.payload),
        lookupPlugin: (_) => _plugin,
        lookupInstance: (_) => null,
        applyInstance: ({required id, required deleted, payload}) async {
          persisted = WidgetInstance.fromJson(payload!).toJson();
        },
        setPluginEnabled: (_, _) async {},
      );
      final restored = (persisted!['text_sources'] as Map)['quote'] as List;
      expect(restored, sources);
      expect(
        restored
            .map((source) => (source as Map)['entries'] as List)
            .fold<int>(0, (count, entries) => count + entries.length),
        300,
      );
    },
  );

  test('at most eight sources across all inputs are synchronized', () {
    final original = _instance();
    Map<String, Object?> source(int index) => {
      'type': 'imported',
      'id': 'file-$index',
      'label': 'File $index',
      'entries': [
        {'text': 'Quote $index'},
      ],
    };
    original['text_sources'] = {
      'first': [for (var i = 0; i < 4; i++) source(i)],
      'second': [for (var i = 4; i < 8; i++) source(i)],
    };
    expect(
      portableWidgetPayload(original, _plugin)['text_sources'],
      original['text_sources'],
    );
    ((original['text_sources'] as Map)['second'] as List).add(source(8));
    expect(
      () => portableWidgetPayload(original, _plugin),
      throwsFormatException,
    );
  });

  test('normalized imports are bounded and legacy missing sources remain compatible', () {
    final legacy = _instance()..remove('text_sources');
    expect(portableWidgetPayload(legacy, _plugin)['text_sources'], isEmpty);
    final oversized = _instance();
    ((oversized['text_sources'] as Map)['quote'] as List)[1]['entries'] = [
      {'text': 'x' * (512 * 1024)},
    ];
    expect(
      () => portableWidgetPayload(oversized, _plugin),
      throwsFormatException,
    );
    final tooMany = _instance();
    ((tooMany['text_sources'] as Map)['quote'] as List)[1]['entries'] =
        List.generate(257, (_) => {'text': 'quote'});
    expect(
      () => portableWidgetPayload(tooMany, _plugin),
      throwsFormatException,
    );
  });
}

const _plugin = WidgetPluginDescriptor(
  id: 'example.quote',
  name: 'Quote',
  version: '1.0.0',
  description: '',
  enabled: false,
  enabledConfigured: true,
  instanceCount: 1,
  defaultTitle: const {},
  supportedSurfaces: const ['both', 'desktop', 'in_app'],
  supportedBindings: const ['current_wallpaper'],
  updatePolicy: const WidgetUpdatePolicy(type: 'interval'),
  defaultSize: const WidgetSize(width: 400, height: 196),
  supportsManualRefresh: true,
  maxBlocks: 8,
  logoDataUrl: '',
  fields: const [
    PluginSetting(
      id: 'refresh',
      label: 'Refresh',
      type: PluginSettingType.number,
      required: false,
      width: PluginSettingWidth.full,
      defaultValue: 3600,
      choices: [],
    ),
    PluginSetting(
      id: 'show_author',
      label: 'Author',
      type: PluginSettingType.toggle,
      required: false,
      width: PluginSettingWidth.full,
      defaultValue: true,
      choices: [],
    ),
    PluginSetting(
      id: 'api_key',
      label: 'Key',
      type: PluginSettingType.secret,
      required: false,
      width: PluginSettingWidth.full,
      defaultValue: null,
      choices: [],
    ),
  ],
);

Map<String, Object?> _instance() => {
  'id': 'quote-one',
  'plugin_id': 'example.quote',
  'name': 'My quotes',
  'enabled': true,
  'binding': 'current_wallpaper',
  'surface': 'both',
  'config': {
    'refresh': 3600,
    'show_author': true,
    'api_key': 'local-secret',
    'unknown_credential': 'not-exported',
  },
  'style': const WidgetStyle(
    fontFamily: 'Georgia',
    fontSize: 21,
    alignment: 'center',
    glass: true,
    effects: {'fade': true},
  ).toJson(),
  'placement': const WidgetPlacement(
    displayId: 'device-screen',
    offsetX: 12,
    offsetY: 24,
    width: 420,
    height: 260,
    locked: true,
    clickThrough: true,
  ).toJson(),
  'text_sources': {
    'quote': [
      {
        'type': 'remote',
        'id': 'rss',
        'label': 'Public feed',
        'url': 'https://example.invalid/rss',
        'format': 'rss',
        'refresh_seconds': 900,
      },
      {
        'type': 'imported',
        'id': 'file-one',
        'label': 'My imported file',
        'entries': [
          {
            'text': 'Keep looking up.',
            'author': 'A real author',
            'source': 'A real book',
            'source_url': 'https://example.invalid/book',
          },
        ],
      },
    ],
  },
  'download_cache': r'C:\private\rss.cache',
};

RemoteSyncChange _change(Map<String, Object?> payload) => RemoteSyncChange(
  sequence: 1,
  deviceId: 'other-device',
  clientChangeId: '00000000-0000-4000-8000-000000000001',
  entityType: 'widget_instance',
  entityId: 'quote-one',
  operation: 'upsert',
  payload: payload,
  changedAt: DateTime.utc(2026),
  receivedAt: DateTime.utc(2026),
);

class _WidgetCommitCore implements CoreBridge {
  Map<String, Object?> instance = _instance();
  int commits = 0;
  bool rejectWrites = false;
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation != 'widgets') return null;
    switch (arguments['command']) {
      case 'list':
        return {
          'plugins': [
            {
              'enabled': false,
              'enabled_configured': true,
              'descriptor': {
                'manifest': {
                  'id': 'example.quote',
                  'name': 'Quote',
                  'version': '1.0.0',
                },
                'config_schema': {
                  'fields': [
                    {
                      'key': 'refresh',
                      'label': 'Refresh',
                      'type': 'number',
                      'default': 3600,
                    },
                    {
                      'key': 'show_author',
                      'label': 'Author',
                      'type': 'toggle',
                      'default': true,
                    },
                    {
                      'key': 'api_key',
                      'label': 'Key',
                      'type': 'secret_reference',
                    },
                  ],
                },
                'widget': {
                  'supported_bindings': ['current_wallpaper'],
                  'supported_surfaces': ['in_app', 'desktop'],
                },
              },
            },
          ],
        };
      case 'list_instances':
        return {
          'revision': 'r$commits',
          'instances': [instance],
        };
      case 'upsert_instance':
        if (rejectWrites) throw StateError('native write failure');
        expect(arguments['expected_revision'], 'r$commits');
        instance = jsonDecode(
          jsonEncode(arguments['instance']),
        ) as Map<String, Object?>;
        commits++;
        return {'revision': 'r$commits', 'instance': instance};
      default:
        throw StateError('Unexpected widget command ${arguments['command']}');
    }
  }
}

class _FakeWidgetSyncTransport implements SyncDataService {
  _FakeWidgetSyncTransport(this._remote);

  final List<RemoteSyncChange> _remote;

  @override
  bool get available => true;

  @override
  String get deviceId => 'device-b';

  @override
  Future<List<SyncDevice>> listDevices() async => const [];

  @override
  Future<void> revokeDevice(String id) async {}

  @override
  Future<SyncAccountSession?> restoreSession() async =>
      const SyncAccountSession(accountId: 'account', displayName: 'Account');

  @override
  Future<SyncAccountSession> signIn() async =>
      const SyncAccountSession(accountId: 'account', displayName: 'Account');

  @override
  Future<void> signOut() async {}

  @override
  Future<SyncPushResult> pushChanges(List<SyncChange> changes) async =>
      SyncPushResult(
        acceptedIds: changes.map((c) => c.clientChangeId).toSet(),
        cursor: _remote.length,
      );

  @override
  Future<SyncPullResult> pullChanges({
    required int cursor,
    int limit = 200,
  }) async {
    final slice = _remote.where((change) => change.sequence > cursor).toList();
    return SyncPullResult(
      changes: slice,
      cursor: slice.isEmpty ? cursor : slice.last.sequence,
      hasMore: false,
    );
  }
}

class _NoDesktopSurface implements DesktopWidgetSurface {
  @override
  Future<DesktopSurfaceCapabilities> capabilities() async =>
      const DesktopSurfaceCapabilities.unavailable();
  @override
  Future<void> clearAll() async {}
  @override
  Future<void> removeWidget(String id) async {}
  @override
  Future<void> syncWidgets(List<Map<String, Object?>> widgets) async {}
  @override
  void setHandlers({
    DesktopWidgetMoveHandler? onWidgetMoved,
    DesktopMonitorsChangedHandler? onMonitorsChanged,
  }) {}
}
