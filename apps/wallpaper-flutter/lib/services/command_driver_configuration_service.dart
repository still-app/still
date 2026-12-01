import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../platform/private_storage.dart';

class DriverCommandTemplate {
  const DriverCommandTemplate({
    required this.id,
    required this.names,
    required this.descriptions,
    required this.configuration,
  });
  final String id;
  final Map<String, String> names;
  final Map<String, String> descriptions;
  final Map<String, Object?> configuration;
  String name(String language) => names[language] ?? names['en'] ?? id;
  String description(String language) =>
      descriptions[language] ?? descriptions['en'] ?? '';
}

class DriverCommandTestResult {
  const DriverCommandTestResult({
    required this.success,
    required this.message,
    this.details,
    this.elapsed,
    this.nativeStateVerified = false,
  });
  final bool success;
  final String message;
  final String? details;
  final Duration? elapsed;
  final bool nativeStateVerified;
}

/// Configuration belongs to the driver's private data directory. Schema and
/// templates are immutable resources covered by the authorized package hash.
class CommandDriverConfigurationService {
  CommandDriverConfigurationService({
    required this.dataDirectory,
    required this.schemaFile,
    required this.templatesFile,
    this.fileName = 'configuration.json',
  }) {
    if (fileName.isEmpty ||
        fileName.contains(RegExp(r'[/\\\x00]')) ||
        fileName == '.' ||
        fileName == '..') {
      throw ArgumentError.value(fileName, 'fileName');
    }
  }
  final Directory dataDirectory;
  final File schemaFile;
  final File templatesFile;
  final String fileName;
  String? _revision;
  bool _loaded = false;

  File get configurationFile =>
      File('${dataDirectory.path}${Platform.pathSeparator}$fileName');

  Future<List<int>?> _readCurrent() async {
    final type = await FileSystemEntity.type(
      configurationFile.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) {
      throw const FormatException(
        'Driver configuration must be a regular file',
      );
    }
    if (await configurationFile.length() > 65536) {
      throw const FormatException('Driver configuration exceeds 64 KiB');
    }
    return configurationFile.readAsBytes();
  }

  Future<Map<String, Object?>> load() async {
    final schema = jsonDecode(await schemaFile.readAsString());
    if (schema is! Map || schema['type'] != 'object') {
      throw const FormatException('Unsupported command configuration schema');
    }
    await ensurePrivateDirectory(dataDirectory.path);
    final bytes = await _readCurrent();
    _revision = bytes == null ? null : sha256.convert(bytes).toString();
    _loaded = true;
    if (bytes == null) return {'schemaVersion': 1, 'mode': 'auto'};
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map) {
      throw const FormatException('Invalid driver configuration');
    }
    final configuration = value.cast<String, Object?>();
    _validateStructure(configuration);
    return configuration;
  }

  Future<List<DriverCommandTemplate>> loadTemplates() async {
    final value = jsonDecode(await templatesFile.readAsString()) as Map;
    if (value['schemaVersion'] != 1) {
      throw const FormatException('Unsupported command template version');
    }
    return [
      for (final raw in (value['templates'] as List).cast<Map>())
        DriverCommandTemplate(
          id: raw['id'] as String,
          names: (raw['name'] as Map).cast<String, String>(),
          descriptions: (raw['description'] as Map).cast<String, String>(),
          configuration: (raw['configuration'] as Map).cast<String, Object?>(),
        ),
    ];
  }

  static Map<String, Object?> copy(Map<String, Object?> value) =>
      (jsonDecode(jsonEncode(value)) as Map).cast<String, Object?>();

  static void validate(Map<String, Object?> configuration) {
    _validateStructure(configuration);
    if (utf8.encode(jsonEncode(configuration)).length > 65536) {
      throw const FormatException('Configuration exceeds 64 KiB');
    }
    if (configuration['schemaVersion'] != 1 ||
        !['auto', 'command'].contains(configuration['mode'])) {
      throw const FormatException('Invalid configuration mode or version');
    }
    if (configuration['mode'] == 'auto') return;
    final command = configuration['command'];
    if (command is! Map) throw const FormatException('Choose a program');
    final used = _validateCommand(command, query: false);
    if (!used.contains('image')) {
      throw const FormatException('Add {image} as a wallpaper argument');
    }
    if (command['perDisplay'] == true && !used.contains('display')) {
      throw const FormatException('Per-display commands require {display}');
    }
    final placements = command['placements'] ?? ['fill'];
    if (placements is! List ||
        placements.isEmpty ||
        placements.toSet().length != placements.length ||
        placements.any(
          (value) =>
              !['fill', 'fit', 'stretch', 'center', 'tile'].contains(value),
        )) {
      throw const FormatException('Choose supported wallpaper placements');
    }
    if (placements.length > 1 && !used.contains('placement')) {
      throw const FormatException('Multiple placements require {placement}');
    }
    final query = configuration['query'];
    if (query != null) {
      if (query is! Map) throw const FormatException('Invalid query command');
      _validateCommand(query, query: true);
      if (!['path', 'path_map'].contains(query['format'] ?? 'path_map')) {
        throw const FormatException('Choose a current-image output format');
      }
      if (command['perDisplay'] == true && query['format'] == 'path') {
        throw const FormatException('Per-display queries require path_map');
      }
    }
  }

  static void _validateStructure(Map<String, Object?> value) {
    const top = {'schemaVersion', 'mode', 'command', 'query', 'template'};
    if (value.keys.any((key) => !top.contains(key)) ||
        value['schemaVersion'] != 1 ||
        !['auto', 'command'].contains(value['mode']) ||
        (value['template'] != null && value['template'] is! String)) {
      throw const FormatException('Invalid driver configuration fields');
    }
    for (final name in ['command', 'query']) {
      final raw = value[name];
      if (raw == null) continue;
      if (raw is! Map ||
          raw['executable'] is! String ||
          raw['arguments'] is! List ||
          (raw['arguments'] as List).any((item) => item is! String) ||
          (raw['timeoutSeconds'] != null && raw['timeoutSeconds'] is! int)) {
        throw FormatException('Invalid $name fields');
      }
      final allowed = name == 'query'
          ? {'executable', 'arguments', 'timeoutSeconds', 'format'}
          : {
              'executable',
              'arguments',
              'timeoutSeconds',
              'perDisplay',
              'placements',
            };
      if (raw.keys.any((key) => !allowed.contains(key)) ||
          (raw['perDisplay'] != null && raw['perDisplay'] is! bool) ||
          (raw['placements'] != null &&
              (raw['placements'] is! List ||
                  (raw['placements'] as List).any(
                    (item) => item is! String,
                  ))) ||
          (raw['format'] != null && raw['format'] is! String)) {
        throw FormatException('Invalid $name fields');
      }
    }
  }

  static Set<String> _validateCommand(Map command, {required bool query}) {
    final program = command['executable'];
    if (program is! String ||
        program.trim().isEmpty ||
        program.length > 4096 ||
        program.contains(RegExp(r'[{}\r\n\x00]')) ||
        (program.contains('/') && !program.startsWith('/'))) {
      throw const FormatException(
        'Choose an absolute program path or PATH name',
      );
    }
    final arguments = command['arguments'];
    if (arguments is! List || arguments.length > 64) {
      throw const FormatException('Use at most 64 separate arguments');
    }
    final timeout = command['timeoutSeconds'] ?? 10;
    if (timeout is! int || timeout < 1 || timeout > 10) {
      throw const FormatException('Timeout must be between 1 and 10 seconds');
    }
    final used = <String>{};
    var bytes = 0;
    for (final argument in arguments) {
      if (argument is! String || argument.contains('\u0000')) {
        throw const FormatException('Invalid argument');
      }
      final count = utf8.encode(argument).length;
      bytes += count;
      if (count > 16384 || bytes > 65536) {
        throw const FormatException('Arguments exceed 64 KiB');
      }
      for (var index = 0; index < argument.length;) {
        if (argument.startsWith('{{', index) ||
            argument.startsWith('}}', index)) {
          index += 2;
        } else if (argument[index] == '{') {
          final end = argument.indexOf('}', index + 1);
          if (end < 0) throw const FormatException('Unclosed placeholder');
          final name = argument.substring(index + 1, end);
          if (query || !['image', 'display', 'placement'].contains(name)) {
            throw FormatException('Unknown placeholder: {$name}');
          }
          used.add(name);
          index = end + 1;
        } else if (argument[index] == '}') {
          throw const FormatException('Use }} for a literal closing brace');
        } else {
          index++;
        }
      }
    }
    return used;
  }

  Future<void> save(Map<String, Object?> configuration) async {
    validate(configuration);
    if (!_loaded) await load();
    await ensurePrivateDirectory(dataDirectory.path);
    final current = await _readCurrent();
    final revision = current == null
        ? null
        : sha256.convert(current).toString();
    if (revision != _revision) {
      throw const FormatException(
        'Configuration changed on disk; reload first',
      );
    }
    final text =
        '${const JsonEncoder.withIndent('  ').convert(configuration)}\n';
    final temporary = File(
      '${configurationFile.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await writePrivateText(temporary.path, text);
      await temporary.rename(configurationFile.path);
      _revision = sha256.convert(utf8.encode(text)).toString();
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }
}
