import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../platform/portable_paths.dart';
import 'root_lease_session.dart';

typedef _NativeRequest = Pointer<Utf8> Function(Pointer<Utf8> request);
typedef _DartRequest = Pointer<Utf8> Function(Pointer<Utf8> request);
typedef _NativeStringFree = Void Function(Pointer<Utf8> value);
typedef _DartStringFree = void Function(Pointer<Utf8> value);

abstract interface class CoreBridge {
  bool get available;

  Future<Object?> request(String operation, [Map<String, Object?> arguments]);
}

extension CoreBridgeSourceCommands on CoreBridge {
  Future<Map<String, Object?>> ensureOriginalAsset(String assetId) async {
    if (!available) return const {'upgraded': false};
    final response = await request('sources', {
      'command': 'ensure_original_asset',
      'asset_id': assetId,
    });
    return response is Map
        ? response.cast<String, Object?>()
        : const {'upgraded': false};
  }

  Future<Map<String, Object?>> resolveAssetMetadata(String assetId) async {
    if (!available) return const {'resolved': false};
    final response = await request('sources', {
      'command': 'resolve_asset_metadata',
      'asset_id': assetId,
    });
    return response is Map
        ? response.cast<String, Object?>()
        : const {'resolved': false};
  }

  Future<Map<String, Object?>> importPeerSourceAssets(
    List<Map<String, Object?>> items,
  ) async {
    if (!available || items.isEmpty) {
      return const {
        'imported': 0,
        'reused': 0,
        'failed': <Object?>[],
        'assetIds': <Object?>[],
      };
    }
    final response = await request('sources', {
      'command': 'import_peer_source_assets',
      'items': items,
    });
    return response is Map
        ? response.cast<String, Object?>()
        : const {
            'imported': 0,
            'reused': 0,
            'failed': <Object?>[],
            'assetIds': <Object?>[],
          };
  }
}

extension CoreBridgeAppUpdateCommands on CoreBridge {
  Future<Map<String, Object?>> inspectAppInstall(String rootPath) async {
    if (!available) return const {};
    final response = await request('app_update', {
      'root': rootPath,
      'command': 'inspect',
    });
    return response is Map ? response.cast<String, Object?>() : const {};
  }

  Future<Map<String, Object?>> downloadAndStageAppUpdate({
    required String rootPath,
    required String url,
    List<String> fallbackUrls = const [],
    required String sha256,
    required String packageType,
    required String version,
  }) async {
    final response = await request('app_update', {
      'root': rootPath,
      'command': 'download_and_stage',
      'url': url,
      if (fallbackUrls.isNotEmpty) 'fallback_urls': fallbackUrls,
      'sha256': sha256,
      'package_type': packageType,
      'version': version,
    });
    return response is Map ? response.cast<String, Object?>() : const {};
  }

  Future<Map<String, Object?>> appUpdateStatus(String rootPath) async {
    if (!available) return const {};
    final response = await request('app_update', {
      'root': rootPath,
      'command': 'status',
    });
    return response is Map ? response.cast<String, Object?>() : const {};
  }

  Future<Map<String, Object?>> cancelAppUpdate(String rootPath) async {
    if (!available) return const {};
    final response = await request('app_update', {
      'root': rootPath,
      'command': 'cancel',
    });
    return response is Map ? response.cast<String, Object?>() : const {};
  }

  Future<Map<String, Object?>> launchAppUpdateInstaller({
    required String rootPath,
    required String stageId,
    List<String> relaunchArgs = const [],
  }) async {
    final response = await request('app_update', {
      'root': rootPath,
      'command': 'launch_installer',
      'stage_id': stageId,
      'relaunch_args': relaunchArgs,
    });
    return response is Map ? response.cast<String, Object?>() : const {};
  }

  Future<void> trimMemory() async {
    if (!available) return;
    await request('trim_memory');
  }
}

abstract interface class RootLeaseBridge {
  Future<T> withExclusiveRootLease<T>(Future<T> Function() action);
}

abstract interface class ProfileLeaseBridge {
  bool get profileLeaseReady;
  bool get profileLeaseBlocked;
  void blockProfileUntilRestart();
  Future<void> sealProfile();
  Future<void> openProfileLease();
  Future<T> withProfileMaintenance<T>(Future<T> Function() action);
}

Future<T> withExclusiveRootLease<T>(
  CoreBridge bridge,
  Future<T> Function() action,
) {
  if (bridge is RootLeaseBridge)
    return (bridge as RootLeaseBridge).withExclusiveRootLease(action);
  if (!bridge.available) {
    return Future.error(
      const CoreBridgeUnavailableException(
        'The core is required to coordinate data maintenance safely',
      ),
    );
  }
  return action();
}

class UnavailableCoreBridge implements CoreBridge {
  const UnavailableCoreBridge([
    this.reason = 'Rust core bridge is unavailable',
  ]);

  final String reason;

  @override
  bool get available => false;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) => Future.error(StateError(reason));
}

/// Asynchronous client for the bounded Rust core ABI. Requests run on a
/// bounded pool of reusable worker isolates so SQLite, hashing, and rule
/// serialization never block the Flutter raster or UI isolate and startup bursts
/// do not spawn dozens of redundant OS threads.
class NativeCoreBridge
    implements CoreBridge, RootLeaseBridge, ProfileLeaseBridge {
  NativeCoreBridge._({required this.paths, required this.libraryPath});

  factory NativeCoreBridge.discover({
    required PortablePaths paths,
    String? libraryPath,
  }) {
    final resolved = libraryPath ?? discoverLibraryPath();
    if (resolved == null) {
      throw const CoreBridgeUnavailableException(
        'Core bridge library is not installed beside Still',
      );
    }
    return NativeCoreBridge._(paths: paths, libraryPath: resolved);
  }

  final PortablePaths paths;
  final String libraryPath;
  late final _NativeCoreWorkerPool _interactivePool = _NativeCoreWorkerPool(
    libraryPath,
    maxWorkers: 2,
  );
  late final _NativeCoreWorkerPool _renderPool = _NativeCoreWorkerPool(
    libraryPath,
    maxWorkers: 2,
  );
  late final _NativeCoreWorkerPool _backgroundPool = _NativeCoreWorkerPool(
    libraryPath,
    maxWorkers: 3,
  );
  late final RootLeaseSession _session = RootLeaseSession(_send);

  _NativeCoreWorkerPool _poolForAction(String operation) =>
      switch (coreBridgeLaneForAction(operation)) {
        'render' => _renderPool,
        'background' => _backgroundPool,
        _ => _interactivePool,
      };

  Future<void> _disposePools() => Future.wait([
    _interactivePool.dispose(),
    _renderPool.dispose(),
    _backgroundPool.dispose(),
  ]);

  void trimIdleWorkers() {
    _interactivePool.trimIdleWorkers();
    _renderPool.trimIdleWorkers();
    _backgroundPool.trimIdleWorkers();
  }

  @override
  bool get profileLeaseReady => _session.profileReady;

  @override
  bool get profileLeaseBlocked => _session.profileBlocked;

  @override
  void blockProfileUntilRestart() => _session.blockUntilRestart();

  @override
  Future<void> openProfileLease() => _session.openProfile();

  Future<void> closeUnusedProfileLease() async {
    if (_interactivePool.isDisposed) {
      await _disposePools();
      final token = _session.takeProfileLeaseToken();
      if (token != null) {
        final lib = libraryPath;
        final requestJson = jsonEncode({
          'operation': 'release_root_lease',
          'root': paths.root,
          'lease_token': token,
        });
        await Isolate.run(() => _invokeNativeCore(lib, requestJson));
      }
      return;
    }
    try {
      await _session.closeUnusedProfile();
    } finally {
      await _disposePools();
    }
  }

  @override
  Future<T> withProfileMaintenance<T>(Future<T> Function() action) =>
      _session.withProfileMaintenance(action);

  @override
  Future<void> sealProfile() async {
    try {
      await _session.seal();
    } finally {
      await _disposePools();
    }
  }

  @override
  Future<T> withExclusiveRootLease<T>(Future<T> Function() action) =>
      _session.withExclusive(action);

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) => _session.request(operation, arguments);

  Future<Object?> _send(String operation, Map<String, Object?> arguments) {
    if (!RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(operation)) {
      return Future.error(ArgumentError.value(operation, 'operation'));
    }
    final requestJson = jsonEncode({
      'operation': operation,
      'root': paths.root,
      ...arguments,
    });
    return _poolForAction(operation).run(requestJson);
  }

  /// Startup path resolution is read-only and precedes the profile session.
  /// The same Rust resolver is used by the CLI and all GUI platforms.
  static Future<Map<String, Object?>> resolveStoragePaths({
    String? root,
    String? mode,
    String? libraryPath,
  }) => Isolate.run(
    () => resolveStoragePathsSync(
      root: root,
      mode: mode,
      libraryPath: libraryPath,
    ),
  );

  /// Compatibility for synchronous callers; bootstrap uses the worker above.
  /// Both paths invoke the same read-only Rust resolver.
  static Map<String, Object?> resolveStoragePathsSync({
    String? root,
    String? mode,
    String? libraryPath,
    String? executablePath,
    String? operatingSystem,
    Map<String, String>? environment,
  }) {
    final library = libraryPath ?? discoverLibraryPath();
    if (library == null) {
      throw const CoreBridgeUnavailableException(
        'Core bridge is required to resolve the storage profile',
      );
    }
    final value = _invokeNativeCore(
      library,
      jsonEncode({
        'operation': 'resolve_storage_paths',
        'root': root,
        'mode': mode,
        'executable': executablePath ?? Platform.resolvedExecutable,
        'operatingSystem': operatingSystem,
        'environment': environment,
      }),
    );
    if (value is! Map)
      throw const FormatException('Invalid storage resolution');
    if (value['conflict'] case final Map conflict) {
      throw PortableDataRootConflictException(
        conflict['preferredRoot'] as String,
        conflict['legacyRoot'] as String,
        reason: conflict['reason'] as String?,
      );
    }
    return Map<String, Object?>.from(value);
  }

  static String? discoverLibraryPath({String? executablePath}) {
    final executable = File(executablePath ?? Platform.resolvedExecutable);
    final directory = executable.parent;
    final names = switch (Platform.operatingSystem) {
      'windows' => const ['wallpaper_flutter_bridge.dll'],
      'macos' => const [
        'libwallpaper_flutter_bridge.dylib',
        '../Frameworks/libwallpaper_flutter_bridge.dylib',
      ],
      _ => const [
        'libwallpaper_flutter_bridge.so',
        'lib/libwallpaper_flutter_bridge.so',
      ],
    };
    for (final name in names) {
      final candidate = File('${directory.path}${Platform.pathSeparator}$name')
          .absolute;
      if (candidate.existsSync()) return candidate.path;
    }
    return null;
  }
}

/// Routes FFI actions to dedicated worker pools so slow network or bulk
/// background operations never starve interactive desktop/database requests.
String coreBridgeLaneForAction(String operation) => switch (operation) {
  'render_image' || 'image_enhancement' => 'render',
  'sources' ||
  'story_translation' ||
  'backfill_palettes' ||
  'backfill_thumbnails' ||
  'scan_path' ||
  'hash_files' ||
  'app_update' ||
  'backup' => 'background',
  _ => 'interactive',
};

// Keep worker closures in top-level functions. Capturing a bridge instance
// also captures its live session Futures, which cannot cross isolate boundaries.
final class _QueuedCoreRequest {
  _QueuedCoreRequest(this.requestJson, this.completer);
  final String requestJson;
  final Completer<Object?> completer;
}

final class _NativeCoreWorker {
  _NativeCoreWorker({
    required this.sendPort,
    required this.responsePort,
    required this.errorPort,
    required this.exitPort,
  });

  final SendPort sendPort;
  final ReceivePort responsePort;
  final ReceivePort errorPort;
  final ReceivePort exitPort;
  final Completer<void> exited = Completer<void>();
  Completer<Object?>? inFlight;
  Timer? idleTimer;
  Timer? _exitTimeout;
  bool dead = false;

  void cancelIdleTimer() {
    idleTimer?.cancel();
    idleTimer = null;
  }

  void markExited() {
    _exitTimeout?.cancel();
    _exitTimeout = null;
    if (!exited.isCompleted) exited.complete();
    exitPort.close();
  }

  void shutdown() {
    if (dead) return;
    dead = true;
    cancelIdleTimer();
    try {
      sendPort.send(null);
    } catch (_) {}
    responsePort.close();
    errorPort.close();
    if (!exited.isCompleted) {
      _exitTimeout ??= Zone.root.createTimer(
        const Duration(seconds: 2),
        markExited,
      );
    } else {
      exitPort.close();
    }
  }
}

final class _NativeCoreWorkerPool {
  _NativeCoreWorkerPool(this.libraryPath, {required this.maxWorkers});

  static const Duration idleTimeout = Duration(seconds: 3);

  final String libraryPath;
  final int maxWorkers;
  final List<_NativeCoreWorker> _idleWorkers = [];
  final Set<_NativeCoreWorker> _busyWorkers = {};
  final Set<_NativeCoreWorker> _allWorkers = {};
  final Set<Completer<void>> _startingWorkers = {};
  final List<_QueuedCoreRequest> _queue = [];
  int _startingCount = 0;
  bool _disposed = false;
  Future<void>? _disposeFuture;
  bool get isDisposed => _disposed;

  int get _totalWorkers =>
      _startingCount + _idleWorkers.length + _busyWorkers.length;

  Future<Object?> run(String requestJson) {
    if (_disposed) {
      return Future.error(StateError('Core bridge is closed'));
    }
    final completer = Completer<Object?>();
    if (_idleWorkers.isNotEmpty) {
      final worker = _idleWorkers.removeLast();
      worker.cancelIdleTimer();
      _dispatch(worker, requestJson, completer);
      return completer.future;
    }
    _queue.add(_QueuedCoreRequest(requestJson, completer));
    if (_totalWorkers < maxWorkers) {
      _startWorker();
    }
    return completer.future;
  }

  void _dispatch(
    _NativeCoreWorker worker,
    String requestJson,
    Completer<Object?> completer,
  ) {
    worker.inFlight = completer;
    _busyWorkers.add(worker);
    worker.sendPort.send((requestJson, worker.responsePort.sendPort));
  }

  void _startWorker() {
    _startingCount++;
    final handshakePort = ReceivePort();
    final responsePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    var handshakeSettled = false;
    _NativeCoreWorker? created;
    final startSettled = Completer<void>();
    _startingWorkers.add(startSettled);
    void settleStart() {
      _startingWorkers.remove(startSettled);
      if (!startSettled.isCompleted) startSettled.complete();
    }

    handshakePort.listen((dynamic message) {
      handshakePort.close();
      if (handshakeSettled) return;
      handshakeSettled = true;
      _startingCount--;
      if (message is SendPort) {
        final worker = _NativeCoreWorker(
          sendPort: message,
          responsePort: responsePort,
          errorPort: errorPort,
          exitPort: exitPort,
        );
        created = worker;
        _allWorkers.add(worker);
        responsePort.listen((dynamic reply) => _handleReply(worker, reply));
        if (_disposed) {
          worker.shutdown();
          _failAllQueued(StateError('Core bridge is closed'));
          unawaited(worker.exited.future.whenComplete(settleStart));
        } else {
          settleStart();
          if (_queue.isNotEmpty) {
            final next = _queue.removeAt(0);
            _dispatch(worker, next.requestJson, next.completer);
          } else {
            _parkIdle(worker);
          }
        }
      } else {
        settleStart();
        responsePort.close();
        errorPort.close();
        exitPort.close();
        final failure = message is List && message.length >= 2
            ? StateError('${message[1]}')
            : StateError('Core worker failed to initialize');
        _handleWorkerStartFailure(failure);
      }
    });

    errorPort.listen((dynamic error) {
      final failure = error is List && error.isNotEmpty
          ? StateError('${error[0]}')
          : StateError('$error');
      if (created case final worker?) {
        _handleWorkerDied(worker, failure);
      } else if (!handshakeSettled) {
        handshakeSettled = true;
        handshakePort.close();
        responsePort.close();
        errorPort.close();
        exitPort.close();
        _startingCount--;
        settleStart();
        _handleWorkerStartFailure(failure);
      }
    });

    exitPort.listen((_) {
      if (created case final worker?) {
        worker.markExited();
        _allWorkers.remove(worker);
        _handleWorkerDied(
          worker,
          StateError('Core worker isolate exited unexpectedly'),
        );
      } else if (!handshakeSettled) {
        handshakeSettled = true;
        handshakePort.close();
        responsePort.close();
        errorPort.close();
        exitPort.close();
        _startingCount--;
        settleStart();
        _handleWorkerStartFailure(
          StateError('Core worker isolate exited before initialization'),
        );
      }
    });

    unawaited(
      Isolate.spawn(
        _nativeCoreWorkerEntry,
        (libraryPath, handshakePort.sendPort),
        debugName: 'still-core-worker',
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
      ).catchError((Object error, StackTrace stack) {
        if (!handshakeSettled) {
          handshakeSettled = true;
          handshakePort.close();
          responsePort.close();
          errorPort.close();
          exitPort.close();
          _startingCount--;
          settleStart();
          _handleWorkerStartFailure(error, stack);
        }
        return Isolate.current;
      }),
    );
  }

  void _handleReply(_NativeCoreWorker worker, dynamic reply) {
    final completer = worker.inFlight;
    worker.inFlight = null;
    _busyWorkers.remove(worker);
    if (completer != null && !completer.isCompleted) {
      if (reply is List && reply.isNotEmpty && reply[0] == true) {
        completer.complete(reply[1]);
      } else if (reply is List && reply.length >= 3) {
        final kind = reply[1];
        final message = reply[2]?.toString() ?? 'Rust core request failed';
        final exception = switch (kind) {
          'protocol' => CoreBridgeProtocolException(message),
          'request' => CoreBridgeRequestException(message),
          _ => StateError(message),
        };
        completer.completeError(exception);
      } else {
        completer.completeError(
          const CoreBridgeProtocolException('Malformed worker reply'),
        );
      }
    }
    if (worker.dead) return;
    if (_disposed) {
      worker.shutdown();
      return;
    }
    if (_queue.isNotEmpty) {
      final next = _queue.removeAt(0);
      _dispatch(worker, next.requestJson, next.completer);
    } else {
      _parkIdle(worker);
    }
  }

  void _parkIdle(_NativeCoreWorker worker) {
    _idleWorkers.add(worker);
    worker.cancelIdleTimer();
    worker.idleTimer = Zone.root.createTimer(idleTimeout, () {
      if (_idleWorkers.remove(worker)) {
        worker.shutdown();
      }
    });
  }

  void _handleWorkerStartFailure(Object error, [StackTrace? stack]) {
    if (_disposed) {
      _failAllQueued(StateError('Core bridge is closed'));
      return;
    }
    if (_queue.isNotEmpty) {
      final next = _queue.removeAt(0);
      if (!next.completer.isCompleted) {
        next.completer.completeError(error, stack);
      }
    }
    if (_queue.isNotEmpty && _totalWorkers < maxWorkers) {
      _startWorker();
    }
  }

  void _handleWorkerDied(_NativeCoreWorker worker, Object error) {
    if (worker.dead) return;
    _idleWorkers.remove(worker);
    _busyWorkers.remove(worker);
    final inFlight = worker.inFlight;
    worker.inFlight = null;
    worker.shutdown();
    if (inFlight != null && !inFlight.isCompleted) {
      inFlight.completeError(error);
    }
    if (!_disposed && _queue.isNotEmpty && _totalWorkers < maxWorkers) {
      _startWorker();
    }
  }

  void _failAllQueued(Object error) {
    while (_queue.isNotEmpty) {
      final item = _queue.removeAt(0);
      if (!item.completer.isCompleted) {
        item.completer.completeError(error);
      }
    }
  }

  void trimIdleWorkers() {
    for (final worker in _idleWorkers.toList()) {
      worker.shutdown();
    }
    _idleWorkers.clear();
  }

  Future<void> dispose() {
    if (_disposeFuture case final pending?) return pending;
    _disposed = true;
    _failAllQueued(StateError('Core bridge is closed'));
    final exiting = <Future<void>>[
      for (final pending in _startingWorkers.toList()) pending.future,
    ];
    for (final worker in _allWorkers.toList()) {
      exiting.add(worker.exited.future);
      worker.shutdown();
    }
    _idleWorkers.clear();
    _disposeFuture = Future.wait(exiting).whenComplete(_allWorkers.clear);
    return _disposeFuture!;
  }
}

void _nativeCoreWorkerEntry((String, SendPort) init) {
  final (libraryPath, handshakePort) = init;
  late final _DartRequest requestFn;
  late final _DartStringFree freeFn;
  try {
    final library = DynamicLibrary.open(libraryPath);
    requestFn = library.lookupFunction<_NativeRequest, _DartRequest>(
      'still_core_request',
    );
    freeFn = library.lookupFunction<_NativeStringFree, _DartStringFree>(
      'still_core_string_free',
    );
  } catch (error) {
    handshakePort.send(['init_error', error.toString()]);
    return;
  }

  final inbox = ReceivePort();
  handshakePort.send(inbox.sendPort);
  inbox.listen((dynamic message) {
    if (message == null) {
      inbox.close();
      return;
    }
    final (requestJson, replyPort) = message as (String, SendPort);
    try {
      final value = _invokePreparedNativeCore(requestFn, freeFn, requestJson);
      replyPort.send([true, value]);
    } on CoreBridgeProtocolException catch (error) {
      replyPort.send([false, 'protocol', error.message]);
    } on CoreBridgeRequestException catch (error) {
      replyPort.send([false, 'request', error.message]);
    } catch (error) {
      replyPort.send([false, 'other', error.toString()]);
    }
  });
}

Object? _invokeNativeCore(String libraryPath, String requestJson) {
  final library = DynamicLibrary.open(libraryPath);
  final request = library.lookupFunction<_NativeRequest, _DartRequest>(
    'still_core_request',
  );
  final free = library.lookupFunction<_NativeStringFree, _DartStringFree>(
    'still_core_string_free',
  );
  return _invokePreparedNativeCore(request, free, requestJson);
}

Object? _invokePreparedNativeCore(
  _DartRequest request,
  _DartStringFree free,
  String requestJson,
) {
  final input = requestJson.toNativeUtf8();
  Pointer<Utf8> output = nullptr;
  try {
    output = request(input);
    if (output == nullptr) {
      throw const CoreBridgeProtocolException(
        'Rust core returned a null response',
      );
    }
    final decoded = jsonDecode(output.toDartString());
    if (decoded is! Map) {
      throw const CoreBridgeProtocolException(
        'Rust core returned a non-object response',
      );
    }
    final envelope = decoded.cast<String, Object?>();
    if (envelope['ok'] != true) {
      throw CoreBridgeRequestException(
        envelope['error']?.toString() ?? 'Rust core rejected the request',
      );
    }
    return envelope['value'];
  } finally {
    calloc.free(input);
    if (output != nullptr) free(output);
  }
}

class CoreBridgeUnavailableException implements Exception {
  const CoreBridgeUnavailableException(this.message);

  final String message;

  @override
  String toString() => message;
}

class CoreBridgeProtocolException implements Exception {
  const CoreBridgeProtocolException(this.message);

  final String message;

  @override
  String toString() => message;
}

class CoreBridgeRequestException implements Exception {
  const CoreBridgeRequestException(this.message);

  final String message;

  @override
  String toString() => message;
}
