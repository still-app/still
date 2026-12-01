import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/portable_data_service.dart';

const _writer = r'''
import json, sqlite3, sys
connection = sqlite3.connect(sys.argv[1], timeout=0.25)
connection.execute('SELECT COUNT(*) FROM settings').fetchone()
if sys.argv[2] == 'hold':
    connection.execute('BEGIN IMMEDIATE')
    connection.execute("INSERT INTO settings(key,value,updated_at) VALUES('external.writer','kept','2030-01-01')")
print('ready', flush=True)
for line in sys.stdin:
    command = line.strip()
    if command == 'commit':
        try:
            if sys.argv[2] != 'hold':
                connection.execute("INSERT INTO settings(key,value,updated_at) VALUES('external.writer','kept','2030-01-01')")
            connection.commit()
            print('committed', flush=True)
        except sqlite3.Error as error:
            print('error:' + str(error), flush=True)
    elif command == 'read':
        print(json.dumps(connection.execute("SELECT value FROM settings WHERE key='restore.marker'").fetchone()), flush=True)
    elif command == 'quit':
        break
connection.close()
''';

class _ExternalWriter {
  _ExternalWriter(this.process, this.output);
  final Process process;
  final StreamIterator<String> output;
  Future<String> next() async {
    if (!await output.moveNext().timeout(const Duration(seconds: 15))) {
      throw StateError('External SQLite process ended before responding');
    }
    return output.current;
  }

  Future<String> send(String command) {
    process.stdin.writeln(command);
    return next();
  }

  Future<void> close() async {
    process.stdin.writeln('quit');
    await process.stdin.close();
    try {
      await process.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      process.kill();
    }
    await output.cancel();
  }
}

Future<_ExternalWriter> _openWriter(
  String database, {
  bool held = false,
}) async {
  String? python;
  for (final executable
      in Platform.isWindows ? ['python', 'python3'] : ['python3', 'python']) {
    try {
      final result = await Process.run(executable, [
        '-c',
        'import sqlite3; print("ok")',
      ]);
      if (result.exitCode == 0 && result.stdout.toString().trim() == 'ok') {
        python = executable;
        break;
      }
    } on ProcessException {
      continue;
    }
  }
  if (python == null)
    throw StateError(
      'Python 3 with sqlite3 is required for the external-process restore regression',
    );
  final process = await Process.start(python, [
    '-u',
    '-c',
    _writer,
    database,
    held ? 'hold' : 'idle',
  ]);
  final stderr = StringBuffer();
  process.stderr.transform(utf8.decoder).listen(stderr.write);
  final writer = _ExternalWriter(
    process,
    StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    ),
  );
  try {
    expect(await writer.next(), 'ready', reason: stderr.toString());
  } catch (_) {
    process.kill();
    rethrow;
  }
  return writer;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final libraryName = Platform.isWindows
      ? 'wallpaper_flutter_bridge.dll'
      : Platform.isMacOS
      ? 'libwallpaper_flutter_bridge.dylib'
      : 'libwallpaper_flutter_bridge.so';
  final library = File(
    Platform.environment['STILL_TEST_CORE_LIBRARY'] ??
        '${Directory.current.parent.parent.path}${Platform.pathSeparator}target${Platform.pathSeparator}debug${Platform.pathSeparator}$libraryName',
  );

  for (final held in [false, true]) {
    test(
      held
          ? 'active external writer makes restore fail busy and metadata rolls back'
          : 'an external connection opened before restore commits visibly to the restored database',
      () async {
        if (!library.existsSync()) {
          markTestSkipped('Build wallpaper-flutter-bridge before this test');
          return;
        }
        final directory = await Directory.systemTemp.createTemp(
          'still-restore-live-sqlite-',
        );
        final paths = PortablePaths.discover(root: directory.path);
        final core = NativeCoreBridge.discover(
          paths: paths,
          libraryPath: library.path,
        );
        final service = PortableDataService(paths: paths, coreBridge: core);
        _ExternalWriter? writer;
        addTearDown(() async {
          await writer?.close();
          await directory.delete(recursive: true);
        });
        await core.request('set_setting', {
          'key': 'restore.marker',
          'value': 'saved',
        });
        await File(paths.stateFile).writeAsString('saved-state');
        final backup = await service.createBackup();
        await core.request('set_setting', {
          'key': 'restore.marker',
          'value': 'current',
        });
        await File(paths.stateFile).writeAsString('current-state');
        writer = await _openWriter(
          '${paths.root}${Platform.pathSeparator}wallpaper.db',
          held: held,
        );
        expect(await writer.send('read'), '["current"]');

        if (held) {
          await expectLater(
            service.restoreBackup(backup.path),
            throwsA(
              predicate((Object error) => error.toString().contains('busy')),
            ),
          );
          expect(await File(paths.stateFile).readAsString(), 'current-state');
          expect(await writer.send('read'), '["current"]');
        } else {
          await service.restoreBackup(backup.path);
          expect(await File(paths.stateFile).readAsString(), 'saved-state');
          expect(
            await core.request('get_setting', {'key': 'restore.marker'}),
            'saved',
          );
          expect(
            await writer.send('read'),
            '["saved"]',
            reason: 'The pre-existing connection must see the restored live DB, not an unlinked old inode',
          );
        }
        expect(await writer.send('commit'), 'committed');
        expect(
          await core.request('get_setting', {'key': 'restore.marker'}),
          held ? 'current' : 'saved',
        );
        expect(
          await core.request('get_setting', {'key': 'external.writer'}),
          'kept',
          reason: 'A successful external COMMIT must be visible at the current DB path',
        );
      },
      timeout: const Timeout(Duration(seconds: 45)),
    );
  }
}
