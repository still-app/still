import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/plugin_ui.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/plugins/plugin_contributions.dart';
import 'package:still_desktop/plugins/sandbox_ui_contributions.dart';
import 'package:still_desktop/services/app_navigation.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';

import 'plugin_ui_service_test.dart' as fixture;

class NavigationProvider extends ChangeNotifier
    implements PluginContributionProvider {
  NavigationProvider(this.ownerId, this.values);
  @override
  final String ownerId;
  List<PluginPageContribution> values;
  @override
  Iterable<PluginPageContribution> get pages => values;
  void publish() => notifyListeners();
}

PluginPageContribution page(
  String owner,
  String id, {
  bool defaultDestination = false,
  int order = 100,
  VoidCallback? activate,
  String title = 'Workspace',
}) => PluginPageContribution(
  route: PluginUiRoute(
    pluginId: owner,
    pageId: id,
    title: {'en': title},
    icon: 'image',
    placement: 'navigation',
  ),
  order: order,
  defaultDestination: defaultDestination,
  onActivate: activate,
  body: (_) => const SizedBox.shrink(),
);

void main() {
  test('binding follows the declared default even when it is not first and activation republishes', () {
    final registry = PluginContributions();
    final navigation = AppNavigation();
    var activations = 0;
    late NavigationProvider preferred;
    preferred = NavigationProvider('user.workspace', [
      page(
        'user.workspace',
        'home',
        defaultDestination: true,
        activate: () {
          activations++;
          preferred.publish();
        },
      ),
    ]);
    final first = NavigationProvider('another.workspace', [
      page('another.workspace', 'earlier', order: 0),
    ]);
    addTearDown(() {
      navigation.dispose();
      registry.dispose();
      preferred.dispose();
      first.dispose();
    });
    registry.attach(first);
    registry.attach(preferred);
    navigation.bind(registry);
    expect(navigation.pluginPage.value!.key, 'plugin:user.workspace:home');
    expect(activations, 1);
    preferred.values = [
      page(
        'user.workspace',
        'home',
        defaultDestination: true,
        title: 'Renamed home',
        activate: () {
          activations++;
        },
      ),
    ];
    preferred.publish();
    expect(navigation.pluginPage.value!.label('en'), 'Renamed home');
    expect(activations, 1);
    navigation.bind(registry);
    expect(activations, 1);
  });

  test('real sandbox disable and uninstall use the same compiled default, while settings stay reachable', () async {
    final bridge = fixture.UiBridge()..enabled = true;
    final service = PluginUiService(bridge);
    final registry = PluginContributions();
    var activated = 0;
    final compiled = NavigationProvider('replacement.workspace', [
      page(
        'replacement.workspace',
        'start',
        defaultDestination: true,
        activate: () => activated++,
      ),
    ]);
    registry.attach(compiled);
    final adapter = SandboxUiContributions(
      service: service,
      contributions: registry,
    );
    final navigation = AppNavigation();
    addTearDown(() {
      navigation.dispose();
      adapter.dispose();
      registry.dispose();
      compiled.dispose();
      service.dispose();
    });
    await service.load();
    navigation.bind(registry);
    expect(activated, 1);
    navigation.selectPlugin(service, service.navigationEntries.single);
    expect(
      navigation.pluginPage.value!.key,
      'plugin:community.utility:navigation',
    );
    await service.setEnabled('community.utility', false);
    expect(
      navigation.pluginPage.value!.key,
      'plugin:replacement.workspace:start',
    );
    expect(activated, 2);
    navigation.configurePlugin(service, 'community.utility', 'settings');
    expect(navigation.pluginPage.value!.placement, 'settings');
    await service.load();
    navigation.reconcile(service);
    expect(
      navigation.pluginPage.value!.key,
      'plugin:community.utility:settings',
    );
    bridge.catalog = [];
    await service.load();
    expect(
      navigation.pluginPage.value!.key,
      'plugin:replacement.workspace:start',
    );
    expect(activated, 3);
    expect(
      navigation.entries(service).single.pluginId,
      'replacement.workspace',
    );
  });

  test('bound opening uses canonical compiled routes and ignores unknown or embedded regions', () async {
    final bridge = fixture.UiBridge()..enabled = true;
    final service = PluginUiService(bridge);
    await service.load();
    final registry = PluginContributions();
    var activations = 0;
    final compiled = NavigationProvider('custom.workspace', [
      page('custom.workspace', 'home', defaultDestination: true),
      page(
        'custom.workspace',
        'saved',
        title: 'Saved images',
        activate: () => activations++,
      ),
    ]);
    registry.attach(compiled);
    final adapter = SandboxUiContributions(
      service: service,
      contributions: registry,
    );
    final navigation = AppNavigation()..bind(registry);
    addTearDown(() {
      navigation.dispose();
      adapter.dispose();
      registry.dispose();
      compiled.dispose();
      service.dispose();
    });
    const stale = PluginUiRoute(
      pluginId: 'custom.workspace',
      pageId: 'saved',
      title: {'en': 'Stale label'},
      icon: 'document',
      placement: 'settings',
    );
    navigation.selectPlugin(service, stale);
    expect(navigation.pluginPage.value!.label('en'), 'Saved images');
    expect(navigation.pluginPage.value!.placement, 'navigation');
    expect(activations, 1);
    navigation.open(registry.region('history').single.route);
    navigation.open(
      const PluginUiRoute(
        pluginId: 'missing',
        pageId: 'none',
        title: {},
        icon: 'image',
        placement: 'navigation',
      ),
    );
    expect(navigation.pluginPage.value!.pageId, 'saved');
    expect(activations, 1);
    expect(navigation.entries(service).map((route) => route.key), [
      'plugin:community.utility:navigation',
      'plugin:custom.workspace:home',
      'plugin:custom.workspace:saved',
    ]);
  });

  test('an empty catalog waits for a default and explicit legacy sections survive unrelated updates', () {
    final registry = PluginContributions();
    final navigation = AppNavigation()..bind(registry);
    var activations = 0;
    final compiled = NavigationProvider('offline.workspace', [
      page(
        'offline.workspace',
        'home',
        defaultDestination: true,
        activate: () => activations++,
      ),
    ]);
    addTearDown(() {
      navigation.dispose();
      registry.dispose();
      compiled.dispose();
    });
    expect(navigation.pluginPage.value, isNull);
    registry.attach(compiled);
    expect(navigation.pluginPage.value!.key, 'plugin:offline.workspace:home');
    expect(activations, 1);
    navigation.selectSection(AppSection.history);
    compiled.publish();
    expect(navigation.pluginPage.value, isNull);
    expect(navigation.section.value, AppSection.history);
    expect(activations, 1);
    navigation.open(compiled.values.single.route);
    registry.detach(compiled.ownerId);
    expect(navigation.pluginPage.value, isNull);
    expect(
      navigation.section.value,
      AppSection.history,
    ); // No hardcoded library fallback.
    registry.attach(compiled);
    expect(navigation.pluginPage.value!.key, 'plugin:offline.workspace:home');
    expect(activations, 3);
  });

  test('rebind and disposal detach only listeners and leave external catalogs usable', () {
    final first = PluginContributions(), second = PluginContributions();
    final firstProvider = NavigationProvider('first.workspace', [
      page('first.workspace', 'home', defaultDestination: true),
    ]);
    var activations = 0;
    final secondProvider = NavigationProvider('second.workspace', [
      page(
        'second.workspace',
        'home',
        defaultDestination: true,
        activate: () => activations++,
      ),
    ]);
    first.attach(firstProvider);
    second.attach(secondProvider);
    final navigation = AppNavigation()
      ..bind(first)
      ..bind(second);
    addTearDown(() {
      navigation.dispose();
      first.dispose();
      second.dispose();
      firstProvider.dispose();
      secondProvider.dispose();
    });
    expect(navigation.pluginPage.value!.pluginId, 'second.workspace');
    expect(activations, 1);
    firstProvider.publish();
    expect(activations, 1);
    navigation.dispose();
    navigation.dispose();
    secondProvider.publish();
    second.detach(secondProvider.ownerId);
    second.attach(secondProvider);
    expect(activations, 1);
    expect(second.pages, isNotEmpty);
  });

  test('activation failures retain the prior route and providers may withdraw a route during activation', () {
    final registry = PluginContributions();
    final navigation = AppNavigation();
    var defaultActivations = 0;
    late NavigationProvider compiled;
    final home = page(
      'guarded.workspace',
      'home',
      defaultDestination: true,
      activate: () {
        defaultActivations++;
        compiled.publish();
      },
    );
    final broken = page(
      'guarded.workspace',
      'broken',
      activate: () => throw StateError('Cannot activate'),
    );
    final transient = page(
      'guarded.workspace',
      'temporary',
      activate: () {
        compiled.values = [home, broken];
        compiled.publish();
      },
    );
    compiled = NavigationProvider('guarded.workspace', [
      home,
      broken,
      transient,
    ]);
    registry.attach(compiled);
    navigation.bind(registry);
    addTearDown(() {
      navigation.dispose();
      registry.dispose();
      compiled.dispose();
    });
    expect(() => navigation.open(broken.route), throwsStateError);
    expect(navigation.pluginPage.value!.pageId, 'home');
    expect(defaultActivations, 1);
    navigation.open(transient.route);
    expect(navigation.pluginPage.value!.pageId, 'home');
    expect(defaultActivations, 2);
    compiled.values = [
      page(
        'guarded.workspace',
        'replacement',
        defaultDestination: true,
        activate: () {
          defaultActivations++;
          compiled.publish();
        },
      ),
    ];
    compiled.publish();
    expect(navigation.pluginPage.value!.pageId, 'replacement');
    expect(defaultActivations, 3);
  });

  test(
    'unbound facade keeps existing service navigation and section fallbacks',
    () async {
      final bridge = fixture.UiBridge()..enabled = true;
      final service = PluginUiService(bridge);
      final navigation = AppNavigation();
      addTearDown(() {
        navigation.dispose();
        service.dispose();
      });
      await service.load();
      expect(
        navigation.entries(service).single.key,
        'plugin:community.utility:navigation',
      );
      navigation.selectPlugin(service, service.tabEntries.single);
      expect(navigation.pluginPage.value!.pageId, 'tab');
      await service.setEnabled('community.utility', false);
      navigation.reconcile(service);
      expect(navigation.pluginPage.value, isNull);
      expect(navigation.section.value, AppSection.library);
      navigation.configurePlugin(service, 'community.utility', 'settings');
      expect(navigation.pluginPage.value!.placement, 'settings');
      bridge.catalog = [];
      await service.load();
      navigation.reconcile(service);
      expect(navigation.pluginPage.value, isNull);
      expect(navigation.section.value, AppSection.plugins);
    },
  );
}
