import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/portable_log_service.dart';

void main() {
  late Directory root;
  late PortablePaths paths;

  setUp(() {
    root = Directory.systemTemp.createTempSync('still-log-');
    paths = PortablePaths.discover(root: root.path);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test(
    'writes structured logs and redacts paths, tokens and URL secrets',
    () async {
      final service = PortableLogService(paths: paths);
      await service.write(
        level: StillLogLevel.error,
        component: 'Sync Service',
        event: 'request failed',
        message:
            'read ${paths.root}/sync/state.json with Bearer abc.def.ghi at '
            'https://cloud.invalid/pull?client_secret=hunter2&cursor=4',
        data: const {'accessToken': 'must-not-leak', 'status': 401},
      );

      final file = File('${paths.logs}${Platform.pathSeparator}still.jsonl');
      final text = await file.readAsString();
      expect(text, isNot(contains(paths.root)));
      expect(text, isNot(contains('abc.def.ghi')));
      expect(text, isNot(contains('hunter2')));
      expect(text, isNot(contains('must-not-leak')));
      expect(text, contains('<still-data>'));
      expect(text, contains('<redacted>'));

      final document = jsonDecode(text.trim()) as Map;
      expect(document['component'], 'sync_service');
      expect(document['event'], 'request_failed');
      expect((document['data'] as Map)['status'], 401);
    },
  );

  test('rotates bounded files and returns only valid recent events', () async {
    final service = PortableLogService(
      paths: paths,
      maximumBytes: 180,
      maximumArchives: 2,
      clock: () => DateTime.utc(2026, 8, 5),
    );
    for (var index = 0; index < 8; index++) {
      await service.write(
        level: StillLogLevel.info,
        component: 'test',
        event: 'entry_$index',
        data: {'index': index, 'padding': 'x' * 48},
      );
    }

    expect(
      await File('${paths.logs}${Platform.pathSeparator}still.jsonl').exists(),
      isTrue,
    );
    expect(
      await File('${paths.logs}${Platform.pathSeparator}still.1.jsonl')
          .exists(),
      isTrue,
    );
    expect(
      await File('${paths.logs}${Platform.pathSeparator}still.2.jsonl')
          .exists(),
      isTrue,
    );
    expect(
      await File('${paths.logs}${Platform.pathSeparator}still.3.jsonl')
          .exists(),
      isFalse,
    );
    final recent = await service.recent(limit: 2);
    expect(recent, isNotEmpty);
    expect(recent.length, lessThanOrEqualTo(2));
  });
}
