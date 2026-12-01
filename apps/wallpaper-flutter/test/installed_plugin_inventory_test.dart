import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/installed_plugin_inventory.dart';

Map<String, Object?> descriptor(String id, {bool utility = false}) => {
  'manifest': {
    'id': id,
    'name': id,
    'version': '1.0.0',
    'description': 'Real package description',
  },
  'logo_data_url':
      'data:image/png;base64,${base64Encode(File('../../plugins/image-fit/logo.png').readAsBytesSync())}',
  'capabilities': {'discover': !utility},
  'config_schema': {'version': 1, 'fields': <Object?>[]},
  'config_ui_schema': {'card': <Object?>[]},
  if (utility) 'ui': {'pages': <Object?>[]},
};
void main() {
  test('inventory owns a deeply immutable snapshot and derives sources without hiding other plugins', () {
    final inventory = InstalledPluginInventory();
    final source = descriptor('community.source');
    final utility = descriptor('community.utility', utility: true);
    inventory.adopt([source, utility], []);
    expect(inventory.sourcePlugins.single.id, 'community.source');
    expect(inventory.descriptors.length, 2);
    (source['manifest'] as Map)['name'] = 'mutated input';
    expect(
      (inventory.descriptor('community.source')!['manifest'] as Map)['name'],
      'community.source',
    );
    expect(
      () =>
          (inventory.descriptor('community.utility')!['manifest']
                  as Map)['name'] =
              'mutated snapshot',
      throwsUnsupportedError,
    );
    expect(inventory.error, isNull);
    inventory.clear('Offline');
    expect(inventory.descriptors, isEmpty);
    expect(inventory.error, 'Offline');
  });
  test('ambiguous duplicate identities are excluded while healthy plugins and discovery errors remain', () {
    final inventory = InstalledPluginInventory();
    inventory.adopt(
      [
        descriptor('community.same'),
        descriptor('community.same'),
        descriptor('community.valid', utility: true),
        'bad',
      ],
      [
        {'package': 'bad-package', 'error': 'invalid signature'},
      ],
    );
    expect(inventory.descriptor('community.same'), isNull);
    expect(
      inventory.descriptors.single['manifest'],
      containsPair('id', 'community.valid'),
    );
    expect(inventory.error, contains('Duplicate installed plugin identity'));
    expect(inventory.error, contains('invalid signature'));
  });
}
