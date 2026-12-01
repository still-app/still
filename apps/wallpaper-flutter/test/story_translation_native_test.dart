import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/story_translation.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/story_translation_service.dart';

class TraceBridge implements CoreBridge {
  TraceBridge(this.inner);
  final CoreBridge inner;
  final commands = <String>[];
  @override
  bool get available => inner.available;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    commands.add('start:${arguments['command']}');
    try {
      final result = await inner.request(operation, arguments);
      commands.add('end:${arguments['command']}:$result');
      return result;
    } catch (error) {
      commands.add('error:${arguments['command']}:$error');
      rethrow;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final name = Platform.isWindows
      ? 'wallpaper_flutter_bridge.dll'
      : Platform.isMacOS
      ? 'libwallpaper_flutter_bridge.dylib'
      : 'libwallpaper_flutter_bridge.so';
  final library = File(
    Platform.environment['STILL_TEST_CORE_LIBRARY'] ??
        '../../target/debug/$name',
  ).absolute;
  final package = Directory(
    '../../dist/plugins/org.wallpaper.processor.story-translation',
  ).absolute;
  test(
    'real Wasm plugin and native host translate via explicit loopback fixture, cache by language and cancel without image upload',
    () async {
      final scratch = await Directory.systemTemp.createTemp(
        'still-translation-native-',
      );
      addTearDown(() => scratch.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final calls = <String>[];
      final bodies = <Map>[];
      final auth = <String?>[];
      Completer<void>? held, arrived;
      addTearDown(() {
        if (held?.isCompleted == false) held?.complete();
      });
      final subscription = server.listen((request) async {
        calls.add(request.uri.path);
        auth.add(request.headers.value(HttpHeaders.authorizationHeader));
        try {
          if (request.uri.path == '/v1/models') {
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'data': [
                  {'id': 'fixture-only-model'},
                ],
              }),
            );
          } else if (request.uri.path == '/v1/chat/completions') {
            final body =
                jsonDecode(await utf8.decoder.bind(request).join()) as Map;
            bodies.add(body);
            if (held != null) {
              arrived?.complete();
              await held.future;
            }
            final source = jsonDecode(
              (((body['messages'] as List)[1] as Map)['content']) as String,
            ) as Map;
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'choices': [
                  {
                    'finish_reason': 'stop',
                    'message': {
                      'content':
                          'fixture ${source['target_language']}: ${source['source_text']}',
                    },
                  },
                ],
              }),
            );
          } else {
            request.response.statusCode = 404;
          }
          await request.response.close();
        } catch (_) {
          /* The cancelled connection is intentionally abandoned. */
        }
      });
      addTearDown(subscription.cancel);
      final bridge = NativeCoreBridge.discover(
        paths: PortablePaths.discover(root: scratch.path),
        libraryPath: library.path,
      );
      const id = 'org.wallpaper.processor.story-translation';
      await bridge.request('sources', {
        'command': 'install_plugin',
        'package': package.path,
        'id': id,
        'version': '0.2.0',
      });
      final traced = TraceBridge(bridge);
      final service = StoryTranslationService(
        traced,
        selectionDelay: const Duration(days: 1),
      );
      addTearDown(service.dispose);
      await service.load();
      expect(service.enabled, false);
      expect(calls, isEmpty);
      await service.configure(
        id,
        configuration: StoryTranslationConfiguration(
          endpoint: 'http://127.0.0.1:${server.port}/v1',
          model: 'fixture-only-model',
        ),
        secret: 'dummy-fixture-key',
      );
      final probe = await service.probe(id);
      expect(probe['selected_model_available'], true);
      expect(calls, ['/v1/models']);
      service.setStory(
        text: 'A chapel above the waves. © Jane',
        targetLanguage: 'zh-Hant',
        sourceLanguage: 'en',
      );
      await service.configure(id, enabled: true);
      await service.translateCurrent();
      expect(service.error, isNull);
      expect(service.result!.cacheHit, false);
      expect(service.result!.original, 'A chapel above the waves. © Jane');
      expect(service.displayText, startsWith('fixture zh-Hant:'));
      expect(auth, everyElement('Bearer dummy-fixture-key'));
      expect(
        bodies.single.keys,
        unorderedEquals([
          'model',
          'temperature',
          'stream',
          'max_tokens',
          'messages',
        ]),
      );
      expect(jsonEncode(bodies.single), isNot(contains('dummy-fixture-key')));
      final count = bodies.length;
      await service.translateCurrent();
      expect(service.result!.cacheHit, true);
      expect(bodies.length, count);
      service.setStory(
        text: service.original,
        targetLanguage: 'ja',
        sourceLanguage: 'en',
      );
      await service.translateCurrent();
      expect(service.result!.cacheHit, false);
      expect(bodies.length, count + 1);
      service.setShowOriginal(true);
      expect(service.displayText, 'A chapel above the waves. © Jane');
      final files = Directory(
        '${scratch.path}/cache/thumbnails/story-translations',
      ).listSync().whereType<File>();
      expect(files.length, 2);
      expect(Directory('${scratch.path}/library').existsSync(), false);
      final changedConfig = StoryTranslationConfiguration(
        endpoint: 'http://127.0.0.1:${server.port}/v1',
        model: 'changed-fixture-model',
      );
      await service.configure(id, configuration: changedConfig);
      await service.translateCurrent();
      expect(service.result!.cacheHit, false);
      expect(bodies.length, count + 2);
      await service.configure(id, configuration: changedConfig);
      await service.translateCurrent();
      expect(service.result!.cacheHit, true);
      expect(bodies.length, count + 2);
      await service.configure(id, secret: 'replacement-fixture-key');
      await service.translateCurrent();
      expect(service.result!.cacheHit, false);
      expect(auth.last, 'Bearer replacement-fixture-key');
      final cacheText =
          Directory('${scratch.path}/cache/thumbnails/story-translations')
              .listSync()
              .whereType<File>()
              .map((file) => file.readAsStringSync())
              .join();
      expect(cacheText, isNot(contains('fixture-key')));
      held = Completer<void>();
      arrived = Completer<void>();
      service.setStory(text: 'cancellation fixture only', targetLanguage: 'de');
      final task = service.translateCurrent();
      await arrived.future.timeout(const Duration(seconds: 8));
      await service.cancel().timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          throw StateError(
            traced.commands
                .where(
                  (v) =>
                      v.contains('cancel') ||
                      v.startsWith('start:translate') ||
                      v.startsWith('error:translate'),
                )
                .join('\n'),
          );
        },
      );
      await task;
      expect(service.result, isNull);
      expect(service.displayText, 'cancellation fixture only');
      held.complete();
      held = null;
      await service.configure(id, enabled: false);
      expect(
        service.plugins.single.configuration.model,
        'changed-fixture-model',
      );
      final before = calls.length;
      await service.translateCurrent();
      expect(calls.length, before);
      final listed =
          await bridge.request('story_translation', {'command': 'list'}) as Map;
      expect(jsonEncode(listed), isNot(contains('dummy-fixture-key')));
    },
    skip: !library.existsSync() || !package.existsSync()
        ? 'Build the debug native bridge and four-file translation package to run this real transport test'
        : false,
  );
}
