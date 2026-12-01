import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/widgets_workspace/bounds.dart';
import 'package:still_desktop/features/widgets_workspace/controller.dart';
import 'package:still_desktop/features/widgets_workspace/views/workspace_page.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/models/widget_plugin.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/desktop_widget_surface.dart';
import 'package:still_desktop/services/story_translation_service.dart';

class _FakeWidgetBridge implements CoreBridge {
  final Set<String> enabledPlugins = {};
  final Map<String, Map<String, Object?>> instances = {};
  int _rev = 0;
  int committedUpserts = 0;
  Duration mutationDelay = Duration.zero;
  Completer<void>? mutationGate;

  String get _revision => _rev == 0 ? 'initial' : 'rev-$_rev';

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'story_translation') {
      return {
        'plugins': const <Object?>[],
        'active_plugin_id': null,
        'issues': const <Object?>[],
      };
    }
    if (operation != 'widgets') return null;
    if (const [
      'upsert_instance',
      'delete_instance',
      'set_plugin_enabled',
    ].contains(arguments['command'])) {
      await mutationGate?.future;
      if (mutationDelay != Duration.zero) {
        await Future<void>.delayed(mutationDelay);
      }
      if (arguments['expected_revision'] != _revision) {
        throw StateError('Widget settings changed; reload before saving');
      }
    }
    switch (arguments['command']) {
      case 'list':
        return {
          'plugins': [
            {
              'enabled': enabledPlugins.contains('org.wallpaper.widget.story'),
              'descriptor': {
                'manifest': {
                  'id': 'org.wallpaper.widget.story',
                  'name': 'Wallpaper Story',
                  'version': '0.1.0',
                  'description': 'Display the current wallpaper story.',
                },
                'config_schema': {'version': 1, 'fields': const <Object?>[]},
                'widget': {
                  'display_name': {'en': 'Wallpaper Story', 'zh': '壁纸故事'},
                  'summary': {'en': 'Story card', 'zh': '故事卡片'},
                  'supported_surfaces': ['desktop', 'in_app'],
                  'supported_bindings': [
                    'current_wallpaper',
                    'selected_wallpaper',
                  ],
                  'update_policy': {
                    'kind': 'on_context_change',
                    'min_seconds': 60,
                  },
                  'default_size': {'width': 360, 'height': 180},
                },
              },
            },
          ],
          'issues': const <Object?>[],
        };
      case 'list_instances':
        return {'revision': _revision, 'instances': instances.values.toList()};
      case 'set_plugin_enabled':
        final id = arguments['plugin_id'] as String;
        if (arguments['enabled'] == true) {
          enabledPlugins.add(id);
        } else {
          enabledPlugins.remove(id);
        }
        _rev++;
        return {'revision': _revision};
      case 'upsert_instance':
        committedUpserts++;
        final map = Map<String, Object?>.from(arguments['instance'] as Map);
        instances[map['id'] as String] = map;
        _rev++;
        return {'revision': _revision, 'instance': map};
      case 'delete_instance':
        instances.remove(arguments['instance_id']);
        _rev++;
        return {'revision': _revision};
      case 'render_instance':
        final wallpaper = arguments['wallpaper'] as Map?;
        return {
          'content_hash': 'hash-${wallpaper?['title'] ?? 'empty'}',
          'result': {
            'blocks': wallpaper == null
                ? const <Object?>[]
                : [
                    {'type': 'heading', 'text': wallpaper['title']},
                    {'type': 'body', 'text': wallpaper['story_body']},
                  ],
            'empty_state': wallpaper == null
                ? {'title': 'No wallpaper', 'detail': 'Select a wallpaper.'}
                : null,
          },
        };
    }
    return null;
  }
}

class _FakeSurface implements DesktopWidgetSurface {
  _FakeSurface({this.supported = true, List<DesktopMonitorGeometry>? monitors})
    : _monitors =
          monitors ??
          const [
            DesktopMonitorGeometry(
              id: 'm1',
              left: 0,
              top: 0,
              width: 1920,
              height: 1080,
              workLeft: 0,
              workTop: 0,
              workWidth: 1920,
              workHeight: 1040,
              dpiScale: 1.5,
              primary: true,
            ),
          ];

  final bool supported;
  List<DesktopMonitorGeometry> _monitors;
  List<Map<String, Object?>> lastSynced = const [];
  int clearCalls = 0;
  DesktopWidgetMoveHandler? moveHandler;
  DesktopMonitorsChangedHandler? monitorsHandler;

  @override
  Future<DesktopSurfaceCapabilities> capabilities() async => supported
      ? DesktopSurfaceCapabilities(
          supported: true,
          backend: 'win32_layered_gdiplus',
          surfaces: const ['desktop', 'in_app'],
          supportsClickThrough: true,
          supportsGlass: false,
          monitors: _monitors,
        )
      : const DesktopSurfaceCapabilities.unavailable();

  @override
  Future<void> clearAll() async {
    clearCalls++;
    lastSynced = const [];
  }

  @override
  Future<void> removeWidget(String id) async {
    lastSynced = lastSynced.where((w) => w['id'] != id).toList();
  }

  @override
  void setHandlers({
    DesktopWidgetMoveHandler? onWidgetMoved,
    DesktopMonitorsChangedHandler? onMonitorsChanged,
  }) {
    moveHandler = onWidgetMoved;
    monitorsHandler = onMonitorsChanged;
  }

  @override
  Future<void> syncWidgets(List<Map<String, Object?>> widgets) async {
    lastSynced = List.of(widgets);
  }
}

Future<WidgetsWorkspaceController> _editableController(
  _FakeWidgetBridge bridge,
) async {
  final locale = ValueNotifier<Locale?>(const Locale('en'));
  final translation = StoryTranslationService(bridge);
  final controller = WidgetsWorkspaceController(
    bridge: bridge,
    surface: _FakeSurface(),
    locale: locale,
    selectedAsset: () => null,
    currentDesktopAsset: () => null,
    translation: translation,
    newId: () => '00000000-0000-4000-8000-000000000001',
  );
  addTearDown(() {
    controller.dispose();
    translation.dispose();
    locale.dispose();
  });
  await controller.initialize();
  await controller.setPluginEnabled('org.wallpaper.widget.story', true);
  await controller.createInstance('org.wallpaper.widget.story');
  return controller;
}

void main() {
  test(
    'rapid absolute writes serialize against the latest committed revision',
    () async {
      final bridge = _FakeWidgetBridge();
      final controller = await _editableController(bridge);
      bridge.mutationDelay = const Duration(milliseconds: 20);
      final item = controller.selectedInstance!;
      await Future.wait([
        controller.updateInstance(item.copyWith(name: 'first')),
        controller.updateInstance(item.copyWith(name: 'last')),
      ]);
      expect(controller.selectedInstance!.name, 'last');
      expect(bridge.instances[item.id]!['name'], 'last');
      expect(controller.error, isNull);
    },
  );

  test(
    'adjacent edit intents merge fields and accumulate preview drag deltas',
    () async {
      final bridge = _FakeWidgetBridge();
      final controller = await _editableController(bridge);
      final id = controller.selectedInstance!.id;
      await controller.editInstance(
        id,
        (current) => current.copyWith(
          placement: current.placement.copyWith(
            anchor: 'top_left',
            offsetX: 20,
            offsetY: 30,
          ),
        ),
      );
      final start = resolveWidgetPixelRect(
        controller.selectedInstance!.placement,
        controller.monitors,
      );
      final before = bridge.committedUpserts;
      await Future.wait([
        controller.editInstance(
          id,
          (current) =>
              current.copyWith(style: current.style.copyWith(fontSize: 31)),
        ),
        controller.editInstance(
          id,
          (current) => current.copyWith(
            config: {...current.config, 'custom_note': 'kept'},
          ),
        ),
        controller.moveInstanceBy(id, 10, 20),
        controller.moveInstanceBy(id, 30, 40),
      ]);
      final saved = controller.selectedInstance!;
      final end = resolveWidgetPixelRect(saved.placement, controller.monitors);
      expect(saved.style.fontSize, 31);
      expect(saved.config['custom_note'], 'kept');
      expect(end.x, start.x + 40);
      expect(end.y, start.y + 60);
      expect(bridge.committedUpserts - before, 1);
      expect(controller.error, isNull);
    },
  );

  test('suspend drains admitted edit batches and rejects new input', () async {
    final bridge = _FakeWidgetBridge();
    final controller = await _editableController(bridge);
    final item = controller.selectedInstance!;
    bridge.mutationGate = Completer<void>();
    final first = controller.updateInstance(item.copyWith(name: 'first'));
    final finalEdit = controller.editInstance(
      item.id,
      (current) => current.copyWith(name: 'last'),
    );
    var drained = false;
    final suspension = controller.suspend().then((_) => drained = true);
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    await controller.editInstance(
      item.id,
      (current) => current.copyWith(name: 'rejected'),
    );
    bridge.mutationGate!.complete();
    await Future.wait([first, finalEdit, suspension]);
    expect(controller.selectedInstance!.name, 'last');
    expect(controller.busy, isFalse);
    expect(controller.error, isNull);
  });

  test('delete is an ordering barrier and queued edits never recreate its instance', () async {
    final bridge = _FakeWidgetBridge();
    final controller = await _editableController(bridge);
    final id = controller.selectedInstance!.id;
    await Future.wait([
      controller.editInstance(
        id,
        (current) => current.copyWith(name: 'before delete'),
      ),
      controller.deleteInstance(id),
      controller.editInstance(
        id,
        (current) => current.copyWith(name: 'after delete'),
      ),
    ]);
    expect(controller.instances, isEmpty);
    expect(bridge.instances, isEmpty);
    expect(controller.error, isNull);
  });

  test(
    'resolveWidgetPixelRect clamps HiDPI bounds and falls back on disconnect',
    () {
      const primary = DesktopMonitorGeometry(
        id: 'primary',
        left: 0,
        top: 0,
        width: 1920,
        height: 1080,
        workLeft: 0,
        workTop: 0,
        workWidth: 1920,
        workHeight: 1040,
        dpiScale: 2.0,
        primary: true,
      );
      const placement = WidgetPlacement(
        displayId: 'disconnected-monitor',
        anchor: 'bottom_right',
        offsetX: 5000,
        offsetY: 5000,
        width: 360,
        height: 180,
      );
      final rect = resolveWidgetPixelRect(placement, const [primary]);
      expect(rect.monitorId, 'primary');
      expect(rect.x, greaterThanOrEqualTo(0));
      expect(rect.y, greaterThanOrEqualTo(0));
      expect(rect.width, 720);
      expect(rect.height, 360);
      expect(rect.x + rect.width, lessThanOrEqualTo(1920));
      expect(rect.y + rect.height, lessThanOrEqualTo(1040));

      final moved = placementFromDraggedPosition(placement, primary, 100, 80);
      expect(moved.displayId, 'primary');
      expect(moved.offsetX, closeTo((1920 - 720 - 100) / 2.0, 0.2));
    },
  );

  test(
    'WidgetsWorkspaceController lifecycle, context refresh, and suspend clear',
    () async {
      final bridge = _FakeWidgetBridge();
      final surface = _FakeSurface();
      final locale = ValueNotifier<Locale?>(const Locale('en'));
      final translation = StoryTranslationService(bridge);
      WallpaperAsset? current = const WallpaperAsset(
        id: 'w1',
        title: 'Alpine Sunrise',
        source: WallpaperSource('bing', 'Bing'),
        sourceDetail: 'Bing Daily',
        sourceUri: 'https://www.bing.com',
        assetPath: '/tmp/a.jpg',
        width: 3840,
        height: 2160,
        fileSize: '4.2 MB',
        author: 'Photographer',
        license: 'Editorial',
        palette: [Color(0xFF141820)],
        description: 'First light over the ridge.',
      );
      var counter = 0;
      final controller = WidgetsWorkspaceController(
        bridge: bridge,
        surface: surface,
        locale: locale,
        selectedAsset: () => current,
        currentDesktopAsset: () => current,
        translation: translation,
        newId: () => '00000000-0000-4000-8000-00000000000${++counter}',
      );
      addTearDown(() {
        controller.dispose();
        translation.dispose();
        locale.dispose();
      });

      await controller.initialize();
      expect(controller.enabledPlugins, isEmpty);

      await controller.setPluginEnabled('org.wallpaper.widget.story', true);
      expect(controller.enabledPlugins.length, 1);

      final created = await controller.createInstance(
        'org.wallpaper.widget.story',
      );
      expect(created, isNotNull);
      expect(surface.lastSynced.length, 1);
      expect(
        controller.contentFor(created!.id)?.blocks.first.text,
        'Alpine Sunrise',
      );

      // Disabling the plugin immediately clears desktop overlays while preserving instances.
      await controller.setPluginEnabled('org.wallpaper.widget.story', false);
      expect(surface.lastSynced, isEmpty);
      expect(controller.instances.length, 1);

      await controller.suspend();
      expect(surface.clearCalls, greaterThanOrEqualTo(1));
    },
  );

  testWidgets(
    'WidgetsWorkspacePage renders empty state and instance inspector',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final bridge = _FakeWidgetBridge();
      final surface = _FakeSurface(supported: false);
      final locale = ValueNotifier<Locale?>(const Locale('en'));
      final translation = StoryTranslationService(bridge);
      final controller = WidgetsWorkspaceController(
        bridge: bridge,
        surface: surface,
        locale: locale,
        selectedAsset: () => null,
        currentDesktopAsset: () => null,
        translation: translation,
        newId: () => '11111111-2222-4333-8444-555555555555',
      );
      addTearDown(() {
        controller.dispose();
        translation.dispose();
        locale.dispose();
      });

      await controller.initialize();
      var openedPlugins = false;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: WidgetsWorkspacePage(
              controller: controller,
              onOpenPlugins: () => openedPlugins = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('widgets-open-plugins')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('widgets-open-plugins')));
      expect(openedPlugins, isTrue);

      await controller.setPluginEnabled('org.wallpaper.widget.story', true);
      await controller.createInstance('org.wallpaper.widget.story');
      await tester.pumpAndSettle();
      expect(find.text('Wallpaper Story'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );
}
