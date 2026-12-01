import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/story_translation_service.dart';

class Bridge implements CoreBridge {
  bool enabled = false, hold = false;
  final calls = <Map<String, Object?>>[];
  final pending = <Completer<Map>>[];
  @override
  bool get available => true;
  Map reply(Map args) => {
    'original': args['text'],
    'translated': 'translated ${args['text']}',
    'target_language': args['target_language'],
    'plugin_id': 'community.translate',
    'execution': 'local_service',
    'cache_hit': false,
  };
  @override
  Future<Object?> request(
    String op, [
    Map<String, Object?> args = const {},
  ]) async {
    expect(op, 'story_translation');
    calls.add(Map.of(args));
    switch (args['command']) {
      case 'list':
        return {
          'active_plugin_id': enabled ? 'community.translate' : null,
          'plugins': [
            {
              'descriptor': {
                'manifest': {
                  'id': 'community.translate',
                  'name': 'Translator',
                  'version': '1.0.0',
                },
              },
              'config': {
                'execution': 'local_service',
                'endpoint': 'http://127.0.0.1:1234/v1',
                'model': 'local',
              },
              'enabled': enabled,
              'has_secret': false,
            },
          ],
        };
      case 'configure':
        if (args['enabled'] is bool) enabled = args['enabled'] as bool;
        return null;
      case 'translate':
        if (hold) {
          final done = Completer<Map>();
          pending.add(done);
          return done.future;
        }
        return reply(args);
      case 'cancel':
        return {'cancelled': pending.isNotEmpty};
    }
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
  test('disabled plugin is passive; enabling translates current source and original toggle is lossless', () async {
    final bridge = Bridge();
    final service = StoryTranslationService(
      bridge,
      selectionDelay: const Duration(days: 1),
    );
    addTearDown(service.dispose);
    await service.load();
    service.setStory(text: 'A chapel © Jane', targetLanguage: 'zh');
    expect(service.displayText, 'A chapel © Jane');
    expect(bridge.calls.where((v) => v['command'] == 'translate'), isEmpty);
    await service.configure('community.translate', enabled: true);
    await service.translateCurrent();
    expect(service.displayText, 'translated A chapel © Jane');
    service.setShowOriginal(true);
    expect(service.displayText, 'A chapel © Jane');
    service.setShowOriginal(false);
    expect(service.hasTranslation, true);
  });
  test('stale selected-story response cannot replace the newer source or translation', () async {
    final bridge = Bridge()
      ..enabled = true
      ..hold = true;
    final service = StoryTranslationService(
      bridge,
      selectionDelay: const Duration(days: 1),
    );
    addTearDown(service.dispose);
    await service.load();
    service.setStory(text: 'old', targetLanguage: 'zh');
    final old = service.translateCurrent();
    await until(() => bridge.pending.isNotEmpty);
    final oldArgs = bridge.calls.lastWhere((v) => v['command'] == 'translate');
    service.setStory(text: 'new', targetLanguage: 'ja');
    final next = service.translateCurrent();
    await until(() => bridge.calls.any((v) => v['command'] == 'cancel'));
    expect(service.displayText, 'new');
    bridge.hold = false;
    bridge.pending.single.complete(bridge.reply(oldArgs));
    await old;
    await next;
    expect(service.displayText, 'translated new');
    expect(service.result!.targetLanguage, 'ja');
  });
  test('disable drains cancellation, keeps configuration and original; suspended/disposed services stay passive', () async {
    final bridge = Bridge()
      ..enabled = true
      ..hold = true;
    final service = StoryTranslationService(
      bridge,
      selectionDelay: const Duration(days: 1),
    );
    await service.load();
    service.setStory(text: 'keep this source', targetLanguage: 'fr');
    final task = service.translateCurrent();
    await until(() => bridge.pending.isNotEmpty);
    var disabled = false;
    final disabling = service
        .configure('community.translate', enabled: false)
        .then((_) => disabled = true);
    await until(() => bridge.calls.any((v) => v['command'] == 'cancel'));
    expect(disabled, false);
    bridge.pending.single.completeError(StateError('cancelled'));
    await task;
    await disabling;
    expect(service.enabled, false);
    expect(service.displayText, 'keep this source');
    expect(service.plugins.single.configuration.model, 'local');
    expect(service.error, isNull);
    await service.suspend();
    await expectLater(
      service.configure('community.translate', enabled: true),
      throwsStateError,
    );
    service.dispose();
    final count = bridge.calls.length;
    service.resume();
    service.setStory(text: 'disposed', targetLanguage: 'en');
    await service.translateCurrent();
    expect(bridge.calls.length, count);
  });
}
