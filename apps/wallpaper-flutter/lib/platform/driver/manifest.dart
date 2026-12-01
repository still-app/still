import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../wallpaper_platform.dart';
import 'exceptions.dart';

const _maximumDriverPackageFiles = 512;
const _maximumDriverPackageBytes = 64 * 1024 * 1024;
const _maximumDriverManifestBytes = 256 * 1024;
const _supportedPlatforms = {'windows', 'linux', 'macos'};
const _supportedArchitectures = {'x64', 'arm64', 'ia32', 'arm', 'riscv64'};

enum PlatformDriverOperation {
  probe,
  setDesktop,
  setLockScreen,
  listDisplays,
  currentDesktopWallpapers,
  currentLockScreenWallpaper,
  currentDesktopState,
  restoreDesktopState,
}

class PlatformDriverCommand {
  const PlatformDriverCommand({
    required this.executable,
    required this.arguments,
    required this.timeoutSeconds,
  });

  factory PlatformDriverCommand.fromJson(Map<String, Object?> json) {
    final executable = json['executable'];
    final arguments = json['arguments'];
    if (executable is! String || executable.trim().isEmpty) {
      throw const PlatformDriverException('Command executable is required');
    }
    if (arguments != null && arguments is! List) {
      throw const PlatformDriverException('Command arguments must be a list');
    }
    if (arguments is List && arguments.any((value) => value is! String)) {
      throw const PlatformDriverException(
        'Every command argument must be a string',
      );
    }
    return PlatformDriverCommand(
      executable: executable,
      arguments: (arguments as List<Object?>? ?? const [])
          .whereType<String>()
          .toList(growable: false),
      timeoutSeconds: (json['timeoutSeconds'] as num?)?.toInt() ?? 15,
    );
  }

  final String executable;
  final List<String> arguments;
  final int timeoutSeconds;
}

class PlatformDriverConfiguration {
  const PlatformDriverConfiguration({
    required this.kind,
    required this.file,
    required this.schemaFile,
    required this.templatesFile,
  });

  factory PlatformDriverConfiguration.fromJson(Map<String, Object?> json) {
    if (json['schemaVersion'] != 1 || json['kind'] != 'command') {
      throw const PlatformDriverException('Unsupported driver configuration');
    }
    String fileName(String key) {
      final value = json[key];
      if (value is! String ||
          !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*\.json$').hasMatch(value)) {
        throw PlatformDriverException('Invalid configuration resource: $key');
      }
      return value;
    }

    return PlatformDriverConfiguration(
      kind: 'command',
      file: fileName('file'),
      schemaFile: fileName('schemaFile'),
      templatesFile: fileName('templatesFile'),
    );
  }

  final String kind;
  final String file;
  final String schemaFile;
  final String templatesFile;
}

class PlatformDriverManifest {
  const PlatformDriverManifest({
    required this.apiVersion,
    required this.id,
    required this.name,
    required this.version,
    required this.platforms,
    required this.desktop,
    required this.lockScreen,
    required this.perDisplay,
    required this.placements,
    required this.commands,
    required this.directory,
    required this.manifestBytes,
    this.architectures = const {},
    this.sessionEnvironment = false,
    this.configuration,
  });

  static Future<PlatformDriverManifest> load(File file) async {
    if (await file.length() > _maximumDriverManifestBytes) {
      throw const PlatformDriverException(
        'Driver manifest exceeds the 256 KiB safety limit',
      );
    }
    final bytes = await file.readAsBytes();
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, Object?>) {
      throw const PlatformDriverException(
        'Driver manifest must be a JSON object',
      );
    }
    final json = value;
    final capability =
        json['capabilities'] as Map<String, Object?>? ?? const {};
    final rawCommands = json['commands'] as Map<String, Object?>? ?? const {};
    final manifest = PlatformDriverManifest(
      apiVersion: (json['apiVersion'] as num?)?.toInt() ?? 0,
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      version: json['version'] as String? ?? '',
      platforms: (json['platforms'] as List<Object?>? ?? const [])
          .whereType<String>()
          .toSet(),
      architectures: (json['architectures'] as List<Object?>? ?? const [])
          .cast<String>()
          .toSet(),
      sessionEnvironment: json['sessionEnvironment'] as bool? ?? false,
      configuration: json['configuration'] == null
          ? null
          : PlatformDriverConfiguration.fromJson(
              (json['configuration'] as Map).cast<String, Object?>(),
            ),
      desktop: capability['desktop'] as bool? ?? false,
      lockScreen: capability['lockScreen'] as bool? ?? false,
      perDisplay: capability['perDisplay'] as bool? ?? false,
      placements: (capability['placements'] as List<Object?>? ?? const [])
          .whereType<String>()
          .map(WallpaperPlacement.values.byName)
          .toSet(),
      commands: {
        for (final entry in rawCommands.entries)
          PlatformDriverOperation.values.byName(
            entry.key,
          ): PlatformDriverCommand.fromJson(
            entry.value as Map<String, Object?>,
          ),
      },
      directory: file.parent.absolute.path,
      manifestBytes: bytes,
    );
    await manifest.validate();
    return manifest;
  }

  final int apiVersion;
  final String id;
  final String name;
  final String version;
  final Set<String> platforms;
  final Set<String> architectures;
  final bool sessionEnvironment;
  final PlatformDriverConfiguration? configuration;
  final bool desktop;
  final bool lockScreen;
  final bool perDisplay;
  final Set<WallpaperPlacement> placements;
  final Map<PlatformDriverOperation, PlatformDriverCommand> commands;
  final String directory;
  final List<int> manifestBytes;

  bool get supportsCurrentPlatform =>
      platforms.contains(Platform.operatingSystem) &&
      (architectures.isEmpty || architectures.contains(currentArchitecture));

  static String get currentArchitecture =>
      Abi.current().toString().split('_').last;

  Future<void> validate() async {
    if (configuration case final descriptor?) {
      for (final resource in [
        descriptor.schemaFile,
        descriptor.templatesFile,
      ]) {
        final file = await _resolveExecutable(resource);
        if (await file.length() > _maximumDriverManifestBytes ||
            jsonDecode(await file.readAsString()) is! Map) {
          throw const PlatformDriverException('Invalid configuration resource');
        }
      }
    }
    _require(
      apiVersion == 1 || apiVersion == 2,
      'Unsupported driver API: $apiVersion',
    );
    _require(
      apiVersion != 2 || commands.containsKey(PlatformDriverOperation.probe),
      'Driver API 2 requires a probe command',
    );
    _require(
      apiVersion != 1 || !sessionEnvironment,
      'Session environment requires driver API 2',
    );
    _require(
      platforms.isNotEmpty &&
          platforms.difference(_supportedPlatforms).isEmpty &&
          architectures.difference(_supportedArchitectures).isEmpty,
      'Unsupported platform or architecture',
    );
    _require(
      RegExp(r'^[a-z0-9]+(?:[.-][a-z0-9]+)+$').hasMatch(id),
      'Driver ID must be a reverse-domain identifier',
    );
    _require(
      name.trim().isNotEmpty && version.trim().isNotEmpty,
      'Driver name and version are required',
    );
    _require(
      desktop ||
          lockScreen ||
          commands.containsKey(PlatformDriverOperation.listDisplays),
      'Driver declares no usable capability',
    );
    _require(
      !desktop || commands.containsKey(PlatformDriverOperation.setDesktop),
      'Desktop capability requires a setDesktop command',
    );
    _require(
      !lockScreen ||
          commands.containsKey(PlatformDriverOperation.setLockScreen),
      'Lock-screen capability requires a setLockScreen command',
    );
    _require(
      !desktop || placements.isNotEmpty,
      'Desktop capability requires at least one placement',
    );
    _require(
      !perDisplay || desktop,
      'Per-display capability requires desktop wallpaper control',
    );
    for (final entry in commands.entries) {
      await _validateCommand(entry.key, entry.value);
    }
    final captures = commands.containsKey(
      PlatformDriverOperation.currentDesktopState,
    );
    final restores = commands.containsKey(
      PlatformDriverOperation.restoreDesktopState,
    );
    _require(
      captures == restores && (!captures || apiVersion >= 2),
      'Native snapshots require both API 2 commands',
    );
    bool hasArg(PlatformDriverOperation op, String placeholder) =>
        commands[op]!.arguments.any((arg) => arg.contains(placeholder));
    _require(
      !restores ||
          hasArg(PlatformDriverOperation.restoreDesktopState, '{snapshot}'),
      'restoreDesktopState arguments must contain {snapshot}',
    );
    _require(
      !desktop || hasArg(PlatformDriverOperation.setDesktop, '{image}'),
      'setDesktop arguments must contain {image}',
    );
    _require(
      !desktop ||
          placements.length <= 1 ||
          hasArg(PlatformDriverOperation.setDesktop, '{placement}'),
      'Multiple placements require a {placement} argument',
    );
    _require(
      !perDisplay || hasArg(PlatformDriverOperation.setDesktop, '{display}'),
      'Per-display capability requires a {display} argument',
    );
    _require(
      !lockScreen || hasArg(PlatformDriverOperation.setLockScreen, '{image}'),
      'setLockScreen arguments must contain {image}',
    );
  }

  Future<void> _validateCommand(
    PlatformDriverOperation operation,
    PlatformDriverCommand command,
  ) async {
    _require(
      command.timeoutSeconds >= 1 && command.timeoutSeconds <= 120,
      'Command timeout must be between 1 and 120 seconds',
    );
    final executable = await _resolveExecutable(command.executable);
    if (await FileSystemEntity.type(executable.path, followLinks: true) !=
        FileSystemEntityType.file) {
      throw PlatformDriverException(
        'Driver executable is not a file: ${command.executable}',
      );
    }
    final placeholders = RegExp(r'\{([^{}]+)\}')
        .allMatches(command.arguments.join('\n'))
        .map((match) => match.group(1))
        .whereType<String>()
        .toSet();
    final allowedPlaceholders = switch (operation) {
      PlatformDriverOperation.setDesktop => const {
        'image',
        'placement',
        'display',
      },
      PlatformDriverOperation.setLockScreen => const {'image'},
      PlatformDriverOperation.restoreDesktopState => const {'snapshot'},
      PlatformDriverOperation.probe ||
      PlatformDriverOperation.listDisplays ||
      PlatformDriverOperation.currentDesktopWallpapers ||
      PlatformDriverOperation.currentLockScreenWallpaper ||
      PlatformDriverOperation.currentDesktopState => const <String>{},
    };
    if (!allowedPlaceholders.containsAll(placeholders)) {
      throw PlatformDriverException(
        'Unknown command placeholder: '
        '${placeholders.difference(allowedPlaceholders).join(', ')}',
      );
    }
  }

  Future<File> _resolveExecutable(String relative) async {
    if (relative.trim().isEmpty || relative.contains('\u0000')) {
      throw const PlatformDriverException('Driver executable path is invalid');
    }
    final candidate = File('$directory${Platform.pathSeparator}$relative');
    final base = await Directory(directory).resolveSymbolicLinks();
    final resolved = await candidate.resolveSymbolicLinks();
    if (!resolved.startsWith('$base${Platform.pathSeparator}')) {
      throw const PlatformDriverException(
        'Driver executable escapes its package directory',
      );
    }
    return File(resolved);
  }

  Future<String> fingerprint() async {
    final packageFiles = await _packageFiles();
    final output = _DigestOutput();
    final input = sha256.startChunkedConversion(output);
    for (final entry in packageFiles) {
      input.add(
        utf8.encode(
          jsonEncode({'path': entry.$1, 'size': await entry.$2.length()}),
        ),
      );
      input.add(const [0]);
      await for (final block in entry.$2.openRead()) {
        input.add(block);
      }
      input.add(const [0]);
    }
    input.close();
    return output.value!.toString();
  }

  Future<File> executableFor(PlatformDriverOperation operation) async {
    final command = commands[operation];
    if (command == null) {
      throw PlatformDriverException(
        'Operation is not supported: ${operation.name}',
      );
    }
    return _resolveExecutable(command.executable);
  }

  Future<List<(String, File)>> _packageFiles() async {
    final base = await Directory(directory).resolveSymbolicLinks();
    final prefix = '$base${Platform.pathSeparator}';
    final files = <(String, File)>[];
    var totalBytes = 0;
    await for (final entity in Directory(
      base,
    ).list(recursive: true, followLinks: false)) {
      if (entity is Link) {
        throw const PlatformDriverException(
          'Driver packages cannot contain symbolic links',
        );
      }
      if (entity is! File) continue;
      final absolute = entity.absolute.path;
      if (!absolute.startsWith(prefix)) {
        throw const PlatformDriverException(
          'Driver package file escapes its directory',
        );
      }
      final relative = absolute
          .substring(prefix.length)
          .replaceAll(Platform.pathSeparator, '/');
      totalBytes += await entity.length();
      files.add((relative, entity));
      if (files.length > _maximumDriverPackageFiles ||
          totalBytes > _maximumDriverPackageBytes) {
        throw const PlatformDriverException(
          'Driver package exceeds the 512 file or 64 MB safety limit',
        );
      }
    }
    files.sort((left, right) => left.$1.compareTo(right.$1));
    return files;
  }
}

void _require(bool condition, String message) {
  if (!condition) throw PlatformDriverException(message);
}

class _DigestOutput implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
