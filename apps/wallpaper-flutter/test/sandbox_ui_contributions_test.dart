import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/plugin_ui.dart';
import 'package:still_desktop/plugins/plugin_contributions.dart';
import 'package:still_desktop/plugins/sandbox_ui_contributions.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';
import 'package:still_desktop/widgets/plugin_ui_page.dart';

import 'plugin_ui_service_test.dart' as fixture;

class CompiledProvider extends ChangeNotifier
    implements PluginContributionProvider {
  CompiledProvider(this.ownerId, {required this.order});
  @override
  final String ownerId;
  final int order;
  @override
  Iterable<PluginPageContribution> get pages => [
    PluginPageContribution(
      route: PluginUiRoute(
        pluginId: ownerId,
        pageId: 'workspace',
        title: const {'en': 'Workspace'},
        icon: 'image',
        placement: 'navigation',
      ),
      order: order,
      body: (_) => const Text('Compiled workspace'),
    ),
  ];
}

void main() {
  test('real master state publishes settings before activation and all surfaces after', () async {
    final bridge = fixture.UiBridge();
    final service = PluginUiService(bridge);
    final registry = PluginContributions();
    final adapter = SandboxUiContributions(
      service: service,
      contributions: registry,
    );
    addTearDown(() {
      adapter.dispose();
      registry.dispose();
      service.dispose();
    });
    await service.load();
    expect(registry.pages.map((page) => page.route.key), [
      'plugin:community.utility:settings',
    ]);
    expect(registry.destinations, isEmpty);
    expect(registry.region('history'), isEmpty);
    await service.setEnabled('community.utility', true);
    expect(registry.pages.length, 4);
    expect(registry.destinations.single.route.pageId, 'navigation');
    expect(
      registry.page('plugin:community.utility:tab')!.route.placement,
      'tab',
    );
    expect(registry.region('history').single.route.label('en'), 'Note');
    expect(registry.region('history').single.order, 100);
    await service.setEnabled('community.utility', false);
    expect(registry.pages.single.route.placement, 'settings');
    expect(registry.region('history'), isEmpty);
  });

  test(
    'compiled and sandbox providers use the same order and stable identities',
    () async {
      final bridge = fixture.UiBridge()
        ..catalog = [
          fixture.uiEntry(
            pluginId: 'z.extension',
            enabled: true,
            regionOrder: 10,
          ),
          fixture.uiEntry(
            pluginId: 'a.extension',
            enabled: true,
            regionOrder: 10,
          ),
          fixture.uiEntry(
            pluginId: 'unavailable.extension',
            enabled: true,
            interactive: false,
          ),
        ];
      final service = PluginUiService(bridge);
      final registry = PluginContributions();
      final compiled = CompiledProvider('m.workspace', order: 5);
      registry.attach(compiled);
      final adapter = SandboxUiContributions(
        service: service,
        contributions: registry,
      );
      addTearDown(() {
        adapter.dispose();
        registry.dispose();
        compiled.dispose();
        service.dispose();
      });
      await service.load();
      expect(registry.destinations.map((page) => page.route.pluginId), [
        'a.extension',
        'z.extension',
        'm.workspace',
      ]);
      expect(
        registry.pages
            .where((page) => page.route.pluginId == 'unavailable.extension')
            .single
            .route
            .placement,
        'settings',
      );
      final before = registry.pages.map((page) => page.route.key).toList();
      bridge.catalog = bridge.catalog!.reversed.toList();
      await service.load();
      expect(registry.pages.map((page) => page.route.key), before);
      expect(registry.region('history').map((page) => page.route.pluginId), [
        'a.extension',
        'z.extension',
      ]);
      bridge.catalog = [
        fixture.uiEntry(pluginId: 'new.extension', enabled: true),
      ];
      await service.load();
      expect(
        registry.pages.any((page) => page.route.pluginId == 'a.extension'),
        false,
      );
      expect(
        registry.pages.any((page) => page.route.pluginId == 'm.workspace'),
        true,
      );
      expect(registry.page('plugin:new.extension:settings'), isNotNull);
    },
  );

  test(
    'conditional regions follow drafts without rebuilding unchanged navigation',
    () async {
      final entry = fixture.uiEntry(enabled: true);
      final pages =
          ((entry['descriptor'] as Map)['ui'] as Map)['pages'] as List;
      (pages.last['body'] as Map)['visible_when'] = {
        'type': 'equals',
        'field': 'extra',
        'value': true,
      };
      final bridge = fixture.UiBridge()..catalog = [entry];
      final service = PluginUiService(bridge);
      final registry = PluginContributions();
      final adapter = SandboxUiContributions(
        service: service,
        contributions: registry,
      );
      addTearDown(() {
        adapter.dispose();
        registry.dispose();
        service.dispose();
      });
      await service.load();
      expect(registry.region('history'), isEmpty);
      var publications = 0;
      registry.addListener(() => publications++);
      service.updateField('community.utility', 'note', 'Unsaved note');
      expect(publications, 0);
      service.updateField('community.utility', 'extra', true);
      expect(
        registry.region('history').single.route.key,
        'plugin:community.utility:history',
      );
      expect(publications, 1);
      service.updateField('community.utility', 'extra', false);
      expect(registry.region('history'), isEmpty);
      expect(publications, 2);
    },
  );

  testWidgets(
    'bodies render the existing service and region sessions without copying drafts',
    (tester) async {
      final bridge = fixture.UiBridge()..enabled = true;
      final service = PluginUiService(bridge);
      final registry = PluginContributions();
      var adapter = SandboxUiContributions(
        service: service,
        contributions: registry,
      );
      addTearDown(() {
        adapter.dispose();
        registry.dispose();
        service.dispose();
      });
      await service.load();
      service.updateField(
        'community.utility',
        'note',
        'Draft survives presentation remount',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: registry.page('plugin:community.utility:settings')!.body,
            ),
          ),
        ),
      );
      expect(find.byType(PluginUiPage), findsOneWidget);
      expect(
        tester.widget<PluginUiPage>(find.byType(PluginUiPage)).service,
        same(service),
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.controller?.text == 'Draft survives presentation remount',
        ),
        findsOneWidget,
      );
      adapter.dispose();
      expect(registry.pages, isEmpty);
      expect(
        service.draft('community.utility')['note'],
        'Draft survives presentation remount',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      adapter = SandboxUiContributions(
        service: service,
        contributions: registry,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(builder: registry.region('history').single.body),
          ),
        ),
      );
      final region = tester.widget<PluginUiPage>(find.byType(PluginUiPage));
      expect(region.embedded, true);
      expect(region.pluginId, 'community.utility');
      expect(region.pageId, 'history');
      expect(
        service.draft('community.utility')['note'],
        'Draft survives presentation remount',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  test('disposal releases only its presentations and external service still owns action drain', () async {
    final bridge = fixture.UiBridge()
      ..enabled = true
      ..holdAction = true;
    final service = PluginUiService(bridge);
    final registry = PluginContributions();
    final compiled = CompiledProvider('compiled.workspace', order: 5);
    registry.attach(compiled);
    final adapter = SandboxUiContributions(
      service: service,
      contributions: registry,
    );
    addTearDown(() {
      adapter.dispose();
      registry.dispose();
      compiled.dispose();
      service.dispose();
    });
    await service.load();
    final action = service.invoke('community.utility', 'make');
    await fixture.until(() => bridge.action != null);
    adapter.dispose();
    adapter.dispose();
    expect(registry.pages.single.route.pluginId, 'compiled.workspace');
    expect(bridge.calls, isNot(contains('cancel')));
    final draining = service.suspend();
    await fixture.until(() => bridge.calls.contains('cancel'));
    bridge.action!.complete({
      ...bridge.state,
      'message': 'Completed before shutdown',
    });
    await action;
    await draining;
    service.resume();
    await service.load();
    expect(registry.pages.single.route.pluginId, 'compiled.workspace');
    expect(service.entry('community.utility'), isNotNull);
  });

  test('a conflicting owner cannot replace compiled contributions or leak earlier attachments', () async {
    final bridge = fixture.UiBridge()
      ..catalog = [
        fixture.uiEntry(pluginId: 'other.extension', enabled: true),
        fixture.uiEntry(pluginId: 'compiled.workspace', enabled: true),
      ];
    final service = PluginUiService(bridge);
    final registry = PluginContributions();
    final compiled = CompiledProvider('compiled.workspace', order: 5);
    registry.attach(compiled);
    addTearDown(() {
      registry.dispose();
      compiled.dispose();
      service.dispose();
    });
    await service.load();
    expect(
      () => SandboxUiContributions(service: service, contributions: registry),
      throwsStateError,
    );
    expect(registry.pages.single.route.pluginId, 'compiled.workspace');
    bridge.catalog = [
      fixture.uiEntry(pluginId: 'later.extension', enabled: true),
    ];
    await service.load();
    expect(registry.pages.single.route.pluginId, 'compiled.workspace');
  });
}
