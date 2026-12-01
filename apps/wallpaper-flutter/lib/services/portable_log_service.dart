import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../platform/portable_paths.dart';

enum StillLogLevel { info, warning, error }

abstract interface class StillLogSink {
  Future<void> write({
    required StillLogLevel level,
    required String component,
    required String event,
    String? message,
    Map<String, Object?> data = const {},
  });

  Future<List<Map<String, Object?>>> recent({int limit = 100});
}

final class PortableLogService implements StillLogSink {
  PortableLogService({
    required this.paths,
    this.maximumBytes = 512 * 1024,
    this.maximumArchives = 4,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final PortablePaths paths;
  final int maximumBytes;
  final int maximumArchives;
  final DateTime Function() _clock;
  Future<void> _pending = Future<void>.value();
  bool _accepting = true;

  Future<void> suspend() async {
    _accepting = false;
    await _pending;
  }

  void resume() => _accepting = true;

  File get _current =>
      File('${paths.logs}${Platform.pathSeparator}still.jsonl');

  @override
  Future<void> write({
    required StillLogLevel level,
    required String component,
    required String event,
    String? message,
    Map<String, Object?> data = const {},
  }) {
    if (!_accepting) return Future.value();
    final operation = _pending.then(
      (_) => _write(
        level: level,
        component: component,
        event: event,
        message: message,
        data: data,
      ),
    );
    _pending = operation.onError((_, __) {});
    return operation;
  }

  Future<void> _write({
    required StillLogLevel level,
    required String component,
    required String event,
    required String? message,
    required Map<String, Object?> data,
  }) async {
    await Directory(paths.logs).create(recursive: true);
    final document = <String, Object?>{
      'time': _clock().toUtc().toIso8601String(),
      'level': level.name,
      'component': _safeToken(component),
      'event': _safeToken(event),
      if (message != null && message.isNotEmpty)
        'message': redactDiagnosticText(message, paths: paths),
      if (data.isNotEmpty) 'data': redactDiagnosticValue(data, paths: paths),
    };
    final line = '${jsonEncode(document)}\n';
    final bytes = utf8.encode(line).length;
    if (await _current.exists() &&
        await _current.length() + bytes > maximumBytes) {
      await _rotate();
    }
    await _current.writeAsString(line, mode: FileMode.append, flush: true);
  }

  Future<void> _rotate() async {
    if (maximumArchives <= 0) {
      if (await _current.exists()) await _current.delete();
      return;
    }
    for (var index = maximumArchives; index >= 1; index--) {
      final target = _archive(index);
      if (index == maximumArchives && await target.exists()) {
        await target.delete();
      }
      final source = index == 1 ? _current : _archive(index - 1);
      if (!await source.exists()) continue;
      if (await target.exists()) await target.delete();
      await source.rename(target.path);
    }
  }

  File _archive(int index) =>
      File('${paths.logs}${Platform.pathSeparator}still.$index.jsonl');

  @override
  Future<List<Map<String, Object?>>> recent({int limit = 100}) async {
    await _pending;
    if (limit <= 0 || !await _current.exists()) return const [];
    final lines = await _current.readAsLines();
    final values = <Map<String, Object?>>[];
    for (final line in lines.reversed.take(limit).toList().reversed) {
      try {
        final value = jsonDecode(line);
        if (value is Map) values.add(value.cast<String, Object?>());
      } on Object {
        // A partial final line after an abrupt process stop is ignored.
      }
    }
    return values;
  }
}

Object? redactDiagnosticValue(Object? value, {required PortablePaths paths}) {
  return switch (value) {
    String text => redactDiagnosticText(text, paths: paths),
    List values => [
      for (final item in values) redactDiagnosticValue(item, paths: paths),
    ],
    Map values => {
      for (final entry in values.entries)
        entry.key.toString(): _sensitiveKey(entry.key.toString())
            ? '<redacted>'
            : redactDiagnosticValue(entry.value, paths: paths),
    },
    _ => value,
  };
}

String redactDiagnosticText(String value, {required PortablePaths paths}) {
  var result = value.replaceAll(paths.root, '<still-data>');
  final userHome =
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  if (userHome != null && userHome.isNotEmpty) {
    result = result.replaceAll(userHome, '<user-home>');
  }
  result = result.replaceAll(
    RegExp(r'Bearer\s+[A-Za-z0-9._~+\-/]+=*', caseSensitive: false),
    'Bearer <redacted>',
  );
  result = result.replaceAllMapped(
    RegExp(r'''https?://[^\s"'<>]+''', caseSensitive: false),
    (match) => _redactUrl(match.group(0)!),
  );
  result = result.replaceAllMapped(
    RegExp(
      r'''(["']?(?:access_token|refresh_token|client_secret|api_key|password|token|secret)["']?\s*[:=]\s*)[^,\s}\]]+''',
      caseSensitive: false,
    ),
    (match) => '${match.group(1)}<redacted>',
  );
  return result.length <= 4096 ? result : '${result.substring(0, 4096)}…';
}

String _redactUrl(String source) {
  final uri = Uri.tryParse(source);
  if (uri == null || !uri.hasAuthority || uri.queryParameters.isEmpty) {
    return source;
  }
  final parameters = <String, String>{};
  for (final entry in uri.queryParameters.entries) {
    parameters[entry.key] = _sensitiveKey(entry.key)
        ? '<redacted>'
        : entry.value;
  }
  return uri.replace(queryParameters: parameters).toString();
}

bool _sensitiveKey(String value) => RegExp(
  r'(token|secret|password|authorization|api[_-]?key|credential)',
  caseSensitive: false,
).hasMatch(value);

String _safeToken(String value) {
  final normalized = value.toLowerCase().replaceAll(
    RegExp(r'[^a-z0-9_.-]'),
    '_',
  );
  return normalized.length <= 64 ? normalized : normalized.substring(0, 64);
}
