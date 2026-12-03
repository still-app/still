import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/private_storage.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/portable_data_service.dart';
import 'package:still_desktop/services/sync_service.dart';

class _AclWorker {
  _AclWorker._(
    this._process,
    this._socket,
    this._stdoutSub,
    this._stderrSub,
    this._output,
  ) {
    _socketSub = _socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (_waiters.isNotEmpty) {
              _waiters.removeFirst().complete(line);
            } else {
              _buffered.addLast(line);
            }
          },
          onError: (Object error, StackTrace stack) {
            while (_waiters.isNotEmpty) {
              _waiters.removeFirst().completeError(error, stack);
            }
          },
          onDone: () {
            final err = StateError(
              'private_acl.ps1 -BatchPort exited unexpectedly. output:\n${_output.toString()}',
            );
            while (_waiters.isNotEmpty) {
              _waiters.removeFirst().completeError(err);
            }
          },
        );
  }

  final Process _process;
  final Socket _socket;
  late final StreamSubscription<String> _socketSub;
  final StreamSubscription<String> _stdoutSub;
  final StreamSubscription<String> _stderrSub;
  final Queue<String> _buffered = Queue<String>();
  final Queue<Completer<String>> _waiters = Queue<Completer<String>>();
  final StringBuffer _output;
  Future<void> _tail = Future.value();

  static Future<_AclWorker> start() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final acceptFuture = server.first;
    final process = await Process.start('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      '../../scripts/test-support/private_acl.ps1',
      '-BatchPort',
      '${server.port}',
    ]);
    await process.stdin.close();
    final output = StringBuffer();
    final stdoutSub = process.stdout
        .transform(utf8.decoder)
        .listen(output.write);
    final stderrSub = process.stderr
        .transform(utf8.decoder)
        .listen(output.write);
    try {
      final socket =
          await Future.any<Socket>([
            acceptFuture,
            process.exitCode.then(
              (code) => throw StateError(
                'private_acl.ps1 -BatchPort exited with code $code before connecting. output:\n${output.toString()}',
              ),
            ),
          ]).timeout(
            const Duration(seconds: 30),
            onTimeout: () => throw TimeoutException(
              'private_acl.ps1 -BatchPort did not connect in 30s. output:\n${output.toString()}',
            ),
          );
      return _AclWorker._(process, socket, stdoutSub, stderrSub, output);
    } catch (_) {
      await stdoutSub.cancel();
      await stderrSub.cancel();
      process.kill();
      rethrow;
    } finally {
      await server.close();
    }
  }

  Future<String> _nextLine(String mode, String path) {
    if (_buffered.isNotEmpty) {
      return Future.value(_buffered.removeFirst());
    }
    final waiter = Completer<String>();
    _waiters.addLast(waiter);
    return waiter.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        _waiters.remove(waiter);
        throw TimeoutException(
          'private_acl.ps1 -BatchPort timed out on $mode $path. output:\n${_output.toString()}',
        );
      },
    );
  }

  Future<Map<String, dynamic>> call(
    String mode,
    String path, {
    String? target,
  }) {
    final completer = Completer<Map<String, dynamic>>();
    _tail = _tail.then((_) async {
      try {
        final payload = jsonEncode({
          'mode': mode,
          'path': path,
          if (target != null) 'target': target,
        });
        _socket.add(utf8.encode('$payload\n'));
        await _socket.flush();
        final line = (await _nextLine(mode, path)).trim();
        completer.complete(
          line.isEmpty
              ? <String, dynamic>{}
              : jsonDecode(line) as Map<String, dynamic>,
        );
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  Future<void> close() async {
    await _tail;
    await _socket.close();
    await _socketSub.cancel();
    await _stdoutSub.cancel();
    await _stderrSub.cancel();
    await _process.exitCode;
  }
}

_AclWorker? _aclWorker;

Future<Map<String, dynamic>> _acl(
  String mode,
  String path, {
  String? target,
}) async {
  final worker = _aclWorker ??= await _AclWorker.start();
  return worker.call(mode, path, target: target);
}

Future<void> _private(String path) async {
  final actual = await _acl('inspect', path);
  expect(actual['outsider'], 'granted=0;error=5', reason: '$path: $actual');
  expect(actual['protected'], true, reason: '$path: $actual');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = File(
    Platform.environment['STILL_TEST_CORE_LIBRARY'] ??
        '../../target/debug/wallpaper_flutter_bridge.dll',
  ).absolute;
  late Directory scratch;
  tearDownAll(() async {
    await _aclWorker?.close();
    _aclWorker = null;
  });
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('still-private-acl-');
  });
  tearDown(() async {
    await scratch.delete(recursive: true);
  });

  test(
    'Windows session, device, new roots and restored fake credentials have private DACLs',
    () async {
      final parent = await _acl('share', scratch.path);
      // Exercise an explicitly selected, already shared root, not only a new root.
      final paths = PortablePaths.discover(root: scratch.path);
      await Directory(paths.permissions).create();
      await File(paths.syncSessionFile).writeAsString('FAKE-LEGACY-SESSION');
      expect(
        (await _acl('inspect', paths.syncSessionFile))['outsider'],
        'granted=1;error=0',
      );
      await paths.ensureLayout();
      await writePrivateText(paths.syncSessionFile, 'FAKE-SESSION');
      PortableOidcSyncService(paths: paths);
      final core = NativeCoreBridge.discover(
        paths: paths,
        libraryPath: library.path,
      );
      await core.request('set_setting', {
        'key': 'network.proxy_password',
        'value': 'FAKE-PASSWORD',
      });
      for (final path in [
        paths.syncSessionFile,
        paths.syncDeviceFile,
        '${paths.root}/wallpaper.db',
        '${paths.root}/.still-root.lock',
      ]) {
        await _private(path);
      }
      final sessionOwner = (await _acl(
        'inspect',
        paths.syncSessionFile,
      ))['owner'];
      final service = PortableDataService(paths: paths, coreBridge: core);
      final backup = await service.createBackup(
        includeCredentials: true,
        password: 'fake-isolated-password',
      );
      await writePrivateText(paths.syncSessionFile, 'FAKE-CHANGED');
      await service.restoreBackup(
        backup.path,
        password: 'fake-isolated-password',
      );
      expect(await File(paths.syncSessionFile).readAsString(), 'FAKE-SESSION');
      expect(
        await core.request('get_setting', {'key': 'network.proxy_password'}),
        'FAKE-PASSWORD',
      );
      for (final path in [
        paths.syncSessionFile,
        paths.syncDeviceFile,
        '${paths.root}/wallpaper.db',
      ]) {
        await _private(path);
      }
      expect(
        (await _acl('inspect', paths.syncSessionFile))['owner'],
        sessionOwner,
      );
      expect((await _acl('inspect', scratch.path))['sddl'], parent['sddl']);
      final fresh = '${scratch.path}/new/nested';
      await ensurePrivateDirectory(fresh, restrictExisting: false);
      await _private(fresh);
      expect((await _acl('inspect', scratch.path))['sddl'], parent['sddl']);
    },
    skip: !Platform.isWindows
        ? 'Windows DACL test'
        : !library.existsSync()
        ? 'Build the native debug bridge to run real ACL tests'
        : false,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'Windows private helpers reject junctions and hardlinks without changing outside ACL',
    () async {
      await _acl('share', scratch.path);
      final outside = await Directory('${scratch.path}/outside').create();
      final file = File('${outside.path}/secret');
      await file.writeAsString('FAKE-OUTSIDE');
      final before = await _acl('inspect', outside.path);
      final fileBefore = await _acl('inspect', file.path);
      final junction = '${scratch.path}/permissions';
      await _acl('junction', junction, target: outside.path);
      expect(
        () => ensurePrivateDirectorySync(junction),
        throwsA(isA<FileSystemException>()),
      );
      expect((await _acl('inspect', outside.path))['sddl'], before['sddl']);
      final alias = '${scratch.path}/linked-secret';
      await _acl('hardlink', alias, target: file.path);
      expect(
        () => protectPrivateFileSync(alias, missingOk: false),
        throwsA(isA<FileSystemException>()),
      );
      expect((await _acl('inspect', file.path))['sddl'], fileBefore['sddl']);
      expect(await file.readAsString(), 'FAKE-OUTSIDE');
      await Directory(junction).delete();
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
