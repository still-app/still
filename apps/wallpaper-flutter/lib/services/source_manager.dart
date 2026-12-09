import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/source_instance.dart';
import '../models/source_plugin.dart';
import 'core_bridge.dart';
import 'directory_monitor.dart';
import 'download_policy.dart';

/// Owns source operations; configuration is committed by the Rust core.
class SourceManager extends ChangeNotifier {
  SourceManager(
    this.bridge, {
    this.onLibraryChanged,
    this.onPeerHydrate,
    DownloadPolicy? downloadPolicy,
    DateTime Function()? clock,
    this.maxConcurrentSources = 1,
  }) : _downloadPolicy = downloadPolicy ?? DownloadPolicy(),
       _clock = clock ?? DateTime.now {
    _monitor = DirectoryMonitor(
      onChanged: _foldersChanged,
      accept: _imageEvent,
      onError: (failure) {
        if (_disposed) return;
        operationContext = null;
        error = failure.toString();
        notifyListeners();
      },
    );
  }

  final CoreBridge bridge;
  final DownloadPolicy _downloadPolicy;
  final DateTime Function() _clock;
  final int maxConcurrentSources;
  Timer? _wifiRetryTimer;
  bool waitingForWifi = false;

  void downloadPreferencesChanged() {
    _wifiRetryTimer?.cancel();
    _wifiRetryTimer = null;
    waitingForWifi = false;
    if (!_disposed) notifyListeners();
  }

  void _waitForWifi() {
    waitingForWifi = true;
    _wifiRetryTimer ??= Timer(const Duration(seconds: 30), () {
      _wifiRetryTimer = null;
      if (!_disposed && !_suspended) {
        waitingForWifi = false;
        notifyListeners();
      }
    });
    if (!_disposed) notifyListeners();
  }

  final Future<void> Function()? onLibraryChanged;
  final Future<({int imported, int reused})> Function(
    List<SourceInstance> instances,
  )?
  onPeerHydrate;
  late final DirectoryMonitor _monitor;
  Completer<void>? _operation;
  int _waitingCommands = 0;
  bool _suspended = false;
  List<SourceInstance> instances = const [];
  int configurationRevision = 0;
  bool busy = false;
  String? error;
  String? operationContext;
  String? get globalError => operationContext == null ? error : null;
  String? rateLimitNotice;
  bool _disposed = false;
  final Map<(String, String), String?> _nextPages = {};
  final Set<(String, String)> _indexedFolders = {};
  final Map<(String, String), String> _failures = {};
  Map<(String, String), String> get failures => Map.unmodifiable(_failures);
  final Map<(String, String), Set<String>> _seenCursors = {};
  final Map<(String, String), Set<String>> _seenItems = {};
  final Map<(String, String), DateTime> _nextAttempts = {};
  final Map<(String, String), ({Map page, int nextOffset})> _pendingPages = {};
  Set<String> _searchablePluginIds = const {};
  Timer? _sourceRetryTimer;
  bool get waitingForSources => _nextAttempts.isNotEmpty;
  bool get hasSearchableSources => instances.any(
    (instance) =>
        instance.effectiveEnabled &&
        _searchablePluginIds.contains(instance.pluginId) &&
        instance.contents.any((content) => content.enabled),
  );

  void setSearchablePlugins(Iterable<String> pluginIds) {
    final next = Set<String>.unmodifiable(pluginIds);
    if (setEquals(next, _searchablePluginIds)) return;
    _searchablePluginIds = next;
    if (!_disposed) notifyListeners();
  }

  bool _deferred((String, String) key) =>
      _nextAttempts[key]?.isAfter(_clock()) ?? false;

  void _defer((String, String) key, int milliseconds) {
    _nextAttempts[key] = _clock().add(
      Duration(
        milliseconds: milliseconds.clamp(
          1,
          const Duration(days: 365).inMilliseconds,
        ),
      ),
    );
    _armSourceRetry();
    if (!_disposed) notifyListeners();
  }

  void _armSourceRetry() {
    _sourceRetryTimer?.cancel();
    _sourceRetryTimer = null;
    if (_disposed || _suspended || _nextAttempts.isEmpty) return;
    final next = _nextAttempts.values.reduce((a, b) => a.isBefore(b) ? a : b);
    _sourceRetryTimer = Timer(next.difference(_clock()), () {
      _sourceRetryTimer = null;
      _nextAttempts.removeWhere((_, date) => !date.isAfter(_clock()));
      if (_nextAttempts.isEmpty) rateLimitNotice = null;
      if (!_disposed) notifyListeners();
      _armSourceRetry();
    });
  }

  SourceUpdateReport? libraryReport;
  String? updatingSource;
  final Map<String, String> _activeInstanceLabels = {};
  bool isInstanceBusy(String instanceId) =>
      _activeInstanceLabels.containsKey(instanceId);
  String? activeLabelFor(String instanceId) =>
      _activeInstanceLabels[instanceId];

  Iterable<SourceInstance> _selected(Set<String> pluginIds) => instances.where(
    (instance) =>
        instance.effectiveEnabled && pluginIds.contains(instance.pluginId),
  );

  bool canUpdateLibrary(Set<String> pluginIds) => _selected(pluginIds).any(
    (instance) =>
        instance.folders.isNotEmpty ||
        instance.contents.any((content) => content.enabled),
  );

  bool hasUnfetchedFolders(Set<String> pluginIds) => _selected(pluginIds).any(
    (instance) => instance.folders.any(
      (folder) =>
          !_indexedFolders.contains((instance.id, folder)) &&
          !_failures.containsKey((instance.id, folder)),
    ),
  );

  bool hasUnfetched(Set<String> pluginIds) => _selected(pluginIds).any(
    (instance) =>
        instance.folders.any(
          (folder) =>
              !_indexedFolders.contains((instance.id, folder)) &&
              !_failures.containsKey((instance.id, folder)),
        ) ||
        instance.contents.any(
          (content) =>
              content.enabled &&
              !_deferred((instance.id, content.id)) &&
              !_failures.containsKey((instance.id, content.id)) &&
              !_nextPages.containsKey((instance.id, content.id)),
        ),
  );

  bool hasMore(Set<String> pluginIds) => _selected(pluginIds).any(
    (instance) => instance.contents.any(
      (content) =>
          content.enabled &&
          !_deferred((instance.id, content.id)) &&
          !_failures.containsKey((instance.id, content.id)) &&
          (_nextPages[(instance.id, content.id)] != null ||
              _pendingPages.containsKey((instance.id, content.id))),
    ),
  );

  /// Library discovery and downloads belong to the home page. Diagnostic
  /// previews never advance this independent pagination state.
  Future<void> updateLibrary(
    Set<String> pluginIds, {
    bool more = false,
    bool retry = false,
    bool onlyUnfetched = false,
    bool foldersOnly = false,
  }) async {
    await run(() async {
      var imported = 0;
      var reused = 0;
      var indexed = 0;
      var published = false;
      var wifiPaused = false;
      libraryReport = null;
      Future<void> processInstance(SourceInstance instance) async {
        if (wifiPaused || _suspended || _disposed) return;
        var instanceChanged = false;
        try {
          if (!more || retry) {
            for (final folder in instance.folders) {
              if (_suspended || _disposed) break;
              if (onlyUnfetched &&
                  _indexedFolders.contains((instance.id, folder)))
                continue;
              if (retry && !_failures.containsKey((instance.id, folder)))
                continue;
              updatingSource = instance.name;
              _activeInstanceLabels[instance.id] = instance.name;
              notifyListeners();
              try {
                final result = await request('add_folder', {
                  'instance_id': instance.id,
                  'path': folder,
                }) as Map;
                indexed += result['indexed']! as int;
                instanceChanged = true;
                _failures.remove((instance.id, folder));
                _indexedFolders.add((instance.id, folder));
              } catch (failure) {
                _failures[(instance.id, folder)] = '${instance.name}: $failure';
              }
            }
          }
          if (!foldersOnly && !_suspended && !_disposed) {
            for (final content in instance.contents.where(
              (value) => value.enabled,
            )) {
              if (wifiPaused || _suspended || _disposed) break;
              final key = (instance.id, content.id);
              if (onlyUnfetched &&
                  (_nextPages.containsKey(key) ||
                      _pendingPages.containsKey(key) ||
                      _failures.containsKey(key)))
                continue;
              if (_deferred(key)) continue;
              final cursor = more ? _nextPages[key] : null;
              final failedBefore = _failures.containsKey(key);
              if (more &&
                  (failedBefore && !retry ||
                      cursor == null &&
                          !_pendingPages.containsKey(key) &&
                          !(retry && failedBefore)))
                continue;
              if (!more) {
                _pendingPages.remove(key);
                _nextPages.remove(key);
                _seenCursors.remove(key);
                _seenItems.remove(key);
              }
              if (cursor != null) (_seenCursors[key] ??= {}).add(cursor);
              final label = '${instance.name} · ${content.name}';
              updatingSource = label;
              _activeInstanceLabels[instance.id] = label;
              notifyListeners();
              final pendingPage = _pendingPages.remove(key);
              final startOffset = pendingPage?.nextOffset ?? 0;
              try {
                final page =
                    pendingPage?.page ??
                    await request('preview', {
                      'instance_id': instance.id,
                      'content_id': content.id,
                      'cursor': cursor,
                      'limit': 12,
                    }) as Map;
                if (_suspended || _disposed) {
                  _pendingPages[key] = (page: page, nextOffset: startOffset);
                  break;
                }
                final batch = await _importPageInBatches(
                  instanceId: instance.id,
                  contentId: content.id,
                  page: page,
                  startOffset: startOffset,
                  shouldStop: () => _suspended || _disposed,
                  onWaveImported: () async {
                    await onLibraryChanged?.call();
                    published = true;
                    instanceChanged = false;
                  },
                );
                if (batch.stoppedEarly) {
                  _pendingPages[key] = (
                    page: page,
                    nextOffset: batch.nextOffset,
                  );
                  break;
                }
                final batchImported = batch.imported;
                final batchReused = batch.reused;
                final batchSkipped = batch.skipped;
                final batchSucceeded = batchImported + batchReused;
                imported += batchImported;
                reused += batchReused;
                final failed = batch.failed;
                final retryAfterMs = batch.retryAfterMs;
                if (retryAfterMs > 0) {
                  _pendingPages[key] = (
                    page: page,
                    nextOffset: batch.nextOffset,
                  );
                  _nextPages.putIfAbsent(key, () => cursor);
                  _defer(key, retryAfterMs);
                }
                // Only mark the source as failed when an entire page produced no
                // usable images and nothing was intentionally filtered out.
                if (failed.isNotEmpty &&
                    batchSucceeded == 0 &&
                    batchSkipped == 0) {
                  _failures[key] = '$label: ${failed.join('\n')}';
                } else {
                  _failures.remove(key);
                }
                if (retryAfterMs == 0 &&
                    (failed.isEmpty ||
                        batchSucceeded > 0 ||
                        batchSkipped > 0)) {
                  final next = page['next_cursor'] as String?;
                  final items = ((page['items'] as List?) ?? const [])
                      .map((item) => (item as Map)['id']! as String)
                      .toSet();
                  final seen = _seenItems[key] ??= {};
                  if (seen.length > 2000) seen.clear();
                  final repeated =
                      items.isNotEmpty && items.every(seen.contains);
                  seen.addAll(items);
                  _nextPages[key] =
                      repeated ||
                          next == cursor ||
                          (_seenCursors[key]?.contains(next) ?? false)
                      ? null
                      : next;
                }
              } on SourceDeferred catch (deferred) {
                _defer(key, deferred.milliseconds);
              } on CoreBridgeRequestException catch (failure) {
                if (failure.message.toLowerCase().contains('preview expired')) {
                  // A long provider cooldown or an external preview can expire
                  // the saved token. Refresh this page without losing its place.
                  _pendingPages.remove(key);
                  if (cursor == null) _nextPages.remove(key);
                  _defer(key, 1);
                } else {
                  _failures[key] = '$label: $failure';
                }
              } on WifiRequired {
                // A paused network is not a broken source and does not consume
                // this page. Local folders and other offline work can continue.
                wifiPaused = true;
                break;
              } catch (failure) {
                _failures[key] = '$label: $failure';
              }
            }
          }
          if (instanceChanged) {
            // Publish completed sources while slower providers are still
            // fetching. One slow catalog must not hide already usable files.
            await onLibraryChanged?.call();
            published = true;
          }
        } finally {
          _activeInstanceLabels.remove(instance.id);
          updatingSource = _activeInstanceLabels.isEmpty
              ? null
              : _activeInstanceLabels.values.first;
          if (!_disposed) notifyListeners();
        }
      }

      try {
        if (!foldersOnly && !retry && onPeerHydrate != null) {
          try {
            final hydrated = await onPeerHydrate!(
              _selected(pluginIds).toList(growable: false),
            );
            imported += hydrated.imported;
            reused += hydrated.reused;
            if (hydrated.imported + hydrated.reused > 0) {
              await onLibraryChanged?.call();
              published = true;
            }
          } on Object {
            // Peer cache hydration is best-effort and never blocks sources.
          }
        }
        final queue = _selected(pluginIds).toList();
        final concurrency = maxConcurrentSources.clamp(1, 6);
        if (concurrency <= 1 || queue.length <= 1) {
          for (final instance in queue) {
            if (wifiPaused || _suspended || _disposed) break;
            await processInstance(instance);
          }
        } else {
          var nextIndex = 0;
          Future<void> worker() async {
            while (nextIndex < queue.length &&
                !wifiPaused &&
                !_suspended &&
                !_disposed) {
              final instance = queue[nextIndex++];
              await processInstance(instance);
            }
          }

          await Future.wait([
            for (var i = 0; i < concurrency && i < queue.length; i++) worker(),
          ]);
        }
        if (!published && !_suspended && !_disposed) {
          await onLibraryChanged?.call();
        }
      } finally {
        updatingSource = null;
        _activeInstanceLabels.clear();
        libraryReport = SourceUpdateReport(
          imported,
          reused,
          indexed,
          _failures.values.toList(),
        );
      }
    });
  }

  static const int _feedImportBatchSize = 4;

  String get _feedBrowseQuality =>
      _downloadPolicy.quality == 'space_saver' ? 'space_saver' : 'preview';

  Future<
    ({
      int imported,
      int reused,
      int skipped,
      int retryAfterMs,
      bool stoppedEarly,
      int nextOffset,
      List<String> failed,
      List<String> assetIds,
    })
  >
  _importPageInBatches({
    required String instanceId,
    required String contentId,
    required Map page,
    int startOffset = 0,
    String? query,
    bool Function()? shouldStop,
    Future<void> Function()? onWaveImported,
  }) async {
    final pageItems = (page['items'] as List?) ?? const [];
    final totalItems = pageItems.length;
    final useMicroBatches = totalItems > _feedImportBatchSize;
    final totalWaves = useMicroBatches ? totalItems : 1;
    var imported = 0;
    var reused = 0;
    var skipped = 0;
    var retryAfterMs = 0;
    var stoppedEarly = false;
    final failed = <String>[];
    final assetIds = <String>[];

    var offset = startOffset < totalWaves ? startOffset : 0;
    for (; offset < totalWaves; offset += _feedImportBatchSize) {
      if (shouldStop?.call() ?? false) {
        stoppedEarly = true;
        break;
      }
      final result = await request('import', {
        'instance_id': instanceId,
        'content_id': contentId,
        'preview_token': page['preview_token'],
        'quality': _feedBrowseQuality,
        if (query != null) 'query': query,
        if (useMicroBatches) ...{
          'offset': offset,
          'batch_size': _feedImportBatchSize,
        },
      }) as Map;
      final waveImported = result['imported']! as int;
      final waveReused = result['reused']! as int;
      final waveSkipped = (result['skipped'] as num?)?.toInt() ?? 0;
      imported += waveImported;
      reused += waveReused;
      skipped += waveSkipped;
      final waveIds = (result['assetIds'] as List?)?.cast<String>() ?? const [];
      assetIds.addAll(waveIds);
      final waveFailed =
          (result['failed'] as List?)?.cast<String>() ?? const [];
      failed.addAll(waveFailed);
      retryAfterMs = (result['retryAfterMs'] as num?)?.toInt() ?? 0;
      if (waveImported + waveReused > 0) {
        await onWaveImported?.call();
      }
      if (retryAfterMs > 0) {
        if (waveFailed.isEmpty) {
          offset += _feedImportBatchSize;
        }
        break;
      }
    }

    return (
      imported: imported,
      reused: reused,
      skipped: skipped,
      retryAfterMs: retryAfterMs,
      stoppedEarly: stoppedEarly,
      nextOffset: offset,
      failed: failed,
      assetIds: assetIds,
    );
  }

  Future<Object?> request(
    String command, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (const {
      'preview',
      'preview_image',
      'diagnostic_preview',
      'diagnostic_preview_image',
      'import',
    }.contains(command)) {
      try {
        if (waitingForWifi) throw const WifiRequired();
        await _downloadPolicy.check();
      } on WifiRequired {
        _waitForWifi();
        rethrow;
      }
    }
    try {
      if (command == 'preview') {
        final key = (
          arguments['instance_id'] as String,
          arguments['content_id'] as String,
        );
        if (_pendingPages.remove(key) != null && _nextPages[key] == null) {
          _nextPages.remove(key);
        }
      }
      final qualityForCommand = _downloadPolicy.quality;
      final (minWidth, minHeight) = _downloadPolicy.minDimensions;
      return await bridge.request('sources', {
        'command': command,
        ...arguments,
        if (command == 'import' ||
            command == 'preview_image' ||
            command == 'diagnostic_preview_image')
          'quality': arguments['quality'] ?? qualityForCommand,
        if (command == 'import') ...{
          'landscape_only': _downloadPolicy.landscapeOnly,
          if (minWidth > 0 && minHeight > 0) ...{
            'min_width': minWidth,
            'min_height': minHeight,
          },
        },
      });
    } on CoreBridgeRequestException catch (failure) {
      final match = RegExp(r'^source_deferred:(\d+)$')
          .firstMatch(failure.message);
      if (match != null) {
        final delay = int.parse(match[1]!);
        if (const {'preview', 'import', 'preview_image'}.contains(command)) {
          if (arguments['instance_id'] case final String instanceId) {
            if (arguments['content_id'] case final String contentId) {
              _defer((instanceId, contentId), delay);
            }
          }
        }
        throw SourceDeferred(delay);
      }
      rethrow;
    }
  }

  Future<void> load() async {
    if (!bridge.available) return;
    final value = await request('list_instances');
    if (value is! List) throw const FormatException('Invalid source instances');
    if (_disposed) return;
    _indexedFolders.clear();
    _nextPages.clear();
    _seenCursors.clear();
    _seenItems.clear();
    _failures.clear();
    _nextAttempts.clear();
    rateLimitNotice = null;
    _pendingPages.clear();
    _armSourceRetry();
    libraryReport = null;
    instances = List.unmodifiable(
      value.map(
        (item) =>
            SourceInstance.fromJson((item as Map).cast<String, Object?>()),
      ),
    );
    configurationRevision++;
    // Accepted commits may hydrate while maintenance is draining. Keep their
    // snapshot current without reopening filesystem ingress before resume.
    if (!_suspended) {
      unawaited(
        _monitor.update({
          for (final instance in instances.where(
            (value) => value.effectiveEnabled,
          ))
            ...instance.folders,
        }),
      );
    }
    notifyListeners();
  }

  /// The sole source admission boundary. Explicit commands wait for the current
  /// operation and propagate failures; maintenance closes admission immediately.
  Future<T> exclusive<T>(Future<T> Function() action, {String? context}) async {
    _waitingCommands++;
    try {
      while (_operation != null && !_disposed && !_suspended) {
        await _operation!.future;
      }
      if (_disposed || _suspended)
        throw StateError('Source operations are suspended');
      return await _perform(action, context: context);
    } finally {
      _waitingCommands--;
      if (!_disposed) notifyListeners();
    }
  }

  Future<T> _perform<T>(Future<T> Function() action, {String? context}) async {
    final operation = Completer<void>();
    _operation = operation;
    busy = true;
    operationContext = context;
    error = null;
    rateLimitNotice = null;
    notifyListeners();
    try {
      return await action();
    } finally {
      busy = false;
      _operation = null;
      operation.complete();
      if (!_disposed) notifyListeners();
    }
  }

  /// Background feed work publishes its diagnostic state; explicit editor and
  /// installation commands use [exclusive] and acknowledge only real success.
  Future<T?> run<T>(Future<T> Function() action, {String? context}) async {
    if (busy || _waitingCommands > 0 || _disposed || _suspended) return null;
    try {
      return await _perform(action, context: context);
    } on SourceDeferred catch (deferred) {
      rateLimitNotice = deferred.toString();
    } on WifiRequired {
      // The download policy exposes its own waiting state.
    } catch (failure) {
      error = failure.toString();
    }
    if (!_disposed) notifyListeners();
    return null;
  }

  Future<void> _foldersChanged(Set<String> roots) async {
    if (_disposed || _suspended) return;
    try {
      await exclusive(() async {
        for (final instance in instances.where(
          (value) => value.effectiveEnabled,
        )) {
          for (final folder in instance.folders.where(roots.contains)) {
            if (!await Directory(folder).exists()) continue;
            await request('add_folder', {
              'instance_id': instance.id,
              'path': folder,
            });
          }
        }
        await onLibraryChanged?.call();
      });
    } catch (failure) {
      if (_disposed || _suspended) return;
      error = failure.toString();
      operationContext = null;
      notifyListeners();
    }
  }

  void abortForQuit() {
    _sourceRetryTimer?.cancel();
    _sourceRetryTimer = null;
    _wifiRetryTimer?.cancel();
    _wifiRetryTimer = null;
    _suspended = true;
  }

  Future<void> suspend() async {
    abortForQuit();
    await _operation?.future;
    await _monitor.update({});
  }

  void resume() {
    _suspended = false;
    unawaited(
      _monitor.update({
        for (final instance in instances.where(
          (value) => value.effectiveEnabled,
        ))
          ...instance.folders,
      }),
    );
    _armSourceRetry();
    downloadPreferencesChanged();
  }

  Future<OnlineSearchResult> searchOnline(
    String query, {
    Set<String>? pluginIds,
    int limit = 12,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || !bridge.available || _disposed || _suspended) {
      return const OnlineSearchResult();
    }
    return exclusive(() async {
      var imported = 0;
      var reused = 0;
      final assetIds = <String>[];
      final failures = <String>[];
      final queue = instances
          .where(
            (instance) =>
                instance.effectiveEnabled &&
                _searchablePluginIds.contains(instance.pluginId) &&
                (pluginIds == null || pluginIds.contains(instance.pluginId)) &&
                instance.contents.any((c) => c.enabled),
          )
          .toList();
      for (final instance in queue) {
        if (_disposed || _suspended) break;
        for (final content in instance.contents.where((c) => c.enabled)) {
          if (_disposed || _suspended) break;
          final label = '${instance.name} · ${content.name}';
          updatingSource = label;
          _activeInstanceLabels[instance.id] = label;
          notifyListeners();
          try {
            final page = await request('preview', {
              'instance_id': instance.id,
              'content_id': content.id,
              'query': trimmed,
              'limit': limit,
            }) as Map;
            final batch = await _importPageInBatches(
              instanceId: instance.id,
              contentId: content.id,
              page: page,
              query: trimmed,
              onWaveImported: () async {
                await onLibraryChanged?.call();
              },
            );
            final batchImported = batch.imported;
            final batchReused = batch.reused;
            imported += batchImported;
            reused += batchReused;
            assetIds.addAll(batch.assetIds);
            final failed = batch.failed;
            if (failed.isNotEmpty && batchImported + batchReused == 0) {
              failures.add('$label: ${failed.join('\n')}');
            }
          } on WifiRequired {
            rethrow;
          } on SourceDeferred catch (deferred) {
            failures.add('$label: $deferred');
          } catch (failure) {
            failures.add('$label: $failure');
          } finally {
            _activeInstanceLabels.remove(instance.id);
            updatingSource = _activeInstanceLabels.isEmpty
                ? null
                : _activeInstanceLabels.values.first;
            if (!_disposed) notifyListeners();
          }
        }
      }
      updatingSource = null;
      return OnlineSearchResult(
        imported: imported,
        reused: reused,
        assetIds: assetIds,
        failures: failures,
      );
    }, context: 'search');
  }

  Future<void> save(String command, Map<String, Object?> arguments) async {
    await request(command, arguments);
    await load();
  }

  @override
  void dispose() {
    _sourceRetryTimer?.cancel();
    _wifiRetryTimer?.cancel();
    _disposed = true;
    _monitor.dispose();
    super.dispose();
  }
}

class SourceDeferred implements Exception {
  const SourceDeferred(this.milliseconds);
  final int milliseconds;
  @override
  String toString() =>
      'Source request limit reached; retry in ${(milliseconds / 1000).ceil()} seconds.';
}

@immutable
class OnlineSearchResult {
  const OnlineSearchResult({
    this.imported = 0,
    this.reused = 0,
    this.assetIds = const [],
    this.failures = const [],
  });
  final int imported;
  final int reused;
  final List<String> assetIds;
  final List<String> failures;
  int get totalFound => imported + reused;
}

@immutable
class SourceUpdateReport {
  SourceUpdateReport(
    this.imported,
    this.reused,
    this.indexed,
    List<String> failures,
  ) : failures = List.unmodifiable(failures);

  final int imported;
  final int reused;
  final int indexed;
  final List<String> failures;
}

bool _imageEvent(FileSystemEvent event) {
  bool image(String path) =>
      RegExp(r'\.(jpe?g|png|webp|bmp)$', caseSensitive: false).hasMatch(path);
  return event.isDirectory ||
      image(event.path) ||
      event is FileSystemMoveEvent &&
          event.destination != null &&
          image(event.destination!);
}

Map<String, Object?> settingDefaults(List<PluginSetting> settings) => {
  for (final field in settings)
    if (field.type != PluginSettingType.secret && field.defaultValue != null)
      field.id: field.defaultValue,
};
