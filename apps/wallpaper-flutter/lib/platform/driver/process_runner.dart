import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../portable_paths.dart';
import 'exceptions.dart';
import 'manifest.dart';

/// Isolated driver subprocess launcher with bounded stdout/stderr capture,
/// timeout enforcement, and portable environment preparation.
class PlatformDriverProcessRunner {
  const PlatformDriverProcessRunner({
    required this.manifest,
    required this.paths,
    this.configurationFile,
  });

  static const _maximumStdoutBytes = 1024 * 1024;
  static const _maximumStderrBytes = 256 * 1024;

  final PlatformDriverManifest manifest;
  final PortablePaths paths;
  final File? configurationFile;

  Future<String> run(
    PlatformDriverOperation operation,
    Map<String, String> values,
  ) async {
    final command = manifest.commands[operation];
    if (command == null) {
      throw PlatformDriverException('Unsupported operation: ${operation.name}');
    }
    final executable = await manifest.executableFor(operation);
    final dataDirectory = Directory(_join(paths.driverData, manifest.id));
    await dataDirectory.create(recursive: true);
    for (final directory in const ['home', 'tmp', 'config', 'cache', 'share']) {
      await Directory(_join(dataDirectory.path, directory)).create();
    }
    final arguments = command.arguments
        .map((argument) {
          return argument.replaceAllMapped(
            RegExp(r'\{([^{}]+)\}'),
            (match) => values[match.group(1)] ?? match.group(0)!,
          );
        })
        .toList(growable: false);
    final process = await Process.start(
      executable.path,
      arguments,
      workingDirectory: manifest.directory,
      environment: {
        ..._driverEnvironment(dataDirectory.path, manifest),
        if (configurationFile case final file?)
          'STILL_PLATFORM_DRIVER_CONFIG': file.absolute.path,
      },
      includeParentEnvironment: false,
      runInShell: false,
    );
    final stdoutFuture = _readBoundedOutput(
      process.stdout,
      _maximumStdoutBytes,
      'standard output',
      process.kill,
    );
    final stderrFuture = _readBoundedOutput(
      process.stderr,
      _maximumStderrBytes,
      'standard error',
      process.kill,
    );
    late final List<Object> results;
    try {
      results = await Future.wait<Object>([
        process.exitCode,
        stdoutFuture,
        stderrFuture,
      ], eagerError: true).timeout(Duration(seconds: command.timeoutSeconds));
    } on TimeoutException catch (_) {
      process.kill();
      await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () => -1,
      );
      throw PlatformDriverException('${operation.name} timed out');
    } on Object {
      process.kill();
      await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () => -1,
      );
      rethrow;
    }
    final exitCode = results[0] as int;
    final stdoutText = results[1] as String;
    final stderrText = results[2] as String;
    if (exitCode != 0) {
      throw PlatformDriverException(
        '${operation.name} failed ($exitCode): ${stderrText.trim()}',
      );
    }
    return stdoutText;
  }
}

Map<String, String> _driverEnvironment(
  String dataDirectory,
  PlatformDriverManifest manifest,
) {
  const allowed = {
    'PATH',
    'PATHEXT',
    'SystemRoot',
    'WINDIR',
    'ComSpec',
    'USER',
    'LOGNAME',
    'LANG',
    'LC_ALL',
    'LC_CTYPE',
    'DISPLAY',
    'WAYLAND_DISPLAY',
    'XAUTHORITY',
    'DBUS_SESSION_BUS_ADDRESS',
    'XDG_CURRENT_DESKTOP',
    'XDG_SESSION_DESKTOP',
    'XDG_SESSION_TYPE',
    'XDG_RUNTIME_DIR',
    'GDK_SCALE',
    'GDK_DPI_SCALE',
    'DESKTOP_SESSION',
    'GDMSESSION',
    'HYPRLAND_INSTANCE_SIGNATURE',
    'SWAYSOCK',
    'I3SOCK',
    'NIRI_SOCKET',
    'SCROLLSOCK',
    'RIVER_SOCKET',
    'E_IPC_SOCKET',
    'E_START',
    'FLATPAK_ID',
    'SNAP',
    'XDG_DATA_DIRS',
    'XDG_CONFIG_DIRS',
    'GSETTINGS_SCHEMA_DIR',
    'GSETTINGS_BACKEND',
    'DCONF_PROFILE',
    'KDE_FULL_SESSION',
    'KDE_SESSION_VERSION',
    'TDE_FULL_SESSION',
    'TDEHOME',
    'DCOPSERVER',
    'ICEAUTHORITY',
    'AWESOME_SOCK',
    'SWWW_SOCKET',
    'AWWW_SOCKET',
    'WPAPERD_SOCKET',
    'DMS_SOCKET',
    'QUICKSHELL_CONFIG_NAME',
    'NOCTALIA_CONFIG_DIR',
    'QT_QPA_PLATFORM',
  };
  final home = _join(dataDirectory, 'home');
  final temporary = _join(dataDirectory, 'tmp');
  final environment = {
    for (final entry in Platform.environment.entries)
      if (allowed.contains(entry.key)) entry.key: entry.value,
    'STILL_PLATFORM_DRIVER_API': '${manifest.apiVersion}',
    'STILL_PLATFORM_DRIVER_DATA': dataDirectory,
    'HOME': home,
    'USERPROFILE': home,
    'XDG_CONFIG_HOME': _join(dataDirectory, 'config'),
    'XDG_CACHE_HOME': _join(dataDirectory, 'cache'),
    'XDG_DATA_HOME': _join(dataDirectory, 'share'),
    'TMPDIR': temporary,
    'TMP': temporary,
    'TEMP': temporary,
  };
  if (manifest.sessionEnvironment) {
    // Desktop settings belong to the logged-in session, not the portable
    // driver's private home. This permission is part of the signed fingerprint.
    for (final key in const [
      'HOME',
      'USERPROFILE',
      'APPDATA',
      'LOCALAPPDATA',
      'XDG_CONFIG_HOME',
      'XDG_CACHE_HOME',
      'XDG_DATA_HOME',
    ]) {
      environment.remove(key);
      final value = Platform.environment[key];
      if (value != null) environment[key] = value;
    }
  }
  return environment;
}

Future<String> _readBoundedOutput(
  Stream<List<int>> stream,
  int maximumBytes,
  String label,
  bool Function([ProcessSignal signal]) terminate,
) async {
  final bytes = BytesBuilder(copy: false);
  var length = 0;
  await for (final block in stream) {
    length += block.length;
    if (length > maximumBytes) {
      terminate();
      throw PlatformDriverException(
        'Driver $label exceeded the ${maximumBytes ~/ 1024} KiB limit',
      );
    }
    bytes.add(block);
  }
  return utf8.decode(bytes.takeBytes(), allowMalformed: true);
}

String _join(String parent, String child) =>
    '$parent${Platform.pathSeparator}$child';
