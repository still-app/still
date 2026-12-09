import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../services/source_manager.dart';

@immutable
class SourcePreviewPage {
  factory SourcePreviewPage({
    required String contentId,
    required Map<String, Object?> result,
    required bool connectionTest,
  }) {
    final rawToken = result['preview_token'];
    final rawCursor = result['next_cursor'];
    final rawItems = result['items'];
    if (rawToken is! String || rawItems is! List) {
      throw const FormatException('Invalid diagnostic preview payload');
    }
    final items = <Map<String, Object?>>[];
    for (final item in rawItems) {
      if (item is! Map) {
        throw const FormatException('Invalid diagnostic preview item');
      }
      items.add(
        Map<String, Object?>.unmodifiable(item.cast<String, Object?>()),
      );
    }
    return SourcePreviewPage._(
      contentId: contentId,
      token: rawToken,
      cursor: rawCursor is String ? rawCursor : null,
      connectionTest: connectionTest,
      items: List.unmodifiable(items),
    );
  }

  const SourcePreviewPage._({
    required this.contentId,
    required this.token,
    required this.cursor,
    required this.connectionTest,
    required this.items,
  });

  final String contentId, token;
  final String? cursor;
  final bool connectionTest;
  final List<Map<String, Object?>> items;
}

/// Owns diagnostic pages and their cache reads, not Home discovery cursors.
final class SourcePreviews {
  SourcePreviews(this.manager, this.changed);
  final SourceManager manager;
  final VoidCallback changed;
  final Map<String, SourcePreviewPage> _pages = {};
  final Map<String, int> _versions = {};
  final Map<(String, String, String), Future<String?>> _images = {};
  final Set<Future<void>> _pending = {};
  final Map<Completer<void>, (String, Timer)> _cooldowns = {};
  bool _accepting = true, _disposed = false;

  SourcePreviewPage? page(String instanceId) => _pages[instanceId];

  Future<T> _track<T>(Future<T> operation) {
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending.add(settled);
    unawaited(settled.whenComplete(() => _pending.remove(settled)));
    return operation;
  }

  Future<void> load(
    String instanceId,
    String contentId, {
    String? cursor,
    bool connectionTest = false,
  }) {
    if (!_accepting) throw StateError('sources_workspace_suspended');
    clear(instanceId);
    final version = _versions[instanceId]!;
    return _track(() async {
      final raw = await manager.exclusive(
        () => manager.request('diagnostic_preview', {
          'instance_id': instanceId,
          'content_id': contentId,
          'cursor': cursor,
          'limit': connectionTest ? 1 : 4,
        }),
        context: instanceId,
      );
      if (!_accepting || _versions[instanceId] != version) return;
      if (raw is! Map) {
        throw const FormatException('Invalid diagnostic preview response');
      }
      _pages[instanceId] = SourcePreviewPage(
        contentId: contentId,
        result: raw.cast<String, Object?>(),
        connectionTest: connectionTest,
      );
      changed();
    }());
  }

  Future<String?> image(
    String instanceId,
    SourcePreviewPage page,
    String itemId, {
    bool retry = false,
  }) {
    if (!_accepting || _disposed) return Future.value();
    final key = (instanceId, page.token, itemId);
    if (retry) _images.remove(key);
    return _images.putIfAbsent(
      key,
      () => _track(_loadImage(instanceId, page, itemId)),
    );
  }

  Future<String?> _loadImage(
    String instanceId,
    SourcePreviewPage page,
    String itemId,
  ) async {
    while (_accepting && identical(_pages[instanceId], page)) {
      try {
        final raw = await manager.exclusive(
          () => manager.request('diagnostic_preview_image', {
            'instance_id': instanceId,
            'content_id': page.contentId,
            'preview_token': page.token,
            'item_id': itemId,
          }),
          context: instanceId,
        );
        if (!_accepting || !identical(_pages[instanceId], page)) return null;
        if (raw is! Map || raw['path'] is! String) {
          throw const FormatException(
            'Invalid diagnostic preview image response',
          );
        }
        return raw['path'] as String;
      } on SourceDeferred catch (deferred) {
        final cooldown = Completer<void>();
        _cooldowns[cooldown] = (
          instanceId,
          Timer(
            Duration(milliseconds: deferred.milliseconds),
            cooldown.complete,
          ),
        );
        await cooldown.future;
        _cooldowns.remove(cooldown)?.$2.cancel();
      }
    }
    return null;
  }

  void clear(String instanceId) {
    _versions[instanceId] = (_versions[instanceId] ?? 0) + 1;
    _pages.remove(instanceId);
    _images.removeWhere((key, _) => key.$1 == instanceId);
    _wakeCooldowns(instanceId);
    if (!_disposed) changed();
  }

  void _wakeCooldowns([String? instanceId]) {
    for (final entry in _cooldowns.entries.toList()) {
      if (instanceId != null && entry.value.$1 != instanceId) continue;
      entry.value.$2.cancel();
      if (!entry.key.isCompleted) entry.key.complete();
      _cooldowns.remove(entry.key);
    }
  }

  Future<void> suspend() async {
    _accepting = false;
    for (final id in _pages.keys.toList()) {
      clear(id);
    }
    _images.clear();
    _wakeCooldowns();
    await Future.wait(_pending.toList());
  }

  void resume() {
    if (!_disposed) _accepting = true;
  }

  void dispose() {
    _accepting = false;
    _disposed = true;
    _wakeCooldowns();
    _pages.clear();
    _images.clear();
  }
}
