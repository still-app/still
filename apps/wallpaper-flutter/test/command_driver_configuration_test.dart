import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/services/command_driver_configuration_service.dart';
import 'package:still_desktop/widgets/command_driver_configuration_panel.dart';

void main() {
  late Directory scratch;
  late CommandDriverConfigurationService service;
  Map<String, Object?> command() => {
    'schemaVersion': 1,
    'mode': 'command',
    'command': {
      'executable': 'feh',
      'arguments': ['--bg-fill', '{image}', "literal ' 空格", ''],
      'placements': ['fill'],
      'perDisplay': false,
      'timeoutSeconds': 10,
    },
  };
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('still-command-config-');
    service = CommandDriverConfigurationService(
      dataDirectory: Directory('${scratch.path}/data'),
      schemaFile: File(
        '../../platform-drivers/linux/configuration.schema.json',
      ),
      templatesFile: File(
        '../../platform-drivers/linux/command-templates.json',
      ),
    );
  });
  tearDown(() async => scratch.delete(recursive: true));

  test('templates are executable configurations; saving preserves argv and privacy', () async {
    expect(await service.load(), {'schemaVersion': 1, 'mode': 'auto'});
    final templates = await service.loadTemplates();
    expect(
      templates.map((item) => item.id),
      containsAll(['feh', 'xwallpaper', 'nitrogen']),
    );
    for (final item in templates) {
      CommandDriverConfigurationService.validate(item.configuration);
    }
    await service.save(command());
    expect(await service.load(), command());
    expect(await service.dataDirectory.list().length, 1);
    if (!Platform.isWindows) {
      expect((await service.configurationFile.stat()).mode & 0x1ff, 0x180);
      expect((await service.dataDirectory.stat()).mode & 0x1ff, 0x1c0);
    }
  });

  test('external modifications and malformed saved fields require reload or explicit reset', () async {
    await service.load();
    await service.configurationFile.writeAsString('{"external":true}');
    await expectLater(service.save(command()), throwsFormatException);
    await expectLater(service.load(), throwsFormatException);
    await service.save({'schemaVersion': 1, 'mode': 'auto'});
    expect(await service.load(), {'schemaVersion': 1, 'mode': 'auto'});
    await service.configurationFile.writeAsString(
      jsonEncode({'schemaVersion': 1, 'mode': 'command', 'command': 'invalid'}),
    );
    await expectLater(service.load(), throwsFormatException);
  });

  test('capability and placeholder mistakes are rejected before execution', () {
    for (final arguments in [
      ['{{image}}'],
      ['{unknown}', '{image}'],
      ['{image'],
      ['{image}', '}'],
    ]) {
      final value = command();
      (value['command']! as Map)['arguments'] = arguments;
      expect(
        () => CommandDriverConfigurationService.validate(value),
        throwsFormatException,
      );
    }
    final value = command();
    (value['command']! as Map)['perDisplay'] = true;
    expect(
      () => CommandDriverConfigurationService.validate(value),
      throwsFormatException,
    );
    (value['command']! as Map)['arguments'] = [
      '{image}',
      '{display}',
      '{{literal}}',
    ];
    CommandDriverConfigurationService.validate(value);
    value['query'] = {
      'executable': 'query',
      'arguments': <String>[],
      'format': 'path',
    };
    expect(
      () => CommandDriverConfigurationService.validate(value),
      throwsFormatException,
    );
    (value['query']! as Map)['format'] = 'path_map';
    CommandDriverConfigurationService.validate(value);
  });

  Future<void> pumpPanel(
    WidgetTester tester, {
    required Future<void> Function(Map<String, Object?>) save,
    required Future<DriverCommandTestResult> Function(Map<String, Object?>) run,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: CommandDriverConfigurationPanel(
              service: service,
              onSave: save,
              onTest: run,
            ),
          ),
        ),
      ),
    );
    for (var attempt = 0; attempt < 30; attempt++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      if (find
          .byKey(const ValueKey('driver-command-mode'))
          .evaluate()
          .isNotEmpty)
        break;
    }
    await tester.pumpAndSettle();
  }

  testWidgets(
    'custom command requires explicit confirmation and edits revoke it',
    (tester) async {
      var calls = 0;
      await pumpPanel(
        tester,
        save: (_) async {},
        run: (_) async {
          calls++;
          return const DriverCommandTestResult(
            success: true,
            message: 'Command completed',
          );
        },
      );
      await tester.tap(find.byKey(const ValueKey('driver-command-mode')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('wallpaper-program-1')),
        'feh',
      );
      final test = find.byKey(const ValueKey('test-driver-command'));
      expect(tester.widget<OutlinedButton>(test).onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('driver-command-confirm')));
      await tester.pump();
      expect(tester.widget<OutlinedButton>(test).onPressed, isNotNull);
      await tester.tap(test);
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('Command completed'), findsOneWidget);
      expect(
        find.textContaining('native wallpaper state was not verified'),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('wallpaper-program-1')),
        'xwallpaper',
      );
      await tester.pump();
      expect(tester.widget<OutlinedButton>(test).onPressed, isNull);
    },
  );

  testWidgets(
    'saved configuration preserves literal argv for host callback and reports failures',
    (tester) async {
      await tester.runAsync(() async {
        await service.load();
        await service.save(command());
      });
      Map<String, Object?>? received;
      await pumpPanel(
        tester,
        save: (_) async {},
        run: (draft) async {
          received = draft;
          throw StateError('Fixture program exited 7');
        },
      );
      await tester.tap(find.byKey(const ValueKey('test-driver-command')));
      await tester.pumpAndSettle();
      expect(received, command());
      expect(find.textContaining('Fixture program exited 7'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
