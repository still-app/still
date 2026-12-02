// Opt-in native Wasm/input/controller verification. The desktop surface is an
// unavailable adapter: no native overlay rendering or Cloud transport is claimed.
@Tags(['manual'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/account_workspace/widget_sync.dart';
import 'package:still_desktop/features/widgets_workspace/controller.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/models/widget_plugin.dart';
import 'package:still_desktop/models/widget_text_input.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/desktop_widget_surface.dart';
import 'package:still_desktop/services/story_translation_service.dart';
import 'package:still_desktop/services/sync_service.dart';

const _quote = 'org.wallpaper.widget.widget-quote';
const _story = 'org.wallpaper.widget.widget-story';

class _NoDesktop implements DesktopWidgetSurface {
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

WallpaperAsset _asset(String id, String description) => WallpaperAsset(
  id: id,
  title: '$id title',
  assetPath: '',
  sourceUri: 'https://example.test/$id',
  source: WallpaperSource.local,
  sourceDetail: 'Native fixture',
  width: 1280,
  height: 720,
  fileSize: '0 B',
  author: 'Fixture reader',
  license: 'Fixture prose',
  palette: const [],
  description: description,
);

Future<void> _until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue);
}

class _Device {
  _Device(this.paths, this.core) {
    translation = StoryTranslationService(core);
    owner = WidgetsWorkspaceController(
      bridge: core,
      surface: _NoDesktop(),
      locale: locale,
      selectedAsset: () => selected,
      currentDesktopAsset: () => desktop,
      translation: translation,
      newId: () => (++sequence).toRadixString(16).padLeft(12, '0') + '0' * 20,
      onError: (code, error) => errors.add('$code: $error'),
    );
  }
  final PortablePaths paths;
  final NativeCoreBridge core;
  final locale = ValueNotifier<Locale?>(const Locale('en'));
  WallpaperAsset? selected = _asset('selected', 'Selected picture story.');
  WallpaperAsset? desktop = _asset('desktop', 'Current desktop story.');
  int sequence = 0;
  final errors = <String>[];
  late final StoryTranslationService translation;
  late final WidgetsWorkspaceController owner;
  WidgetInstance instance(String id) =>
      owner.instances.singleWhere((i) => i.id == id);
  String quote(String id) =>
      owner
          .contentFor(id)
          ?.blocks
          .where((b) => b.type == 'quote')
          .firstOrNull
          ?.text ??
      '';
  Future<void> close() async {
    await owner.suspend();
    await translation.suspend();
    owner.dispose();
    translation.dispose();
    locale.dispose();
    await core.closeUnusedProfileLease();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  test(
    'real widget input formats, cache, bindings and native sync replay',
    () async {
      final root = Directory(env['STILL_WIDGET_NATIVE_ROOT']!).absolute;
      await root.create(recursive: true);
      final reportFile = File('${root.path}/report.json');
      expect(await reportFile.exists(), isFalse);
      final library = File(env['STILL_TEST_CORE_LIBRARY']!).absolute;
      final packages = Directory(env['STILL_WIDGET_PACKAGES']!).absolute;
      final cases = <String>[];
      final report = <String, Object?>{
        'platform': Platform.operatingSystem,
        'cases': cases,
        'native_library_sha256': (await sha256.bind(library.openRead()).first)
            .toString(),
        'native_core_and_real_shipped_wasm': true,
        'native_gui_exercised': false,
        'cloud_transport_exercised': false,
        'desktop_surface': 'unavailable adapter',
      };
      final devices = <_Device>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var status = 200;
      var body = <int>[];
      var mime = 'text/plain';
      var requests = 0;
      final requestPaths = <String>[];
      final serving = server.listen((request) async {
        requests++;
        requestPaths.add(request.uri.path);
        request.response.statusCode = status;
        request.response.headers.contentType = ContentType.parse(mime);
        request.response.add(body);
        await request.response.close();
      });
      Future<_Device> device(String name) async {
        final paths = PortablePaths.discover(root: '${root.path}/$name');
        expect(await File(paths.databaseFile).exists(), isFalse);
        await paths.ensureLayout();
        final core = NativeCoreBridge.discover(
          paths: paths,
          libraryPath: library.path,
        );
        for (final id in [_quote, _story]) {
          await core.request('sources', {
            'command': 'install_plugin',
            'package': '${packages.path}/$id',
          });
        }
        final result = _Device(paths, core);
        devices.add(result);
        await result.owner.initialize();
        return result;
      }

      try {
        final a = await device('device A');
        final b = await device('device B');
        final created = await a.owner.createInstance(_quote);
        expect(created, isNotNull);
        final id = created!.id;
        expect(a.owner.isPluginEnabled(_quote), isFalse);
        expect(a.owner.contentFor(id), isNull);
        cases.add(
          'shipped_widget_is_disabled_by_default_and_creation_persists_without_render',
        );
        await a.owner.setPluginEnabled(_quote, true);
        await a.owner.updateInstance(
          a
              .instance(id)
              .copyWith(
                config: {
                  'collection': 'feed',
                  'cadence': 'manual',
                  'show_attribution': true,
                },
              ),
        );
        final formats = <String, (String, String, String)>{
          'rss': (
            'application/rss+xml',
            '<rss version="2.0"><channel><title>RSS notes</title><item><description><![CDATA[<p>RSS light &amp; colour.</p>]]></description><author>RSS author</author><link>/rss-article#part</link></item></channel></rss>',
            'RSS light & colour.',
          ),
          'atom': (
            'application/atom+xml',
            '<feed xmlns="http://www.w3.org/2005/Atom"><title>Atom notes</title><entry><content type="html">&lt;p&gt;Atom &amp;amp; art.&lt;/p&gt;</content><author><name>Atom author</name></author><link href="/atom-article"/></entry></feed>',
            'Atom & art.',
          ),
          'json': (
            'application/json',
            jsonEncode([
              {
                'text': 'JSON: 1 < 2, 日本語与中文.',
                'author': 'JSON author',
                'source': 'JSON notes',
                'source_url': '/json-article',
              },
            ]),
            'JSON: 1 < 2, 日本語与中文.',
          ),
          'text': (
            'text/plain; charset=utf-8',
            'Text observation. — Text author | Text notes',
            'Text observation.',
          ),
        };
        for (final entry in formats.entries) {
          final format = entry.key;
          mime = entry.value.$1;
          body = utf8.encode(entry.value.$2);
          status = 200;
          final before = requests;
          await a.owner.saveTextSource(
            id,
            'feeds',
            WidgetTextSource(
              type: 'remote',
              id: 'remote',
              label: '$format fixture',
              url: 'http://127.0.0.1:${server.port}/$format',
              format: format,
              refreshSeconds: 60,
            ),
          );
          expect(a.quote(id), entry.value.$3);
          expect(requests, before + 1);
          expect(a.owner.sourceStatusesFor(id).single.error, isNull);
          final requestCount = requests;
          await a.owner.reload();
          expect(a.quote(id), entry.value.$3);
          expect(requests, requestCount);
          final native = await a.core.request('widgets', {
            'command': 'render_instance',
            'instance_id': id,
            'locale': 'en',
            'now_unix_seconds': 1234,
          }) as Map;
          expect(
            ((native['input_statuses'] as List).single as Map)['cache_hit'],
            isTrue,
          );
          cases.add(
            'remote_${format}_actual_http_decode_wasm_render_and_cache_hit',
          );
        }

        status = 503;
        body = utf8.encode('offline fixture');
        final retained = a.quote(id);
        await a.owner.refreshInstance(id);
        expect(a.quote(id), retained);
        expect(a.owner.sourceStatusesFor(id).single.stale, isTrue);
        expect(a.owner.sourceStatusesFor(id).single.error, contains('503'));
        cases.add(
          'remote_failure_keeps_last_good_content_and_source_specific_stale_status',
        );
        status = 200;
        mime = 'text/plain';
        body = utf8.encode('Recovered observation. — Reader');
        await a.owner.refreshInstance(id);
        expect(a.quote(id), 'Recovered observation.');
        expect(a.owner.sourceStatusesFor(id).single.stale, isFalse);
        cases.add('explicit_refresh_recovers_after_remote_failure');

        final beforeInactive = requests;
        await a.owner.updateInstance(
          a
              .instance(id)
              .copyWith(
                config: {
                  'collection': 'custom',
                  'custom_quotes': 'An offline observation. — Reader',
                  'cadence': 'manual',
                },
              ),
        );
        await a.owner.refreshInstance(id);
        expect(a.quote(id), 'An offline observation.');
        expect(requests, beforeInactive);
        cases.add('inactive_feed_input_is_retained_without_any_http_request');

        final imports = a.owner
            .pluginById(_quote)!
            .textInputs
            .singleWhere((input) => input.key == 'imports');
        for (final entry in formats.entries) {
          // Local files use absolute original article URLs because there is no
          // remote document URL against which a relative link can be resolved.
          final value = entry.value.$2
              .replaceAll(
                '/rss-article#part',
                'https://example.test/rss-article#part',
              )
              .replaceAll('/atom-article', 'https://example.test/atom-article')
              .replaceAll('/json-article', 'https://example.test/json-article');
          final file = File('${root.path}/本地 ${entry.key}.txt');
          await file.writeAsBytes([0xef, 0xbb, 0xbf, ...utf8.encode(value)]);
          await a.owner.importTextSource(
            id,
            imports,
            file.path,
            entry.key,
            'Imported ${entry.key}',
          );
          final sources = a.instance(id).textSources['imports']!;
          final imported = sources.last;
          expect(imported.entries.single['text'], entry.value.$3);
          expect(jsonEncode(imported.toJson()), isNot(contains(file.path)));
          await a.owner.updateInstance(
            a
                .instance(id)
                .copyWith(
                  config: {'collection': 'imported', 'cadence': 'manual'},
                  textSources: {
                    'imports': [imported],
                    'feeds': a.instance(id).textSources['feeds']!,
                  },
                ),
          );
          expect(a.quote(id), entry.value.$3);
          cases.add(
            'local_${entry.key}_unicode_path_bom_import_normalized_content_and_wasm_render',
          );
        }
        expect(requests, beforeInactive);

        final beforeInvalid = jsonEncode(
          (await a.core.request('widgets', {'command': 'list_instances'})),
        );
        for (final invalid in [
          ('empty', <int>[]),
          ('invalid-utf8', [0xff, 0xfe]),
          ('too-large', List<int>.filled(imports.maxBytes + 1, 65)),
          (
            'too-many',
            utf8.encode(
              jsonEncode(
                List.generate(
                  imports.maxEntries + 1,
                  (i) => {'text': 'Line $i'},
                ),
              ),
            ),
          ),
        ]) {
          final file = File('${root.path}/${invalid.$1}.json');
          await file.writeAsBytes(invalid.$2);
          await expectLater(
            a.owner.importTextSource(
              id,
              imports,
              file.path,
              'json',
              'Invalid fixture',
            ),
            throwsA(anything),
          );
          expect(
            jsonEncode(
              await a.core.request('widgets', {'command': 'list_instances'}),
            ),
            beforeInvalid,
          );
        }
        cases.add(
          'empty_invalid_utf8_oversize_and_excess_entry_imports_leave_native_state_unchanged',
        );

        await a.owner.updateInstance(
          a
              .instance(id)
              .copyWith(
                config: {'collection': 'story', 'cadence': 'manual'},
                binding: 'selected_wallpaper',
              ),
        );
        expect(a.quote(id), 'Selected picture story.');
        a.selected = _asset('selection-two', 'The selection changed.');
        a.owner.notifyContextChanged(selectionChanged: true);
        await _until(() => a.quote(id) == 'The selection changed.');
        await a.owner.updateInstance(
          a.instance(id).copyWith(binding: 'current_wallpaper'),
        );
        expect(a.quote(id), 'Current desktop story.');
        a.selected = _asset('selection-three', 'Unrelated selection.');
        a.owner.notifyContextChanged(selectionChanged: true);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(a.quote(id), 'Current desktop story.');
        a.desktop = _asset('desktop-two', 'The desktop changed.');
        a.owner.notifyContextChanged(wallpaperChanged: true);
        await _until(() => a.quote(id) == 'The desktop changed.');
        await a.owner.updateInstance(a.instance(id).copyWith(binding: 'none'));
        expect(a.quote(id), isEmpty);
        expect(a.owner.contentFor(id)!.emptyState, isNotNull);
        cases.add(
          'real_controller_selected_current_and_none_bindings_route_correct_context',
        );

        final longText = List.filled(
          25,
          'Art is attention: 日本語与中文, lumière and space.',
        ).join(' ');
        final payload = a.instance(id).toJson()
          ..['config'] = {
            'collection': 'custom',
            'custom_quotes': '$longText — Reader | Notebook',
            'cadence': 'manual',
          }
          ..['style'] = {
            'font_family': 'DejaVu Sans',
            'font_size': 24,
            'border_radius': 18,
            'glass': true,
            'background_opacity': 0.42,
            'alignment': 'center',
            'padding': 20,
          }
          ..['placement'] = {
            'display_id': 'device-A-screen',
            'anchor': 'top_right',
            'offset_x': 40,
            'offset_y': 50,
            'width': 460,
            'height': 220,
            'locked': true,
            'click_through': true,
          };
        await a.owner.updateInstance(WidgetInstance.fromJson(payload));
        expect(a.quote(id), longText);
        await a.owner.reload();
        expect(a.instance(id).style.fontFamily, 'DejaVu Sans');
        expect(a.instance(id).style.borderRadius, 18);
        expect(a.instance(id).placement.displayId, 'device-A-screen');
        expect(a.quote(id), longText);
        cases.add(
          'long_multilingual_text_and_custom_appearance_placement_persist_without_text_loss',
        );

        await b.owner.createInstance(_quote);
        final localB = b.instance(id).toJson()
          ..['placement'] = {
            ...b.instance(id).placement.toJson(),
            'display_id': 'device-B-screen',
          };
        await b.owner.updateInstance(WidgetInstance.fromJson(localB));
        final protectedPayload = jsonDecode(
          jsonEncode(a.instance(id).toJson()),
        ) as Map<String, Object?>;
        (((protectedPayload['text_sources'] as Map)['feeds'] as List).single
                as Map)['url'] =
            'https://example.test/feed?access_token=PUBLIC-WIDGET-TEST-TOKEN';
        expect(
          () => portableWidgetPayload(
            protectedPayload,
            a.owner.pluginById(_quote)!,
          ),
          throwsFormatException,
        );
        await a.owner.removeTextSource(id, 'feeds', 'remote');
        cases.add(
          'portable_projection_rejects_authenticated_subscription_and_local_test_feed_is_explicitly_removed',
        );
        final portable = portableWidgetPayload(
          a.instance(id).toJson(),
          a.owner.pluginById(_quote)!,
        );
        expect(jsonEncode(portable), isNot(contains('device-A-screen')));
        Future<void> replay(
          String type,
          String entityId,
          String operation,
          Map<String, Object?>? value,
        ) => applyRemoteWidgetChange(
          change: RemoteSyncChange(
            sequence: 1,
            deviceId: 'fixture-A',
            clientChangeId: 'fixture-change',
            entityType: type,
            entityId: entityId,
            operation: operation,
            changedAt: DateTime.utc(2026, 11, 30),
            receivedAt: DateTime.utc(2026, 11, 30),
            payload: value,
          ),
          lookupPlugin: b.owner.pluginById,
          lookupInstance: (key) =>
              b.owner.instances.where((i) => i.id == key).firstOrNull,
          applyInstance: b.owner.applyRemoteInstance,
          setPluginEnabled: b.owner.setPluginEnabled,
        );
        await replay('widget_plugin', _quote, 'upsert', {'enabled': true});
        await replay('widget_instance', id, 'upsert', portable);
        await b.owner.reload();
        expect(b.quote(id), longText);
        expect(b.instance(id).placement.displayId, 'device-B-screen');
        expect(b.instance(id).style.toJson(), a.instance(id).style.toJson());
        expect(
          b.instance(id).textSources['imports']!.single.entries,
          a.instance(id).textSources['imports']!.single.entries,
        );
        await File('${root.path}/本地 text.txt').delete();
        await b.owner.updateInstance(
          b
              .instance(id)
              .copyWith(
                config: {'collection': 'imported', 'cadence': 'manual'},
              ),
        );
        expect(b.quote(id), 'Text observation.');
        await b.owner.updateInstance(
          b.instance(id).copyWith(config: a.instance(id).config),
        );
        expect(b.quote(id), longText);
        cases.add(
          'second_profile_renders_normalized_import_after_original_file_is_removed',
        );
        final persisted = NativeCoreBridge.discover(
          paths: b.paths,
          libraryPath: library.path,
        );
        final saved = await persisted.request('widgets', {
          'command': 'list_instances',
        }) as Map;
        expect(
          ((saved['instances'] as List).single
              as Map)['placement']['display_id'],
          'device-B-screen',
        );
        await persisted.closeUnusedProfileLease();
        cases.add(
          'portable_widget_replay_commits_real_second_profile_and_retains_target_display_identity',
        );

        await b.core.request('widgets', {
          'command': 'set_plugin_enabled',
          'plugin_id': _quote,
          'enabled': false,
        });
        final external = jsonEncode(
          await b.core.request('widgets', {'command': 'list_instances'}),
        );
        await expectLater(
          replay('widget_instance', id, 'upsert', portable),
          throwsA(isA<CoreBridgeRequestException>()),
        );
        expect(
          jsonEncode(
            await b.core.request('widgets', {'command': 'list_instances'}),
          ),
          external,
        );
        await b.owner.reload();
        cases.add(
          'actual_native_revision_conflict_propagates_through_remote_replay_without_committing',
        );

        await replay('widget_plugin', _quote, 'upsert', {'enabled': false});
        expect(b.owner.contentFor(id), isNull);
        expect(b.instance(id).config['custom_quotes'], contains(longText));
        await expectLater(
          b.core.request('widgets', {
            'command': 'render_instance',
            'instance_id': id,
          }),
          throwsA(isA<CoreBridgeRequestException>()),
        );
        await replay('widget_instance', id, 'delete', null);
        expect(b.owner.instances, isEmpty);
        cases.add(
          'replayed_disable_and_delete_persist_without_rendering_disabled_widget',
        );

        await a.owner.setPluginEnabled(_story, true);
        final story = (await a.owner.createInstance(_story))!;
        await a.owner.updateInstance(
          a.instance(story.id).copyWith(binding: 'selected_wallpaper'),
        );
        expect(
          a.owner
              .contentFor(story.id)!
              .blocks
              .any(
                (block) =>
                    block.text?.contains('Unrelated selection.') ?? false,
              ),
          isTrue,
        );
        cases.add(
          'shipped_story_widget_renders_actual_controller_wallpaper_context',
        );
        report['http_requests'] = requests;
        report['http_paths'] = requestPaths;
        report['passed'] = true;
      } finally {
        for (final d in devices.reversed) {
          await d.close();
        }
        await server.close(force: true);
        await serving.cancel();
        report['errors'] = [for (final d in devices) ...d.errors];
        await reportFile.writeAsString(
          const JsonEncoder.withIndent('  ').convert(report),
        );
      }
    },
    skip: env['STILL_WIDGET_NATIVE'] != '1',
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
