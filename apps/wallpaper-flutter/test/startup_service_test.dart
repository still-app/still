import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/startup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.still.app/window');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'isLaunchAtStartupEnabled' ? true : null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'startup reads and writes the resolved root alongside its enabled state',
    () async {
      final root = Directory('${Directory.systemTemp.path}/a folder/中文 %')
          .absolute
          .path;
      final service = NativeStartupService(dataRoot: root);
      expect(await service.isEnabled(), true);
      await service.setEnabled(true);
      await service.setEnabled(false);
      expect(calls.map((call) => call.method), [
        'isLaunchAtStartupEnabled',
        'setLaunchAtStartupEnabled',
        'setLaunchAtStartupEnabled',
      ]);
      expect(calls[0].arguments, {'dataRoot': root});
      expect(calls[1].arguments, {'enabled': true, 'dataRoot': root});
      expect(calls[2].arguments, {'enabled': false, 'dataRoot': root});
    },
  );
  test(
    'relative roots are rejected without contacting the native host',
    () async {
      const service = NativeStartupService(dataRoot: 'relative');
      await expectLater(service.isEnabled(), throwsArgumentError);
      expect(() => service.setEnabled(true), throwsArgumentError);
      expect(calls, isEmpty);
    },
  );
}
