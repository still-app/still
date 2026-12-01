import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/automation_configuration_files.dart';
import 'package:still_desktop/services/window_control.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.still.app/window');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  late File canonical;
  late NativeAutomationConfigurationFiles files;
  late List<MethodCall> calls;
  String? chosen;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('still-config-files-');
    canonical = File('${directory.path}/automation.json');
    await canonical.writeAsString('{"enabled":false}');
    files = NativeAutomationConfigurationFiles(canonicalPath: canonical.path);
    calls = [];
    chosen = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return chosen;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  test(
    'native cancellation returns null and supplies JSON dialog options',
    () async {
      expect(await files.importJson(title: 'Import'), isNull);
      expect(await files.exportJson('{}', title: 'Export'), isNull);
      expect(calls[0].method, 'pickFile');
      expect(calls[0].arguments, {
        'extensions': ['json'],
        'title': 'Import',
      });
      expect(calls[1].method, 'saveFile');
      expect(calls[1].arguments, {
        'suggestedName': 'automation.json',
        'extensions': ['json'],
        'title': 'Export',
      });
    },
  );

  test('imports exact UTF-8 text without changing the active file', () async {
    final file = File('${directory.path}/import.json');
    const source = '{\n  "description": "海浪", "rules": []\n}\n';
    await file.writeAsString(source, encoding: utf8);
    chosen = file.path;
    final imported = await files.importJson(title: 'Import');
    expect(imported!.path, file.path);
    expect(imported.text, source);
    expect(await canonical.readAsString(), '{"enabled":false}');
  });

  test('rejects oversized, malformed UTF-8 and nonobject imports', () async {
    final file = File('${directory.path}/invalid.json');
    chosen = file.path;
    await file.writeAsBytes(List.filled(maximumAutomationFileBytes + 1, 32));
    await expectLater(
      files.importJson(title: 'Import'),
      throwsA(
        isA<AutomationConfigurationFileException>().having(
          (error) => error.code,
          'code',
          'file_too_large',
        ),
      ),
    );
    await file.writeAsBytes([0xff]);
    await expectLater(files.importJson(title: 'Import'), throwsFormatException);
    await file.writeAsString('[]');
    await expectLater(
      files.importJson(title: 'Import'),
      throwsA(
        isA<AutomationConfigurationFileException>().having(
          (error) => error.code,
          'code',
          'json_object_required',
        ),
      ),
    );
  });

  test('export refuses the active file and preserves its contents', () async {
    chosen = canonical.path;
    await expectLater(
      files.exportJson('{"enabled":true}', title: 'Export'),
      throwsA(
        isA<AutomationConfigurationFileException>().having(
          (error) => error.code,
          'code',
          'canonical_export_forbidden',
        ),
      ),
    );
    expect(await canonical.readAsString(), '{"enabled":false}');
  });

  test('export replaces a chosen file and removes temporary files', () async {
    final target = File('${directory.path}/export.json');
    await target.writeAsString('previous');
    chosen = target.path;
    const source = '{broken draft';
    expect(await files.exportJson(source, title: 'Export'), target.path);
    expect(await target.readAsString(), source);
    expect(await canonical.readAsString(), '{"enabled":false}');
    expect((await directory.list().toList()).whereType<Directory>(), isEmpty);
  });

  test('invalid picker arguments are rejected before calling native code', () {
    expect(
      () => WindowControl.pickFile(extensions: ['.json']),
      throwsArgumentError,
    );
    expect(
      () => WindowControl.saveFile(suggestedName: '../automation.json'),
      throwsArgumentError,
    );
    expect(calls, isEmpty);
  });
}
