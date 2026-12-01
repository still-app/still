import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';
import 'package:still_desktop/widgets/plugin_ui_page.dart';

const _id = 'community.fields';
const _secretHint = 'Create a read-only token in your provider account.';

class _FieldsBridge implements CoreBridge {
  int revision = 0;
  final config = <String, Object?>{'amount': 3, 'extra': false};
  final secrets = <String>{'token'};
  @override
  bool get available => true;
  Map<String, Object?> get entry => {
    'descriptor': {
      'manifest': {'id': _id, 'name': 'Fields', 'version': '1.0.0'},
      'config_schema': {
        'fields': [
          {'key': 'amount', 'label': 'Amount', 'type': 'number', 'default': 3},
          {
            'key': 'token',
            'label': 'Token',
            'type': 'secret_reference',
            'description': _secretHint,
          },
          {
            'key': 'extra',
            'label': 'Extra',
            'type': 'toggle',
            'default': false,
          },
          {'key': 'credit', 'label': 'Credit', 'type': 'text'},
        ],
      },
      'ui': {
        'pages': [
          {
            'id': 'setup',
            'title': {'en': 'Setup'},
            'placement': 'settings',
            'body': {
              'type': 'column',
              'children': [
                {'type': 'field', 'key': 'amount'},
                {'type': 'field', 'key': 'token'},
                {'type': 'switch', 'key': 'extra'},
                {
                  'type': 'field',
                  'key': 'credit',
                  'visible_when': {
                    'type': 'equals',
                    'field': 'extra',
                    'value': true,
                  },
                  'required_when': {
                    'type': 'equals',
                    'field': 'extra',
                    'value': true,
                  },
                },
                {
                  'type': 'button',
                  'label': {'en': 'Save'},
                  'intent': {'type': 'save'},
                },
              ],
            },
          },
        ],
      },
    },
    'config': Map.of(config),
    'has_secrets': secrets.toList(),
    'revision': '$revision',
    'fingerprint': 'fields-fixture',
    'interactive': true,
    'enabled': false,
  };
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    expect(operation, 'plugin_ui');
    if (args['command'] == 'catalog')
      return {
        'plugins': [entry],
      };
    if (args['command'] == 'save') {
      expect(args['expected_revision'], '$revision');
      config
        ..clear()
        ..addAll((args['config'] as Map).cast<String, Object?>());
      for (final item in (args['secrets'] as Map).entries) {
        item.value == ''
            ? secrets.remove(item.key)
            : secrets.add(item.key as String);
      }
      revision++;
      return entry;
    }
    if (args['command'] == 'cancel') return {'cancelled': false};
    throw StateError('unexpected ${args['command']}');
  }
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Future<PluginUiService> _mount(
  WidgetTester tester,
  _FieldsBridge bridge,
) async {
  final service = PluginUiService(bridge);
  await service.load();
  addTearDown(service.dispose);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: PluginUiPage(
            service: service,
            pluginId: _id,
            pageId: 'setup',
            embedded: true,
            configuration: true,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return service;
}

void main() {
  testWidgets('numeric input keeps intermediate decimals and saves a number', (
    tester,
  ) async {
    final bridge = _FieldsBridge();
    final service = await _mount(tester, bridge);
    final amount = _field('Amount');
    await tester.enterText(amount, '1.');
    await tester.pump();
    expect(tester.widget<TextField>(amount).controller!.text, '1.');
    await tester.enterText(amount, '1.25');
    await tester.pump();
    expect(tester.widget<TextField>(amount).controller!.text, '1.25');
    expect(service.draft(_id)['amount'], 1.25);
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump();
    expect(bridge.config['amount'], isA<num>());
    expect(bridge.config['amount'], 1.25);
    expect(tester.takeException(), isNull);
  });

  testWidgets('clearing a number does not resurrect its default on rebuild', (
    tester,
  ) async {
    final service = await _mount(tester, _FieldsBridge());
    final amount = _field('Amount');
    await tester.enterText(amount, '');
    await tester.pump();
    expect(tester.widget<TextField>(amount).controller!.text, isEmpty);
    expect(service.draft(_id).containsKey('amount'), isTrue);
    expect(service.draft(_id)['amount'], isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'credential instructions remain alongside saved and pending status',
    (tester) async {
      final service = await _mount(tester, _FieldsBridge());
      final token = _field('Token');
      String helper() =>
          tester.widget<TextField>(token).decoration!.helperText!;
      expect(helper(), contains(_secretHint));
      expect(helper(), contains('Saved'));
      await tester.enterText(token, 'replacement');
      await tester.pump();
      expect(helper(), contains(_secretHint));
      expect(helper(), contains('save'));
      expect(service.draft(_id).values, isNot(contains('replacement')));
      await tester.ensureVisible(find.text('Remove saved credential'));
      await tester.tap(find.text('Remove saved credential'));
      await tester.pump();
      expect(helper(), contains(_secretHint));
      expect(helper(), contains('remove'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'conditional fields show required state and retain hidden drafts',
    (tester) async {
      final service = await _mount(tester, _FieldsBridge());
      expect(_field('Credit *'), findsNothing);
      service.updateField(_id, 'extra', true);
      await tester.pump();
      final credit = _field('Credit *');
      await tester.ensureVisible(credit);
      await tester.enterText(credit, 'A real credit');
      await tester.pump();
      service.updateField(_id, 'extra', false);
      await tester.pump();
      expect(credit, findsNothing);
      service.updateField(_id, 'extra', true);
      await tester.pump();
      expect(
        tester.widget<TextField>(credit).controller!.text,
        'A real credit',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
