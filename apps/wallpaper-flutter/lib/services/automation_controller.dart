import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../models/automation_config.dart';
import '../models/core_rule_action.dart';
import '../models/rotation_rule.dart';
import '../models/wallpaper_asset.dart';
import 'core_bridge.dart';
import 'wallpaper_execution_queue.dart';

/// One policy document, one automatic timer and one queue for native mutations.
class AutomationController extends ChangeNotifier {
  AutomationController({
    required this.core,
    required this.configurationPath,
    required this.displayIds,
    required this.applyAction,
    this.galleryOrder,
    this.currentAssetId,
  }) {
    execution = WallpaperExecutionQueue(onChanged: _notify);
  }

  final CoreBridge core;
  final String configurationPath;
  final List<String> Function() displayIds;
  final Future<void> Function(CoreRuleAction, WallpaperExecutionLease)
  applyAction;
  final List<WallpaperAsset> Function()? galleryOrder;
  final String? Function()? currentAssetId;
  late final WallpaperExecutionQueue execution;
  AutomationDocument? _document;
  Future<void> _configurationTail = Future.value();
  Timer? _timer, _fileDebounce;
  Duration? _pendingDelay;
  StreamSubscription<FileSystemEvent>? _fileChanges;
  final Set<String> _pendingEvents = {};
  bool _requestedPause = false,
      _invalid = false,
      _maintenance = false,
      _disposed = false;
  int _pauseRequests = 0;
  int _intentGeneration = 0;
  String? error;

  /// Changes whenever a newer master-state intent supersedes an Undo memento.
  int get intentGeneration => _intentGeneration;
  AutomationConfig? get config => _document?.config;
  String? get revision => _document?.revision;
  bool get accepting => !_maintenance && !_disposed;
  bool get available =>
      core.available &&
      config != null &&
      !_invalid &&
      !_maintenance &&
      !_disposed;
  bool get enabled => available && config!.enabled && !_requestedPause;
  bool get applying =>
      execution.running == WallpaperExecutionKind.automatic ||
      execution.running == WallpaperExecutionKind.rotationStep;
  Future<void> get idle => Future.wait([execution.idle, _configurationTail]);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<T> _configure<T>(Future<T> Function() operation) {
    final result = _configurationTail.then((_) => operation());
    _configurationTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  Future<AutomationDocument> _read([
    Map<String, Object?> legacy = const {},
  ]) async {
    final response = await core.request('get_automation', {'legacy': legacy});
    if (response is! Map)
      throw const FormatException(
        'Core returned an invalid automation document',
      );
    return AutomationDocument.fromJson(response.cast<String, Object?>());
  }

  Future<void> initialize(Map<String, Object?> legacy) async {
    if (!core.available) {
      error = 'core_unavailable';
      _notify();
      return;
    }
    try {
      _document = await _read(legacy);
      _invalid = false;
      error = null;
      _watchFile();
      _notify();
    } catch (caught) {
      _invalid = true;
      error = caught.toString();
      _watchFile();
      _notify();
    }
  }

  Future<void> start() async {
    if (enabled) await event('startup', scheduleNext: false);
    if (enabled) await event('timer');
  }

  Future<bool> reload({bool schedule = true}) => _configure(() async {
    if (_disposed || _maintenance || !core.available) return false;
    try {
      final document = await _read();
      final changed = document.revision != revision;
      if (changed) {
        _intentGeneration++;
        execution.invalidateAutomatic();
        if (_pauseRequests == 0) _requestedPause = false;
      }
      _document = document;
      _invalid = false;
      error = null;
      if (changed && (schedule || _pendingEvents.isNotEmpty))
        _schedule(Duration.zero);
      _watchFile();
      _notify();
      return true;
    } catch (caught) {
      _invalid = true;
      error = caught.toString();
      _timer?.cancel();
      execution.invalidateAutomatic();
      _notify();
      return false;
    }
  });

  Future<bool> update(
    AutomationConfig Function(AutomationConfig) change, {
    bool schedule = true,
  }) => _update(change, schedule: schedule);

  Future<bool> _update(
    AutomationConfig Function(AutomationConfig) change, {
    required bool schedule,
    bool trackMasterChange = true,
    int? ifIntentGeneration,
    void Function()? claimIntent,
    void Function(int previous, int current)? observeExternalIntent,
  }) => _configure(() async {
    if (_disposed || _maintenance || !core.available) return false;
    if (ifIntentGeneration != null && ifIntentGeneration != _intentGeneration)
      return false;
    try {
      // Read immediately before editing so external advanced fields survive.
      final latest = await _read();
      if (latest.revision != revision) {
        // A watcher may not yet have reported an external edit. Observe it
        // before claiming a conditional restoration against the old document.
        final previousGeneration = _intentGeneration++;
        observeExternalIntent?.call(previousGeneration, _intentGeneration);
        execution.invalidateAutomatic();
        if (_pauseRequests == 0) _requestedPause = false;
        _document = latest;
      }
      if (ifIntentGeneration != null &&
          ifIntentGeneration != _intentGeneration) {
        _notify();
        return false;
      }
      final changed = change(latest.config);
      claimIntent?.call();
      if (trackMasterChange && changed.enabled != latest.config.enabled) {
        _intentGeneration++;
      }
      final response = await core.request('save_automation', {
        'config': changed.toJson(),
        'expected_revision': latest.revision,
      });
      if (response is! Map)
        throw const FormatException(
          'Core returned an invalid automation document',
        );
      _document = AutomationDocument.fromJson(response.cast<String, Object?>());
      _invalid = false;
      error = null;
      execution.invalidateAutomatic();
      if (schedule) _schedule(Duration.zero);
      _notify();
      return true;
    } catch (caught) {
      error = caught.toString();
      _notify();
      return false;
    }
  });

  Future<bool> setEnabled(
    bool value, {
    bool startImmediately = false,
    DateTime? resumeAfter,
    int? ifIntentGeneration,
  }) async {
    if (_disposed || _maintenance) return false;
    if (ifIntentGeneration != null && ifIntentGeneration != _intentGeneration)
      return false;
    int? claimedGeneration;
    var pauseStarted = false;
    void claimIntent() {
      claimedGeneration = ++_intentGeneration;
      if (!value) {
        pauseStarted = true;
        _pauseRequests++;
        _requestedPause = true;
        _pendingDelay = null;
        _timer?.cancel();
        execution.invalidateAutomatic();
        _notify();
      }
    }

    // Unconditional user intents take effect immediately, including while an
    // older configuration read/save or native Undo is still awaiting I/O.
    if (ifIntentGeneration == null) claimIntent();
    final saved = await _update(
      (config) => config.copyWith(
        enabled: value,
        resumeAfter: resumeAfter,
        clearResumeAfter: value && resumeAfter == null,
      ),
      schedule: false,
      trackMasterChange: false,
      ifIntentGeneration: ifIntentGeneration,
      claimIntent: ifIntentGeneration == null ? null : claimIntent,
      observeExternalIntent: (previous, current) {
        // An unconditional action deliberately edits the latest document. If
        // nothing newer arrived during its read, it remains the current intent.
        if (claimedGeneration == previous) claimedGeneration = current;
      },
    );
    if (pauseStarted) _pauseRequests--;
    final stillCurrent = claimedGeneration == _intentGeneration;
    if (saved && value && stillCurrent && _pauseRequests == 0) {
      _requestedPause = false;
    }
    _notify();
    if (saved && value && stillCurrent && _pauseRequests == 0) {
      if (startImmediately && config?.defaultPolicy?.rule.enabled == true) {
        await rotateNow(automatic: true);
      } else {
        _schedule(Duration.zero);
      }
    }
    return saved;
  }

  Future<T?> manual<T>(
    WallpaperExecutionKind kind,
    Future<T> Function(WallpaperExecutionLease) action, {
    bool pauseAutomation = true,
  }) {
    if (_disposed || _maintenance) return Future<T?>.value();
    final pause = pauseAutomation ? setEnabled(false) : Future.value(true);
    return execution
        .run(kind, (lease) async {
          await pause;
          // A malformed automation file must not prevent a local manual setting.
          // The in-memory pause is already effective, and its error remains visible.
          lease.checkpoint();
          return action(lease);
        })
        .whenComplete(() {
          if (!pauseAutomation) _schedule(Duration.zero);
        });
  }

  Future<void> rotateNow({bool automatic = false}) async {
    if (!available || config?.defaultPolicyId == null) return;
    final kind = automatic
        ? WallpaperExecutionKind.automatic
        : WallpaperExecutionKind.rotationStep;
    await execution.run(kind, (lease) async {
      await _configurationTail;
      lease.checkpoint();
      final id = config?.defaultPolicyId;
      if (id == null || (automatic && !enabled)) return;
      await _planAndApply('manual', lease, forceId: id);
    });
    _schedule(Duration.zero);
  }

  Future<void> event(String event, {bool scheduleNext = true}) async {
    if (_disposed || _maintenance || !enabled || !_pendingEvents.add(event))
      return;
    try {
      await execution.run(WallpaperExecutionKind.automatic, (lease) async {
        await _configurationTail;
        lease.checkpoint();
        if (!await reload(schedule: false) || !enabled) return;
        lease.checkpoint();
        await _planAndApply(event, lease, scheduleNext: scheduleNext);
      });
    } finally {
      _pendingEvents.remove(event);
      if (_pendingEvents.isEmpty) {
        final delay = _pendingDelay;
        if (delay != null) {
          _pendingDelay = null;
          _schedule(delay);
        }
      }
    }
  }

  Future<void> _planAndApply(
    String event,
    WallpaperExecutionLease lease, {
    String? forceId,
    bool scheduleNext = false,
  }) async {
    try {
      final response = await core.request('plan_rules', {
        'event': event,
        'now': _localTime(DateTime.now()),
        'display_ids': displayIds(),
        if (forceId != null) 'force_rule_id': forceId,
      });
      if (response is! Map || response['actions'] is! List) {
        throw const FormatException('Core returned an invalid automation plan');
      }
      lease.checkpoint();
      for (final item in response['actions'] as List) {
        lease.beginTransaction();
        final planned = CoreRuleAction.fromJson(
          (item as Map).cast<String, Object?>(),
        );
        await applyAction(_resolveSequentialGalleryAction(planned), lease);
      }
      error = null;
      if (scheduleNext) {
        final delay = response['nextCheckSeconds'];
        _schedule(
          (response['actions'] as List).isNotEmpty
              ? Duration.zero
              : Duration(seconds: delay is int ? delay.clamp(1, 86400) : 60),
        );
      }
    } on WallpaperExecutionReplan {
      // A completed native operation has just recovered its history. Its old
      // plan is obsolete; compute the next action from that recovered state.
      error = null;
      _schedule(Duration.zero);
    } on WallpaperExecutionCancelled {
      rethrow;
    } catch (caught) {
      error = caught.toString();
      if (scheduleNext) _schedule(const Duration(minutes: 1));
    } finally {
      _notify();
    }
  }

  CoreRuleAction _resolveSequentialGalleryAction(CoreRuleAction action) {
    final defaultRule = config?.defaultPolicy?.rule;
    if (defaultRule == null ||
        action.ruleId != config?.defaultPolicyId ||
        defaultRule.selectionMode != RotationSelectionMode.sequential ||
        galleryOrder == null) {
      return action;
    }
    final favoritesOnly =
        defaultRule.sources.length == 1 &&
        defaultRule.sources.single.kind == RotationCandidateKind.favorites;
    final candidates = galleryOrder!()
        .where(
          (asset) =>
              (!favoritesOnly || asset.favorite) &&
              asset.assetPath.isNotEmpty &&
              File(asset.assetPath).existsSync(),
        )
        .toList(growable: false);
    if (candidates.isEmpty) return action;
    final currentId = currentAssetId?.call();
    final currentIndex = currentId == null
        ? -1
        : candidates.indexWhere((asset) => asset.id == currentId);
    final next = candidates[(currentIndex + 1) % candidates.length];
    return CoreRuleAction(
      ruleId: action.ruleId,
      assetId: next.id,
      title: next.title,
      imagePath: next.assetPath,
      sourcePageUrl: next.sourceUri.isEmpty
          ? action.sourcePageUrl
          : next.sourceUri,
      displayIds: action.displayIds,
      placement: action.placement,
      adaptation: action.adaptation,
    );
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    if (_disposed || _maintenance || !enabled) return;
    if (_pendingEvents.isNotEmpty) {
      if (_pendingDelay == null || delay < _pendingDelay!)
        _pendingDelay = delay;
      return;
    }
    _timer = Timer(delay, () => unawaited(event('timer')));
  }

  void _watchFile() {
    if (_disposed || _maintenance || _fileChanges != null) return;
    try {
      _fileChanges = File(configurationPath).parent.watch().listen(
        (event) {
          if (File(event.path).absolute.path !=
              File(configurationPath).absolute.path)
            return;
          _fileDebounce?.cancel();
          _fileDebounce = Timer(
            const Duration(milliseconds: 200),
            () => unawaited(reload()),
          );
        },
        onError: (Object caught) {
          final changes = _fileChanges;
          _fileChanges = null;
          unawaited(changes?.cancel());
          error = 'automation_watch_failed:$caught';
          _notify();
        },
        onDone: () {
          _fileChanges = null;
        },
      );
    } on FileSystemException catch (caught) {
      error = 'automation_watch_failed:$caught';
    }
  }

  Future<void> suspend() async {
    _maintenance = true;
    _pendingDelay = null;
    _timer?.cancel();
    _fileDebounce?.cancel();
    execution.suspend();
    await _fileChanges?.cancel();
    _fileChanges = null;
    await idle;
  }

  Future<void> resume() async {
    if (_disposed) return;
    _maintenance = false;
    execution.resume();
    await reload(schedule: false);
    _watchFile();
    _schedule(Duration.zero);
  }

  Future<bool> applyJson(String source, {required String expectedRevision}) {
    if (_disposed || _maintenance || !core.available)
      return Future.value(false);
    final intent = ++_intentGeneration;
    return _configure(() async {
      if (_disposed || _maintenance || !core.available) return false;
      try {
        final value = jsonDecode(source);
        if (value is! Map)
          throw const FormatException('Configuration must be a JSON object');
        final response = await core.request('save_automation', {
          'config': value,
          'expected_revision': expectedRevision,
        });
        if (response is! Map)
          throw const FormatException(
            'Core returned an invalid automation document',
          );
        _document = AutomationDocument.fromJson(
          response.cast<String, Object?>(),
        );
        _invalid = false;
        error = null;
        if (intent == _intentGeneration && _pauseRequests == 0) {
          _requestedPause = false;
        }
        execution.invalidateAutomatic();
        _schedule(Duration.zero);
        _notify();
        return true;
      } catch (caught) {
        error = caught.toString();
        _notify();
        return false;
      }
    });
  }

  Future<bool> restoreLastValid() {
    if (_disposed || _maintenance || !core.available)
      return Future.value(false);
    final intent = ++_intentGeneration;
    return _configure(() async {
      if (_disposed || _maintenance || !core.available) return false;
      try {
        final response = await core.request('restore_automation');
        if (response is! Map)
          throw const FormatException(
            'Core returned an invalid automation document',
          );
        _document = AutomationDocument.fromJson(
          response.cast<String, Object?>(),
        );
        _invalid = false;
        error = null;
        if (intent == _intentGeneration && _pauseRequests == 0) {
          _requestedPause = !config!.enabled;
        }
        execution.invalidateAutomatic();
        _schedule(Duration.zero);
        _notify();
        return true;
      } catch (caught) {
        error = caught.toString();
        _notify();
        return false;
      }
    });
  }

  Future<({String text, String revision})> readEditingSource() async {
    final file = File(configurationPath);
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('automation.json must be a regular file');
    }
    final input = await file.open();
    try {
      final bytes = await input.read(1024 * 1024 + 1);
      if (bytes.length > 1024 * 1024)
        throw const FormatException('Configuration exceeds 1 MiB');
      return (
        text: utf8.decode(bytes),
        revision: sha256.convert(bytes).toString(),
      );
    } finally {
      await input.close();
    }
  }

  Future<Map<String, Object?>> previewJson(
    String source, {
    String event = 'timer',
  }) async {
    final value = jsonDecode(source);
    if (value is! Map)
      throw const FormatException('Configuration must be a JSON object');
    final response = await core.request('preview_automation', {
      'config': value,
      'event': event,
      'now': _localTime(DateTime.now()),
      'display_ids': displayIds(),
    });
    if (response is! Map)
      throw const FormatException(
        'Core returned an invalid automation preview',
      );
    return response.cast<String, Object?>();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _fileDebounce?.cancel();
    unawaited(_fileChanges?.cancel());
    execution.dispose();
    super.dispose();
  }
}

String _localTime(DateTime time) {
  final offset = time.timeZoneOffset,
      minutes = time.timeZoneOffset.inMinutes.abs();
  final suffix =
      '${offset.isNegative ? '-' : '+'}${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';
  return '${time.toIso8601String()}$suffix';
}
