import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/content_policy.dart';
import 'package:still_desktop/models/source_instance.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/widgets/content_policy_settings.dart';
import 'package:still_desktop/widgets/still_glass_switch.dart';

class _PolicyBridge implements CoreBridge {
  @override
  bool get available => true;
  String? active;
  final configs = <String, Map<String, Object?>>{};
  final calls = <Map<String, Object?>>[];
  Completer<Object?>? pending;
  Completer<void>? started;
  bool nativeUi = false;
  Map<String, Object?> descriptor(String id) => {
    if (nativeUi) 'ui': {'pages': <Object?>[]},
    'manifest': {
      'id': id,
      'name': 'Third party ordering',
      'description': 'Offline ordering',
      'version': '1.0',
    },
    'content_policy': {
      'scopes': ['gallery'],
      'controls': [
        {
          'type': 'source_instance_weights',
          'key': 'source_weights',
          'label': {'en': 'Frequency'},
          'minimum': 1,
          'maximum': 10,
          'default': 1,
        },
      ],
    },
  };
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation != 'content_policy')
      throw StateError('Unexpected operation $operation');
    calls.add(arguments);
    switch (arguments['command']) {
      case 'list':
        return {
          'active_plugin_id': active,
          'plugins': [
            for (final id in ['third.party.policy', 'other.policy'])
              {
                'descriptor': descriptor(id),
                'enabled': active == id,
                'config': configs[id] ?? <String, Object?>{},
              },
          ],
        };
      case 'configure':
        final id = arguments['plugin_id'] as String;
        if (arguments['config'] case final Map config)
          configs[id] = (jsonDecode(jsonEncode(config)) as Map)
              .cast<String, Object?>();
        if (arguments['enabled'] == true) active = id;
        if (arguments['enabled'] == false && active == id) active = null;
        return {'active_plugin_id': active};
      case 'order':
        started?.complete();
        started = null;
        if (pending case final Completer<Object?> completer) {
          pending = null;
          return completer.future;
        }
        final ids = (arguments['candidates'] as List)
            .cast<Map>()
            .map((item) => item['id'] as String)
            .toList()
            .reversed
            .take(arguments['limit'] as int)
            .toList();
        return {
          'ordered_ids': ids,
          'state': {'continued': true},
          'plugin_id': active,
        };
    }
    throw StateError('Unexpected command');
  }
}

void main() {
  test(
    'candidate payload keeps the legacy primary and all normalized memberships',
    () {
      const candidate = ContentPolicyCandidate(
        'shared',
        sourceInstanceId: 'first',
        sourceInstanceIds: ['second', 'first', ''],
      );
      expect(candidate.toJson(), {
        'id': 'shared',
        'source_instance_id': 'first',
        'source_instance_ids': ['first', 'second'],
      });
      expect(
        const ContentPolicyCandidate(
          'legacy',
          sourceInstanceId: 'a',
        ).memberships,
        ['a'],
      );
      expect(
        const ContentPolicyCandidate(
          'new',
          sourceInstanceIds: ['b'],
        ).toJson()['source_instance_id'],
        'b',
      );
    },
  );

  test('membership reassignment invalidates a pending order without moving visible pictures', () async {
    final bridge = _PolicyBridge()..active = 'third.party.policy';
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    controller.reconcileCandidates(const [
      ContentPolicyCandidate(
        'shared',
        sourceInstanceId: 'a',
        sourceInstanceIds: ['a', 'b'],
      ),
      ContentPolicyCandidate('other', sourceInstanceId: 'c'),
    ]);
    expect(await controller.appendCandidates(const [], limit: 1), ['other']);
    bridge.pending = Completer<Object?>();
    final result = bridge.pending!;
    bridge.started = Completer<void>();
    final started = bridge.started!;
    final loading = controller.appendCandidates(const [], limit: 1);
    await started.future;
    controller.reconcileCandidates(const [
      ContentPolicyCandidate(
        'shared',
        sourceInstanceId: 'a',
        sourceInstanceIds: ['a', 'new-folder'],
      ),
      ContentPolicyCandidate('other', sourceInstanceId: 'c'),
    ]);
    result.complete({
      'ordered_ids': ['shared'],
      'state': {'stale': true},
    });
    expect(await loading, isEmpty);
    expect(controller.visibleIds, ['other']);
    expect(await controller.appendCandidates(const [], limit: 1), ['shared']);
    final next = bridge.calls.last;
    expect(next['state'], isNull);
    expect((next['candidates'] as List).single['source_instance_ids'], [
      'a',
      'new-folder',
    ]);
    expect(controller.visibleIds, ['other', 'shared']);
  });

  const items = [
    ContentPolicyCandidate('a1', sourceInstanceId: 'instance-a'),
    ContentPolicyCandidate('b1', sourceInstanceId: 'instance-b'),
    ContentPolicyCandidate('a2', sourceInstanceId: 'instance-a'),
  ];
  testWidgets('native policy declarations replace legacy duplicate controls', (
    tester,
  ) async {
    final bridge = _PolicyBridge()..nativeUi = true;
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ContentPolicySettings(
            controller: controller,
            sources: const [],
          ),
        ),
      ),
    );
    expect(find.byType(StillGlassSwitchListTile), findsNothing);
    expect(find.text('Mixed home gallery'), findsNothing);
    expect(controller.declaredUiPluginIds, {
      'third.party.policy',
      'other.policy',
    });
  });
  test('native capability reload clears continuation but preserves displayed identities and saved weights on disable', () async {
    final bridge = _PolicyBridge()..active = 'third.party.policy';
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    expect(await controller.appendCandidates(items, limit: 1), ['a2']);
    bridge.configs['third.party.policy'] = {
      'source_weights': {'instance-a': 7},
    };
    await controller.load();
    expect(controller.visibleIds, ['a2']);
    await controller.appendCandidates(items, limit: 1);
    expect(bridge.calls.last['command'], 'order');
    expect(bridge.calls.last['state'], isNull);
    bridge.active = null;
    await controller.load();
    expect(controller.activePluginId, isNull);
    expect(controller.configFor('third.party.policy')['source_weights'], {
      'instance-a': 7,
    });
    expect(controller.visibleIds, ['a2', 'b1']);
  });
  testWidgets(
    'generic policy settings render a narrow panel and save weights only when dragging ends',
    (tester) async {
      final bridge = _PolicyBridge();
      final controller = ContentPolicyController(bridge);
      addTearDown(controller.dispose);
      await controller.load();
      await controller.configure('third.party.policy', enabled: true);
      const source = SourceInstance(
        id: 'instance-a',
        pluginId: 'source',
        name: 'A source with a long readable display name',
        enabled: true,
        useProxy: false,
        config: const {},
        contents: const [],
        configuredSecrets: const {},
        folders: const [],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SizedBox(
                width: 340,
                child: ContentPolicySettings(
                  controller: controller,
                  sources: [source],
                ),
              ),
            ),
          ),
        ),
      );
      final initial = bridge.calls
          .where((call) => call['command'] == 'configure')
          .length;
      final slider = find.byType(Slider).first;
      tester.widget<Slider>(slider).onChanged!(7);
      await tester.pump();
      expect(
        bridge.calls.where((call) => call['command'] == 'configure').length,
        initial,
      );
      tester.widget<Slider>(slider).onChangeEnd!(7);
      await tester.pumpAndSettle();
      expect(controller.configFor('third.party.policy')['source_weights'], {
        'instance-a': 7,
      }, reason: '${controller.error}; ${bridge.calls}');
      expect(
        bridge.calls.where((call) => call['command'] == 'configure').length,
        initial + 1,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  test('catalog reconciliation removes deleted visible and buffered IDs and rejects their pending results', () async {
    final bridge = _PolicyBridge()..active = 'third.party.policy';
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    controller.reconcileCandidates(items);
    expect(await controller.appendCandidates([], limit: 1), ['a2']);
    final response = Completer<Object?>();
    final started = Completer<void>();
    bridge.pending = response;
    bridge.started = started;
    final append = controller.appendCandidates([], limit: 1);
    await started.future;
    controller.reconcileCandidates([items[0]]);
    expect(controller.visibleIds, isEmpty);
    response.complete({
      'ordered_ids': ['b1'],
      'state': {'stale': true},
    });
    expect(await append, isEmpty);
    expect(await controller.appendCandidates(items), ['a1']);
    expect(controller.visibleIds, ['a1']);
    expect(controller.hasBuffered, false);
    controller.reconcileCandidates([
      items[0],
      const ContentPolicyCandidate('new', sourceInstanceId: 'instance-a'),
    ]);
    expect(controller.visibleIds, ['a1']);
    expect(await controller.appendCandidates([]), ['new']);
    expect(controller.visibleIds, ['a1', 'new']);
  });
  test('queued source weight edits use latest configuration and preserve other keys', () async {
    final bridge = _PolicyBridge();
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    await controller.configure(
      'third.party.policy',
      config: {
        'metadata': {'keep': true},
      },
    );
    await Future.wait([
      controller.setSourceWeight(
        'third.party.policy',
        'source_weights',
        'instance-a',
        4,
      ),
      controller.setSourceWeight(
        'third.party.policy',
        'source_weights',
        'instance-b',
        2,
      ),
    ]);
    expect(controller.configFor('third.party.policy'), {
      'metadata': {'keep': true},
      'source_weights': {'instance-a': 4, 'instance-b': 2},
    });
  });
  test('base appends deduplicate repeated input and policy delegates identities without fetching', () async {
    final bridge = _PolicyBridge();
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    expect(
      await controller.appendCandidates([
        items[0],
        items[0],
        items[1],
      ], limit: 1),
      ['a1'],
    );
    expect(await controller.appendCandidates(items, limit: 1), ['b1']);
    await controller.configure(
      'third.party.policy',
      enabled: true,
      config: {
        'source_weights': {'instance-a': 4},
        'future_metadata': {'kept': true},
      },
    );
    expect(await controller.appendCandidates(items), ['a2']);
    expect(controller.visibleIds, ['a1', 'b1', 'a2']);
    expect(await controller.appendCandidates(items), isEmpty);
    final order = bridge.calls.singleWhere(
      (call) => call['command'] == 'order',
    );
    expect((order['candidates'] as List).single, {
      'id': 'a2',
      'source_instance_id': 'instance-a',
      'source_instance_ids': ['instance-a'],
    });
    expect(controller.configFor('third.party.policy')['future_metadata'], {
      'kept': true,
    });
  });
  test('disable and re-enable preserve configuration and existing order; only future pictures change', () async {
    final bridge = _PolicyBridge();
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    await controller.configure(
      'third.party.policy',
      enabled: true,
      config: {
        'source_weights': {'instance-a': 4, 'instance-b': 1},
      },
    );
    expect(await controller.appendCandidates(items, limit: 1), ['a2']);
    await controller.configure('third.party.policy', enabled: false);
    expect(await controller.appendCandidates(items), ['a1', 'b1']);
    expect(controller.visibleIds, ['a2', 'a1', 'b1']);
    expect(controller.configFor('third.party.policy')['source_weights'], {
      'instance-a': 4,
      'instance-b': 1,
    });
    await controller.configure('third.party.policy', enabled: true);
    expect(controller.visibleIds, ['a2', 'a1', 'b1']);
    expect(await controller.appendCandidates(items), isEmpty);
  });
  test('configuration intent invalidates a delayed old policy response without dropping its buffer', () async {
    final bridge = _PolicyBridge()..active = 'third.party.policy';
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    final response = Completer<Object?>();
    final started = Completer<void>();
    bridge.pending = response;
    bridge.started = started;
    final append = controller.appendCandidates(items, limit: 1);
    await started.future;
    final disable = controller.configure('third.party.policy', enabled: false);
    response.complete({
      'ordered_ids': ['a2'],
      'state': {'old': true},
    });
    expect(await append, isEmpty);
    await disable;
    expect(controller.visibleIds, isEmpty);
    expect(await controller.appendCandidates(items, limit: 1), ['a1']);
  });
  test('a stale policy failure cannot leak into a reset gallery', () async {
    final bridge = _PolicyBridge()..active = 'third.party.policy';
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    final response = Completer<Object?>();
    final started = Completer<void>();
    bridge.pending = response;
    bridge.started = started;
    final old = controller.appendCandidates(items);
    await started.future;
    controller.resetFeed();
    response.completeError(StateError('old policy failure'));
    expect(await old, isEmpty);
    expect(controller.error, isNull);
    expect(controller.visibleIds, isEmpty);
  });
  test('reset and maintenance reject late appends and safely resume', () async {
    final bridge = _PolicyBridge()..active = 'third.party.policy';
    final controller = ContentPolicyController(bridge);
    addTearDown(controller.dispose);
    await controller.load();
    final response = Completer<Object?>();
    final started = Completer<void>();
    bridge.pending = response;
    bridge.started = started;
    final append = controller.appendCandidates(items, limit: 1);
    await started.future;
    final suspended = controller.suspend();
    response.complete({
      'ordered_ids': ['a2'],
      'state': null,
    });
    expect(await append, isEmpty);
    await suspended;
    await expectLater(
      controller.configure('third.party.policy', enabled: false),
      throwsStateError,
    );
    expect(await controller.appendCandidates(items), isEmpty);
    controller.resetFeed();
    controller.resume();
    expect(
      await controller.appendCandidates([const ContentPolicyCandidate('new')]),
      ['new'],
    );
    expect(controller.visibleIds, ['new']);
  });
}
