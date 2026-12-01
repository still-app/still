import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/theme/still_design_system.dart';
import 'package:still_desktop/widgets/material_shell.dart';
import 'package:still_desktop/widgets/still_form_action.dart';

import 'support/ui_test_app.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('all standard button surfaces match in $brightness', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: StillTheme.build(brightness),
          home: Scaffold(
            body: Row(
              children: [
                FilledButton(onPressed: () {}, child: const Text('Apply')),
                OutlinedButton.icon(
                  onPressed: () {},
                  icon: const Icon(Icons.radar),
                  label: const Text('Detect'),
                ),
                TextButton(onPressed: () {}, child: const Text('Cancel')),
                IconButton(onPressed: () {}, icon: const Icon(Icons.refresh)),
              ],
            ),
          ),
        ),
      );
      for (final type in [
        FilledButton,
        OutlinedButton,
        TextButton,
        IconButton,
      ]) {
        expect(
          tester.getSize(find.byType(type)).height,
          40,
          reason: '$type visible height',
        );
      }
    });

    testWidgets(
      'labelled fields, select and adjacent actions align in $brightness',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: StillTheme.build(brightness),
            home: Scaffold(
              body: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(
                    width: 150,
                    child: TextField(
                      decoration: InputDecoration(labelText: 'Custom interval'),
                    ),
                  ),
                  SizedBox(
                    width: 150,
                    child: DropdownButtonFormField<int>(
                      initialValue: 1,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Unit'),
                      items: const [
                        DropdownMenuItem(value: 1, child: Text('Seconds')),
                      ],
                      onChanged: (_) {},
                    ),
                  ),
                  StillFormAction(
                    child: FilledButton(
                      onPressed: () {},
                      child: const Text('Apply'),
                    ),
                  ),
                  StillFormAction(
                    child: OutlinedButton(
                      onPressed: () {},
                      child: const Text('Detect'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        Rect container(Finder child) {
          final box = InputDecorator.containerOf(tester.element(child))!;
          return box.localToGlobal(Offset.zero) & box.size;
        }

        final surfaces = [
          container(find.byType(EditableText)),
          container(find.text('Seconds').first),
          tester.getRect(find.byType(FilledButton)),
          tester.getRect(find.byType(OutlinedButton)),
        ];
        for (final surface in surfaces) {
          expect(surface.height, 48);
          expect(surface.top, surfaces.first.top);
        }
      },
    );

    testWidgets('filter selection never changes chip size in $brightness', (
      tester,
    ) async {
      var selected = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: StillTheme.build(brightness),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Align(
                alignment: Alignment.topLeft,
                child: FilterChip(
                  avatar: const SizedBox.square(dimension: 20),
                  label: const Text('Favorites'),
                  selected: selected,
                  onSelected: (value) => setState(() => selected = value),
                ),
              ),
            ),
          ),
        ),
      );
      final before = tester.getSize(find.byType(FilterChip));
      await tester.tap(find.byType(FilterChip));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(FilterChip)), before);
      expect(before.height, 40);
    });
  }

  for (final locale in ['en', 'zh']) {
    testWidgets(
      'real automation presets and form keep consistent geometry in $locale',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          testApp(
            repository: MemoryAppStateRepository(
              settings: PersistedAppSettings(locale: locale),
            ),
          ),
        );
        await waitForAutomation(tester);
        final state = tester
            .widget<MaterialStillShell>(find.byType(MaterialStillShell))
            .state;
        state.selectSection(AppSection.rotation);
        await tester.pumpAndSettle();
        final presets = [
          for (final seconds in [10, 30, 60, 300])
            find.byKey(ValueKey('rotation-preset-$seconds')),
        ];
        final size = tester.getSize(presets.first);
        for (final preset in presets) {
          expect(tester.getSize(preset), size);
          expect(size.height, 40);
        }
        await tester.tap(presets.last);
        await tester.pumpAndSettle();
        for (final preset in presets) {
          expect(
            tester.getSize(preset),
            size,
            reason: 'selection must not move adjacent presets',
          );
        }
        final field = find.byKey(const ValueKey('custom-rotation-interval'));
        final action = find.byKey(const ValueKey('apply-custom-rotation'));
        final fieldBox = InputDecorator.containerOf(
          tester.element(
            find.descendant(of: field, matching: find.byType(EditableText)),
          ),
        )!;
        final fieldRect = fieldBox.localToGlobal(Offset.zero) & fieldBox.size;
        final actionRect = tester.getRect(action);
        expect(actionRect.height, fieldRect.height);
        expect(actionRect.top, fieldRect.top);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }
}
