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

/// Asynchronous client for the bounded Rust core ABI. Each request runs in a
/// worker isolate so SQLite, hashing, and rule serialization never block the
/// Flutter raster or UI isolate.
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
  late final RootLeaseSession _session = RootLeaseSession(_send);

  @override
  bool get profileLeaseReady => _session.profileReady;

  @override
  bool get profileLeaseBlocked => _session.profileBlocked;

  @override
  void blockProfileUntilRestart() => _session.blockUntilRestart();

  @override
  Future<void> openProfileLease() => _session.openProfile();

  Future<void> closeUnusedProfileLease() => _session.closeUnusedProfile();

  @override
  Future<T> withProfileMaintenance<T>(Future<T> Function() action) =>
      _session.withProfileMaintenance(action);

  @override
  Future<void> sealProfile() => _session.seal();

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
    return _runNativeCore(libraryPath, requestJson, 'still-core-$operation');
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

// Keep the worker closure in a top-level function. Capturing a bridge instance
// also captures its live session Futures, which cannot cross isolate boundaries.
Future<Object?> _runNativeCore(
  String libraryPath,
  String requestJson,
  String debugName,
) => Isolate.run(
  () => _invokeNativeCore(libraryPath, requestJson),
  debugName: debugName,
);

Object? _invokeNativeCore(String libraryPath, String requestJson) {
  final library = DynamicLibrary.open(libraryPath);
  final request = library.lookupFunction<_NativeRequest, _DartRequest>(
    'still_core_request',
  );
  final free = library.lookupFunction<_NativeStringFree, _DartStringFree>(
    'still_core_string_free',
  );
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
