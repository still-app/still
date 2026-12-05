import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/app_state_models.dart';
import '../../services/sync_coordinator.dart';
import '../../services/sync_service.dart';
import 'preferences.dart';
import 'session.dart';
import 'sync_data.dart';

final class AccountReplication extends ChangeNotifier {
  AccountReplication({
    required this.session,
    required this.data,
    required this.preferences,
  });
  final AccountSession session;
  final AccountSyncData data;
  final AccountSyncPreferences Function() preferences;
  Timer? _timer;
  int _watchEpoch = 0;
  int _consecutiveFailures = 0;
  DateTime? _suppressLocalUntil;
  Completer<void>? _syncCompleter;
  void Function()? _abortWatch;
  bool _started = false, _disposed = false, applyingRemote = false;
  bool get syncing => _syncCompleter != null;
  Future<void> get pending => _syncCompleter?.future ?? Future.value();
  String? error;
  DateTime? lastSyncAt;

  Future<void> initialize() async {
    lastSyncAt = await session.coordinator?.lastSyncAt();
  }

  void start() {
    _started = true;
    schedule(Duration.zero);
  }

  void schedule([Duration delay = const Duration(milliseconds: 1200)]) {
    if (_disposed ||
        !_started ||
        !session.accepting ||
        !session.signedIn ||
        !preferences().enabled ||
        applyingRemote ||
        session.coordinator == null) {
      return;
    }
    if (_suppressLocalUntil case final until?
        when DateTime.now().isBefore(until)) {
      return;
    }
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(synchronize()));
  }

  /// Coalesces routine background changes (e.g., automatic 30s rotation history)
  /// without resetting an already pending sync timer or rewriting sync state every tick.
  void scheduleRoutine({Duration cooldown = const Duration(minutes: 2)}) {
    if (_disposed ||
        !_started ||
        !session.accepting ||
        !session.signedIn ||
        !preferences().enabled ||
        applyingRemote ||
        session.coordinator == null) {
      return;
    }
    if (_suppressLocalUntil case final until?
        when DateTime.now().isBefore(until)) {
      return;
    }
    if (_timer?.isActive ?? false) return;
    var delay = cooldown;
    if (lastSyncAt case final last?) {
      final elapsed = DateTime.now().difference(last);
      if (elapsed < cooldown) {
        delay = cooldown - elapsed;
      }
    }
    _timer = Timer(delay, () => unawaited(synchronize()));
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _stopWatch();
  }

  void _stopWatch() {
    _watchEpoch++;
    final abort = _abortWatch;
    _abortWatch = null;
    abort?.call();
  }

  void _startWatch() {
    final service = session.service;
    final coordinator = session.coordinator;
    if (service is! LongPollSyncDataService ||
        coordinator == null ||
        _disposed ||
        !_started ||
        !session.accepting ||
        !session.signedIn ||
        !preferences().enabled) {
      return;
    }
    _stopWatch();
    final epoch = _watchEpoch;
    unawaited(_watchLoop(service, coordinator, epoch));
  }

  Future<void> _watchLoop(
    LongPollSyncDataService service,
    PortableSyncCoordinator coordinator,
    int epoch,
  ) async {
    while (epoch == _watchEpoch &&
        !_disposed &&
        _started &&
        session.accepting &&
        session.signedIn &&
        preferences().enabled) {
      final cursor = await coordinator.currentCursor();
      if (epoch != _watchEpoch || _disposed) return;
      final startedAt = DateTime.now();
      try {
        final hasChanges = await service.waitForRemoteChanges(
          cursor: cursor,
          waitSeconds: 20,
          registerAbort: (abort) {
            if (epoch == _watchEpoch) {
              _abortWatch = abort;
            } else {
              abort();
            }
          },
        );
        if (epoch != _watchEpoch || _disposed) return;
        _abortWatch = null;
        if (hasChanges) {
          schedule(Duration.zero);
          return;
        }
        // Older servers that ignore `waitSeconds` reply immediately; fall back
        // to the 1-minute timer instead of hot-looping.
        if (DateTime.now().difference(startedAt) < const Duration(seconds: 2)) {
          schedule(const Duration(minutes: 1));
          return;
        }
      } catch (failure) {
        if (epoch != _watchEpoch || _disposed) return;
        _abortWatch = null;
        if (failure is SyncServiceException) {
          if (failure.code == 'sync_entitlement_required') return;
          if (failure.reauthorizationRequired) {
            session.reauthorize(failure);
            return;
          }
        }
        schedule(const Duration(minutes: 1));
        return;
      }
    }
  }

  Future<void> synchronize({bool manual = false}) async {
    final coordinator = session.coordinator;
    if (!session.accepting ||
        !session.signedIn ||
        !preferences().enabled ||
        coordinator == null) {
      return;
    }
    if (session.busy || _syncCompleter != null) {
      schedule(const Duration(seconds: 15));
      return;
    }
    if (manual) _consecutiveFailures = 0;
    cancel();
    error = null;
    final currentSync = Completer<void>();
    _syncCompleter = currentSync;
    if (!_disposed) notifyListeners();
    try {
      applyingRemote = true;
      final chosen = preferences().categories;
      final result = await coordinator.synchronize(
        enabledEntityTypes: {
          if (chosen[SyncCategory.favorites] == true) 'favorite',
          if (chosen[SyncCategory.favorites] == true) 'hidden_asset',
          if (chosen[SyncCategory.favorites] == true) 'metadata_override',
          if (chosen[SyncCategory.history] == true) 'history',
          if (chosen[SyncCategory.rotation] == true) 'rotation_rule',
          if (chosen[SyncCategory.sources] == true) 'source',
          if (chosen[SyncCategory.sources] == true) 'source_instance',
          if (chosen[SyncCategory.sources] == true) 'source_content',
          if (chosen[SyncCategory.preferences] == true) 'preference',
          if (chosen[SyncCategory.preferences] == true) 'taste_profile',
          if (chosen[SyncCategory.preferences] == true) 'plugin_channel',
          if (chosen[SyncCategory.preferences] == true) 'content_policy',
          if (chosen[SyncCategory.preferences] == true) 'story_translation',
          if (chosen[SyncCategory.preferences] == true) 'widget_instance',
          if (chosen[SyncCategory.preferences] == true) 'widget_plugin',
        },
        readSnapshot: data.readSnapshot,
        applyRemote: data.applyRemote,
        persistRemote: data.persistRemote,
      );
      lastSyncAt = result.completedAt;
      _consecutiveFailures = 0;
      if (result.pulled > 0) {
        _suppressLocalUntil = DateTime.now().add(const Duration(seconds: 2));
      }
    } catch (failure) {
      _consecutiveFailures++;
      error = switch (failure) {
        SyncServiceException value => value.code,
        SyncCoordinatorException value => value.code,
        _ => failure.toString(),
      };
      session.reauthorize(failure);
      session.onError('transport_failed', failure);
    } finally {
      applyingRemote = false;
      _syncCompleter = null;
      if (!currentSync.isCompleted) currentSync.complete();
      if (error == null && session.service is LongPollSyncDataService) {
        _startWatch();
      } else if (error != 'sync_entitlement_required') {
        final retryDelay = switch (_consecutiveFailures) {
          <= 1 => const Duration(minutes: 1),
          2 => const Duration(minutes: 2),
          3 => const Duration(minutes: 5),
          _ => const Duration(minutes: 10),
        };
        schedule(retryDelay);
      }
      if (!_disposed) notifyListeners();
    }
  }

  void reset() {
    cancel();
    _consecutiveFailures = 0;
    _suppressLocalUntil = null;
    lastSyncAt = null;
    error = null;
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    super.dispose();
  }
}
