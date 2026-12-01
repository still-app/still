import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/services/story_translation_service.dart';
import 'package:still_desktop/widgets/story_translation_settings.dart';

import 'story_translation_service_test.dart' as fixture;

class PanelBridge extends fixture.Bridge {
  bool failSave = false;
  @override
  Future<Object?> request(String op, [Map<String, Object?> args = const {}]) {
    if (args['command'] == 'configure' && failSave)
      return Future.error(StateError('fixture save failed'));
    if (args['command'] == 'probe') {
      calls.add(Map.of(args));
      return Future.value({
        'models': ['local-test-model'],
        'selected_model_available': false,
        'execution': 'local_service',
      });
    }
    return super.request(op, args);
  }
}

void main() {
  testWidgets(
    'closing a plugin card preserves unsaved fields and credentials',
    (tester) async {
      final bridge = PanelBridge();
      final service = StoryTranslationService(bridge);
      addTearDown(service.dispose);
      Widget panel() => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StoryTranslationSettings(service: service),
          ),
        ),
      );
      await tester.pumpWidget(panel());
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'http://localhost:5555/v1');
      await tester.enterText(fields.at(1), 'unsaved-model');
      await tester.enterText(fields.at(2), 'unsaved-secret');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(panel());
      await tester.pumpAndSettle();
      final restored = tester.widgetList<TextField>(fields).toList();
      expect(restored[0].controller!.text, 'http://localhost:5555/v1');
      expect(restored[1].controller!.text, 'unsaved-model');
      expect(restored[2].controller!.text, 'unsaved-secret');
      expect(
        bridge.calls.where((call) => call['command'] == 'configure'),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'narrow preparation UI checks model list without submitting a story',
    (tester) async {
      tester.view.physicalSize = const Size(340, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bridge = PanelBridge();
      final service = StoryTranslationService(bridge);
      addTearDown(service.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StoryTranslationSettings(service: service),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('This computer · model service'), findsOneWidget);
      await tester.ensureVisible(find.text('Check connection and models'));
      await tester.tap(find.text('Check connection and models'));
      await tester.pumpAndSettle();
      expect(bridge.calls.any((v) => v['command'] == 'probe'), true);
      expect(bridge.calls.where((v) => v['command'] == 'translate'), isEmpty);
      expect(find.text('Models returned by this service'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'failed configuration save leaves its error visible and does not claim success',
    (tester) async {
      final bridge = PanelBridge()..failSave = true;
      final service = StoryTranslationService(bridge);
      addTearDown(service.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StoryTranslationSettings(service: service),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.textContaining('fixture save failed'), findsOneWidget);
      expect(find.text('Configuration saved'), findsNothing);
      expect(service.enabled, false);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
