import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/core_bridge.dart';

import 'wallpaper_transaction_fixture.dart';

const testPluginLogo =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAEW0lEQVR4nO2bz08cZRzGP993Z6HUxVqN8mNpCl2wxphWEMuPBbRYwUQjSmyN9FBP9dqDNzmpp8Z/wKtJGw9UuwdNmhgaaHeB0Kg3hC4BA7tFDDYFmloK83pgFwssC9qdebfA57bvzLzf5332eWfeycwImyOBooYqlG4T7EaNFAm6BOSJLRzrIvouyAToKYRebB2Kxvt/3uwoSbet3B88CfoL4PnMCXUPDcMCndFY5NLyz/WkNKD8QH0Am4vAMScFuki/Z9HqGP6jd2zthnUGHCpuaFBiXwKec0Wae8xoODUai3Q/3LjKgIA/eFzQVwCvq9LcYwHRLdHJvp5kw4oBhwuaypasxQHgWSPS3GNGi64dneyLAqhEoyxZi9+y/QcP8Ixo+YbEn68AAsXBU2yfE95WqKsoqW+HZQNERH9uWJDraM2XAHLoQLBa2XrQtCAjaF2lxNZtpnUYQ0mbEnSDaR3G0DQqEL9pHabQ4FdAkWkhppCEAT7TQgziU5vvs73ZNcC0ANPseAOsTHTyyfGfMtHNf+brqyceuY8dn4Adb0BGpkAmyfdN0VRznoP+PgAm4jVcHzzH7TuljtTLKgPyfVOcfu8D9uTOrrQFDnbjL7zBhctdzM0XZrxmVk2BpprzqwafZE/uLI3HvnKkZlYZkIx9KkpLIo7UzCoD0qFTPtZ4dLLKgIl4zYbbfo8FHamZVQZcHzzH3/efXNd+7/4+rg186kjNrDLg9p1SLlzuYmSshYUHPhYe+BgZa+Xi913M3S1wpGZWXQYB5uYL+bHbmTN+KlxPwEuvW1S/nT2+u6qk7GUPr75jIYkHcjd+WHSzfEpcS0BRQNHU4V0Z/JHm9EmobLUIVHkc1+VKAvYXKJo/9uJZM54jzcvl1yahstWissVi4Z5metxm7i+HFgG4kIC9+4Q3z3rJ3Zv6ZZS1SUgOHiAnT2jq8KIcDIKjCcjJE1rPevE9le5NnGUTlhIhSA4+SUGZ4ugJi1+uOHO+cMwAjweaz3jZX7i1kK0d+MMcfcMiNmwzPW5nSt4KzkwBgeCHXoorMtO98sBrp73k5KVP0v/qO+M9AjXvWpS/ktmJm/+0UNee+cA6MgUGQosMhMxf47dCVt0LmGDXANMCTLPjDZByf71z68zHgB2fgF0DTAswza4BwJxpEcYQZhVwy7QOY2jiCoiZ1mGQuEL0NdMqjKGlR2HrkGkdplAiIQEk4K8fEjhsWpDLDEVjkRcVoAU6TatxGy36M/j3myEp99dHgFpzktxEwtFYuBHQyYWQtpbsj4A/DapyixmUPkPiQ8qVleBvU/3jiD4JLJhS5gILypb3oxOR0WTDqqVwdLKvR2u7GZh2XZrzzGjkrZFb4VWX/XX3AqPx/rBn0aoFNn5h57FDwtaSXT0aC19dtyXdURUl9e2Jr6tecE6cowyJSOfNyfB3G+2wpScN5cV1lShpQ9MIFAMlZN+HFvPAJBBH0ytC6GYs8utmB/0DZwMat2RlJ0sAAAAASUVORK5CYII=';

Map<String, Object?> testPluginDescriptor(String id, String name) {
  final wallhaven = name == 'Wallhaven';
  final fields = wallhaven
      ? <Map<String, Object?>>[
          {
            'key': 'query',
            'label': '搜索内容',
            'description': null,
            'required': true,
            'sensitive': false,
            'type': 'text',
            'default': 'landscape',
          },
          {
            'key': 'sorting',
            'label': '排序',
            'description': null,
            'required': true,
            'sensitive': false,
            'type': 'select',
            'options': [
              {'value': 'toplist', 'label': '热门'},
              {'value': 'date_added', 'label': '最新'},
            ],
          },
          {
            'key': 'purity',
            'label': '纯净度',
            'description': null,
            'required': true,
            'sensitive': false,
            'type': 'select',
            'options': [
              {'value': '100', 'label': '安全'},
              {'value': '110', 'label': '安全与敏感'},
            ],
          },
        ]
      : const <Map<String, Object?>>[];
  return {
    'manifest': {
      'id': id,
      'name': name,
      'version': '1.0.0',
      'description': '$name source',
    },
    'config_schema': {'version': 1, 'fields': fields},
    'config_ui_schema': {
      'card': [
        for (final field in fields)
          {'field_key': field['key'], 'width': 'full'},
      ],
    },
    'logo_data_url': testPluginLogo,
  };
}

final testPluginDescriptors = [
  testPluginDescriptor('org.wallpaper.source.wallhaven', 'Wallhaven'),
  testPluginDescriptor('org.wallpaper.source.unsplash', 'Unsplash'),
  testPluginDescriptor('org.wallpaper.source.reddit', 'Reddit'),
  testPluginDescriptor('org.wallpaper.source.artstation', 'ArtStation'),
  testPluginDescriptor('org.wallpaper.source.mediarss', 'MediaRSS'),
  testPluginDescriptor('org.wallpaper.source.bing', 'Bing'),
  testPluginDescriptor('org.wallpaper.source.nasa-apod', 'NASA APOD'),
  testPluginDescriptor(
    'org.wallpaper.source.google-earth-view',
    'Google Earth View',
  ),
];

class MemoryCoreBridge implements CoreBridge {
  MemoryCoreBridge({this.pluginIssues = const []});

  final List<Map<String, String>> pluginIssues;
  final List<String> sourceCommands = [];
  final Map<String, Object?> settings = {};
  final List<Map<String, Object?>> imageRenders = [];
  final Map<String, Map<String, Object?>> rules = {};
  final Map<String, Map<String, Object?>> instances = {};
  final Set<String> hiddenAssetIds = {};
  Map<String, Object?>? automationConfig;
  int automationRevision = 0;
  List<Map<String, Object?>> nextActions = [];
  final List<Map<String, Object?>> executionResults = [];
  late final transactionFixture = WallpaperTransactionFixture(
    recordedResults: executionResults,
    beforeCommit: () {
      if (failExecutionResults)
        throw StateError('history_database_unavailable');
    },
  );
  Map<String, Map<String, Object?>> get wallpaperTransactions =>
      transactionFixture.records;
  bool failExecutionResults = false;
  bool deferredPreviewImage = false;
  int previewImageAttempts = 0;

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    switch (operation) {
      case 'library_metadata':
        if (arguments['command'] == 'list') return <Object?>[];
        throw StateError('This fixture does not edit image metadata');
      case 'plugin_ui':
        if (arguments['command'] == 'catalog') return {'plugins': <Object?>[]};
        throw StateError('No native UI plugin is installed in this fixture');
      case 'story_translation':
        if (arguments['command'] == 'cancel') return null;
        return {'plugins': <Object?>[], 'active_plugin_id': null};
      case 'content_policy':
        return {'plugins': <Object?>[], 'active_plugin_id': null};
      case 'get_automation':
        final legacy = (arguments['legacy'] as Map?) ?? const {};
        const defaultId = '00000000-0000-4000-8000-000000000001';
        automationConfig ??= {
          'schemaVersion': 1,
          'enabled':
              legacy['enabled'] == true ||
              rules.values.any((rule) => rule['enabled'] == true),
          'defaultPolicyId': defaultId,
          'rules': [
            {
              'id': defaultId,
              'name': 'Default rotation',
              'enabled':
                  legacy['enabled'] == true ||
                  !rules.values.any((rule) => rule['enabled'] == true),
              'priority': -2147483648,
              'target_display_ids': <String>[],
              'triggers': [
                {
                  'type': 'interval_seconds',
                  'value': legacy['intervalSeconds'] ?? 30,
                },
              ],
              'sources': [
                {
                  'type': legacy['favoritesOnly'] == true
                      ? 'favorites'
                      : 'local_library',
                },
              ],
              'selection_mode': legacy['shuffle'] == false
                  ? 'sequential'
                  : 'random',
              'avoid_recent_count': 1,
              'placement': 'fill',
              'adaptation': {'type': 'display_default'},
              'updated_at': DateTime.utc(2026).toIso8601String(),
            },
            ...rules.values,
          ],
        };
        return {'config': automationConfig, 'revision': '$automationRevision'};
      case 'save_automation':
        if (arguments['expected_revision'] != '$automationRevision') {
          throw const CoreBridgeRequestException(
            'automation_revision_conflict',
          );
        }
        automationConfig = (arguments['config']! as Map)
            .cast<String, Object?>();
        automationRevision++;
        rules.clear();
        for (final value in automationConfig!['rules']! as List) {
          final rule = (value as Map).cast<String, Object?>();
          if (rule['id'] != automationConfig!['defaultPolicyId'])
            rules[rule['id']! as String] = rule;
        }
        return {'config': automationConfig, 'revision': '$automationRevision'};
      case 'preview_automation':
        return {
          'actions': <Object?>[],
          'nextCheckSeconds': 3600,
          'decisions': <Object?>[],
        };
      case 'wallpaper_transactions':
        return transactionFixture.handle(arguments);
      case 'get_setting':
        return settings[arguments['key']];
      case 'set_setting':
        settings[arguments['key']! as String] = arguments['value'];
        return null;
      case 'render_image':
        imageRenders.add(arguments);
        return {
          'path': File('test/fixtures/images/iceland-coast.png').absolute.path,
        };
      case 'list_source_plugins':
        return {'plugins': testPluginDescriptors, 'issues': pluginIssues};
      case 'import_favorites':
        return <Object?>[];
      case 'set_asset_hidden':
        final id = arguments['asset_id']! as String;
        if (arguments['hidden'] == true) {
          hiddenAssetIds.add(id);
        } else {
          hiddenAssetIds.remove(id);
        }
        return true;
      case 'clear_hidden_assets':
        final count = hiddenAssetIds.length;
        hiddenAssetIds.clear();
        return count;
      case 'import_hidden_assets':
        for (final id in (arguments['asset_ids'] as List? ?? const [])) {
          if (id is String) hiddenAssetIds.add(id);
        }
        return hiddenAssetIds.toList();
      case 'backfill_palettes':
        return {'processed': 0, 'updated': 0, 'remaining': 0};
      case 'snapshot':
        return {
          'assets': <Object?>[],
          'favorites': <Object?>[],
          'hiddenAssetIds': hiddenAssetIds.toList(),
        };
      case 'sources':
        sourceCommands.add(arguments['command']! as String);
        switch (arguments['command']) {
          case 'list_instances':
            return instances.values.toList();
          case 'create_instance':
            final id = 'source-${instances.length}';
            instances[id] = {
              'instance': {
                'id': id,
                'plugin_id': arguments['plugin_id'],
                'name': arguments['name'],
                'enabled': true,
                'use_proxy': false,
                'config': <String, Object?>{},
              },
              'contents': <Object?>[
                {
                  'id': 'content-$id',
                  'name': '内容 1',
                  'enabled': true,
                  'config': <String, Object?>{},
                },
              ],
              'configuredSecrets': <String>[],
              'folders': <Object?>[],
            };
            return id;
          case 'preview':
          case 'diagnostic_preview':
            return {
              'items': <Object?>[
                if (deferredPreviewImage)
                  {'id': 'test-image', 'title': 'Preview image'},
              ],
              'preview_token': 'test-preview',
              'next_cursor': null,
            };
          case 'preview_image':
          case 'diagnostic_preview_image':
            if (++previewImageAttempts == 1) {
              throw const CoreBridgeRequestException('source_deferred:1000');
            }
            return {
              'path': File('test/fixtures/images/iceland-coast.png')
                  .absolute
                  .path,
            };
          case 'import':
            return {'imported': 0, 'reused': 0, 'failed': <String>[]};
          case 'save_instance':
            final data = instances[arguments['id']]!;
            data['instance'] = {...(data['instance']! as Map), ...arguments}
              ..remove('command');
            return null;
          case 'remove_instance':
            instances.remove(arguments['id']);
            return null;
          default:
            throw StateError('Unsupported source command: $arguments');
        }
      case 'list_rules':
        return rules.values.toList(growable: false);
      case 'scan_path':
        return {'discovered': 0, 'assetIds': <String>[]};
      case 'set_favorite_by_path':
        return '00000000-0000-4000-8000-000000000000';
      case 'upsert_rule':
        final rule = (arguments['rule']! as Map).cast<String, Object?>();
        rules[rule['id']! as String] = rule;
        return null;
      case 'remove_rule':
        return rules.remove(arguments['rule_id']) != null;
      case 'plan_rules':
        final actions = nextActions;
        nextActions = [];
        return {'actions': actions, 'nextCheckSeconds': 3600};
      case 'checkpoint':
        return null;
      default:
        throw StateError('Unsupported test core operation: $operation');
    }
  }
}
