import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/widgets/plugin_number_collection.dart';

void main() {
  testWidgets(
    'search and batches preserve hidden weights and disabled-source preferences',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var values = <String, Object?>{'removed': 9, 'instance-58': 3};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StatefulBuilder(
                builder: (context, setState) => PluginNumberCollection(
                  items: [
                    for (var i = 0; i < 60; i++)
                      {
                        'id': 'instance-$i',
                        'label': 'Source $i',
                        'enabled': i != 58,
                      },
                  ],
                  values: values,
                  minimum: 1,
                  maximum: 10,
                  defaultValue: 1,
                  enabled: true,
                  label: 'Frequency',
                  onChanged: (next) => setState(() => values = next),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byType(Slider), findsNWidgets(50));
      expect(find.text('Source 58'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'Source 58');
      await tester.pump();
      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('Disabled · preference kept'), findsOneWidget);
      final slider = tester.widget<Slider>(find.byType(Slider));
      expect(slider.onChanged, isNotNull);
      slider.onChanged!(7);
      await tester.pump();
      expect(values, {'removed': 9, 'instance-58': 7});
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'large numeric range rejects invalid entries and commits an integer',
    (tester) async {
      final updates = <Map<String, Object?>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginNumberCollection(
              items: const [
                {'id': 'one', 'label': 'My source', 'enabled': true},
              ],
              values: const {'kept': 3},
              minimum: 1,
              maximum: 1000,
              defaultValue: 10,
              enabled: true,
              label: 'Frequency',
              onChanged: updates.add,
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), '1001');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(updates, isEmpty);
      expect(find.text('Enter an integer from 1 to 1000'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '42');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(updates.last, {'kept': 3, 'one': 42});
      expect(find.text('Enter an integer from 1 to 1000'), findsNothing);
    },
  );
}
