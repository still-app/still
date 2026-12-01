import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/directory_monitor.dart';

void main() {
  test('native directory watches observe nested changes and reconnect after recreation', () async {
    final root = await Directory.systemTemp.createTemp('still-folder-watch-');
    final nested = Directory('${root.path}/nested');
    await nested.create();
    final image = File('${nested.path}/image.png');
    Completer<void>? observed;
    var expected = 'missing';
    final errors = <Object>[];
    final monitor = DirectoryMonitor(
      onError: errors.add,
      onChanged: (_) async {
        final value = await image.exists()
            ? await image.readAsString()
            : 'missing';
        if (value == expected && observed?.isCompleted == false)
          observed!.complete();
      },
    );
    addTearDown(() async {
      monitor.dispose();
      if (await root.exists()) await root.delete(recursive: true);
    });
    observed = Completer<void>();
    await monitor.update({root.path});
    await observed.future.timeout(const Duration(seconds: 10));
    Future<void> expectChange(
      String next,
      Future<void> Function() action,
    ) async {
      expected = next;
      observed = Completer<void>();
      await action();
      await observed!.future.timeout(const Duration(seconds: 10));
    }

    await expectChange('first', () async {
      await image.writeAsString('first');
    });
    await expectChange('replacement', () async {
      await image.writeAsString('replacement');
    });
    await expectChange('missing', () async {
      await nested.delete(recursive: true);
    });
    await nested.create();
    await expectChange('recreated', () async {
      await image.writeAsString('recreated');
    });
    expect(errors, isEmpty);
  });
}
