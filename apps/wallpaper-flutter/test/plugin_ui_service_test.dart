import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';

Map<String, Object?> uiEntry({
  bool interactive = true,
  bool enabled = false,
  int revision = 0,
  Map<String, Object?> config = const {},
  String pluginId = 'community.utility',
  int regionOrder = 100,
}) {
  final body = {
    'type': 'column',
    'children': [
      {'type': 'switch', 'key': 'extra'},
      {'type': 'field', 'key': 'note'},
      {
        'type': 'field',
        'key': 'credit',
        'visible_when': {'type': 'equals', 'field': 'extra', 'value': true},
        'required_when': {'type': 'equals', 'field': 'extra', 'value': true},
      },
      {
        'type': 'button',
        'label': {'en': 'Run'},
        'intent': {'type': 'invoke', 'action_id': 'make'},
      },
    ],
  };
  return {
    'descriptor': {
      'manifest': {
        'id': pluginId,
        'name': 'Community utility',
        'version': '1.0.0',
      },
      'ui': {
        'pages': [
          for (final placement in ['settings', 'navigation', 'tab'])
            {
              'id': placement,
              'title': {'en': 'Utility'},
              'placement': placement,
              'body': body,
            },
          {
            'id': 'history',
            'title': {'en': 'Note'},
            'placement': 'region',
            'region': 'history',
            'order': regionOrder,
            'body': body,
          },
        ],
        'actions': [
          {
            'id': 'make',
            'label': {'en': 'Run'},
          },
        ],
      },
      'config_schema': {
        'fields': [
          {
            'key': 'extra',
            'label': 'Extra',
            'type': 'toggle',
            'default': false,
          },
          {'key': 'note', 'label': 'Note', 'type': 'text', 'required': true},
          {'key': 'credit', 'label': 'Credit', 'type': 'text'},
        ],
      },
    },
    'interactive': interactive,
    'enabled': enabled,
    'revision': '$revision',
    'fingerprint': 'fixture-module',
    'config': config,
    'has_secrets': [],
  };
}

class UiBridge implements CoreBridge {
  int revision = 0;
  bool enabled = false, interactive = true, holdAction = false;
  Map<String, Object?> config = {'extra': false, 'note': 'saved'};
  Completer<Object?>? action;
  final calls = <String>[];
  List<Map<String, Object?>>? catalog;
  @override
  bool get available => true;
  Map<String, Object?> get state => uiEntry(
    interactive: interactive,
    enabled: enabled,
    revision: revision,
    config: Map.of(config),
  );
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    expect(operation, 'plugin_ui');
    final command = args['command']! as String;
    calls.add(command);
    if (command == 'catalog')
      return {
        'plugins': catalog ?? [state],
        'issues': <Object?>[],
      };
    if (command == 'cancel') return {'cancelled': false};
    if (args['expected_revision'] != '$revision')
      throw StateError('Plugin configuration changed; reload before saving');
    if (command == 'save') {
      config = (args['config'] as Map).cast<String, Object?>();
      revision++;
      return state;
    }
    if (command == 'set_enabled') {
      enabled = args['enabled'] as bool;
      revision++;
      return state;
    }
    if (command == 'invoke') {
      if (holdAction) {
        action = Completer<Object?>();
        return action!.future;
      }
      revision++;
      return {...state, 'message': 'Done'};
    }
    if (command == 'validate') return {'message': 'Ready'};
    throw StateError('unexpected command');
  }
}

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(done(), true);
}

void main() {
  test(
    'named host regions have stable ordering and follow the real master state',
    () async {
      final bridge = UiBridge()
        ..catalog = [
          uiEntry(pluginId: 'z.utility', enabled: true, regionOrder: 10),
          uiEntry(pluginId: 'b.utility', enabled: true, regionOrder: 5),
          uiEntry(pluginId: 'a.utility', enabled: true, regionOrder: 10),
          uiEntry(pluginId: 'off.utility'),
          uiEntry(
            pluginId: 'unbound.utility',
            enabled: true,
            interactive: false,
          ),
        ];
      final service = PluginUiService(bridge);
      addTearDown(service.dispose);
      await service.load();
      expect(service.regionEntries('history').map((route) => route.pluginId), [
        'b.utility',
        'a.utility',
        'z.utility',
      ]);
      bridge.catalog = bridge.catalog!.reversed.toList();
      await service.load();
      expect(service.regionEntries('history').map((route) => route.pluginId), [
        'b.utility',
        'a.utility',
        'z.utility',
      ]);
      expect(service.regionEntries('displays'), isEmpty);
    },
  );
  test('closing one contributed view keeps an action alive until the last view closes', () async {
    final bridge = UiBridge()
      ..enabled = true
      ..holdAction = true;
    final service = PluginUiService(bridge);
    addTearDown(service.dispose);
    await service.load();
    final page = service.openPage('community.utility', 'navigation');
    final region = service.openPage(
      'community.utility',
      'history',
      embedded: true,
    );
    final action = service.invoke('community.utility', 'make');
    await until(() => bridge.action != null);
    page.close();
    page.close(); // A duplicate dispose cannot release the other view's lease.
    await Future<void>.delayed(Duration.zero);
    expect(bridge.calls, isNot(contains('cancel')));
    region.close();
    await until(() => bridge.calls.contains('cancel'));
    bridge.action!.complete({...bridge.state, 'message': 'late'});
    await action;
    expect(service.messages['community.utility'], isNull);
  });
  test('settings are available before enabling while navigation and tab share the master lifecycle', () async {
    final bridge = UiBridge();
    final service = PluginUiService(bridge);
    addTearDown(service.dispose);
    await service.load();
    expect(service.settingsEntries.single.pluginId, 'community.utility');
    expect(service.navigationEntries, isEmpty);
    expect(service.tabEntries, isEmpty);
    service.updateField('community.utility', 'note', 'My note');
    await service.setEnabled('community.utility', true);
    expect(
      service.navigationEntries.single.key,
      'plugin:community.utility:navigation',
    );
    expect(service.tabEntries.length, 1);
    service.openPage('community.utility', 'navigation');
    await service.setEnabled('community.utility', false);
    expect(service.activeRouteKey, isNull);
    expect(service.navigationEntries, isEmpty);
    expect(service.entry('community.utility')!.config['note'], 'My note');
    expect(service.settingsEntries.length, 1);
  });
  test('conditional field changes cancel the prior action and a late completed response cannot replace the new draft', () async {
    final bridge = UiBridge()
      ..enabled = true
      ..holdAction = true;
    final service = PluginUiService(bridge);
    addTearDown(service.dispose);
    await service.load();
    final action = service.invoke('community.utility', 'make');
    await until(() => bridge.action != null);
    service.updateField('community.utility', 'extra', true);
    service.updateField('community.utility', 'note', 'new draft');
    await until(() => bridge.calls.contains('cancel'));
    bridge.revision++;
    bridge.config = {'extra': false, 'note': 'old action'};
    bridge.action!.complete({...bridge.state, 'message': 'stale result'});
    await action;
    expect(service.draft('community.utility')['note'], 'new draft');
    expect(service.messages['community.utility'], isNull);
  });
  test('external revisions require an explicit reload and cannot silently rebase a dirty form', () async {
    final bridge = UiBridge();
    final service = PluginUiService(bridge);
    addTearDown(service.dispose);
    await service.load();
    service.updateField('community.utility', 'note', 'unsaved');
    bridge.revision++;
    bridge.config = {'extra': false, 'note': 'external'};
    await service.load();
    expect(service.hasConflict('community.utility'), true);
    await expectLater(service.save('community.utility'), throwsStateError);
    expect(bridge.config['note'], 'external');
    await service.reload('community.utility');
    expect(service.hasConflict('community.utility'), false);
    expect(service.draft('community.utility')['note'], 'external');
  });
  test('unbound addon and a paused or disposed service cannot create an alternate enable/configuration path', () async {
    final bridge = UiBridge()..interactive = false;
    final service = PluginUiService(bridge);
    await service.load();
    service.updateField('community.utility', 'note', 'not allowed');
    expect(service.draft('community.utility')['note'], 'saved');
    await expectLater(service.save('community.utility'), throwsStateError);
    await service.suspend();
    await expectLater(
      service.setEnabled('community.utility', true),
      throwsStateError,
    );
    service.dispose();
    service.resume();
    expect(bridge.calls.where((v) => v == 'set_enabled'), isEmpty);
  });
}
