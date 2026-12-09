import '../capabilities/wallpaper_actions.dart'
    show UnresolvedWallpaperTransactions;
import 'core_library.dart';
import 'wallpaper_transaction_store.dart';

export '../capabilities/wallpaper_actions.dart'
    show UnresolvedWallpaperTransactions;

/// Native execution still belongs to WallpaperExecutionQueue. This scope only
/// records whether that actor crossed the native mutation boundary.
final class WallpaperMutationScope {
  bool _started = false;
  bool get started => _started;
  void beginNativeMutation() => _started = true;
}

final class WallpaperTransactionOutcome<T> {
  const WallpaperTransactionOutcome(
    this.value,
    this.operationId, {
    this.accountingError,
  });
  final T value;
  final String operationId;
  final Object? accountingError;
  bool get historyPending => accountingError != null;
}

final class WallpaperRecoveryObservation {
  const WallpaperRecoveryObservation({
    required this.driverIdentity,
    required this.observation,
  });
  final String driverIdentity;
  final Map<String, Object?> observation;
}

final class _NativeAcknowledgement {
  const _NativeAcknowledgement(this.at, this.state);
  final DateTime at;
  final Map<String, Object?>? state;
}

/// Persists exact intent before native work and settles its stable history IDs.
/// It has no scheduler, retry timer or native execution queue of its own.
final class WallpaperTransactionCoordinator {
  WallpaperTransactionCoordinator({
    required this.store,
    required this.onChanged,
  });
  final WallpaperTransactionStore store;
  final void Function() onChanged;
  final Map<String, WallpaperTransactionRecord> _pending = {};
  // Supplemental evidence for a failed acknowledgement write in this process.
  // On restart the durable prepared intent is uncertain and is never replayed.
  final Map<String, _NativeAcknowledgement> _acknowledged = {};
  Object? error;

  List<WallpaperTransactionRecord> get pending =>
      List.unmodifiable(_pending.values);
  bool get hasPending => _pending.isNotEmpty;

  void _remember(WallpaperTransactionRecord record) {
    if (record.pending) {
      _pending[record.operationId] = record;
    } else {
      _pending.remove(record.operationId);
      _acknowledged.remove(record.operationId);
    }
    onChanged();
  }

  Future<WallpaperTransactionOutcome<T>> execute<T>({
    required Map<String, Object?> intent,
    required Future<T> Function(WallpaperMutationScope scope) mutate,
    Future<WallpaperTransactionCompensation> Function(Object failure)?
    compensate,
    Future<Map<String, Object?>?> Function()? captureAfter,
  }) async {
    if (hasPending) throw const UnresolvedWallpaperTransactions();
    final prepared = await store.prepare(intent);
    _remember(prepared);
    if (prepared.state != WallpaperTransactionState.prepared) {
      throw StateError(
        'An existing transaction cannot execute native work again',
      );
    }
    final scope = WallpaperMutationScope();
    final T result;
    try {
      result = await mutate(scope);
      if (!scope._started) throw StateError('No native mutation was started');
    } catch (failure, stack) {
      try {
        if (!scope._started) {
          _remember(
            await store.abortPrepared(
              prepared.operationId,
              reason: 'cancelled_or_invalidated',
            ),
          );
        } else {
          var evidence = WallpaperTransactionCompensation.unverified;
          if (compensate != null) {
            try {
              evidence = await compensate(failure);
            } catch (_) {
              /* Outcome stays uncertain. */
            }
          }
          _remember(
            await store.recordFailure(
              prepared.operationId,
              failedAt: DateTime.now(),
              errorCode: 'native_application_failed',
              compensation: evidence,
              diagnostic: {
                'error': failure.toString().substring(
                  0,
                  failure.toString().length.clamp(0, 8000),
                ),
              },
            ),
          );
        }
      } catch (persistenceFailure) {
        error = persistenceFailure;
        onChanged();
      }
      Error.throwWithStackTrace(failure, stack);
    }
    final appliedAt = DateTime.now();
    Map<String, Object?>? after;
    if (captureAfter != null) {
      try {
        after = await captureAfter();
      } catch (_) {
        /* A setter ACK is still valid without a snapshot. */
      }
    }
    final acknowledgement = _NativeAcknowledgement(appliedAt, after);
    _acknowledged[prepared.operationId] = acknowledgement;
    try {
      await _settle(prepared.operationId, acknowledgement);
      error = null;
      return WallpaperTransactionOutcome(result, prepared.operationId);
    } catch (failure) {
      error = failure;
      onChanged();
      // Native work succeeded. Its accounting failure must not be reported as
      // a failed setter or trigger compensation/repeated native execution.
      return WallpaperTransactionOutcome(
        result,
        prepared.operationId,
        accountingError: failure,
      );
    }
  }

  Future<void> _settle(
    String id,
    _NativeAcknowledgement acknowledgement,
  ) async {
    _remember(
      await store.markNativeApplied(
        id,
        appliedAt: acknowledgement.at,
        afterState: acknowledgement.state,
      ),
    );
    _remember(await store.commit(id));
  }

  static String _normalizePath(String path) => canonicalLocalPath(path);

  static bool _matchesObservedLockScreen(
    WallpaperTransactionRecord record,
    WallpaperRecoveryObservation observation,
  ) {
    final kind = record.intent['kind']?.toString() ?? '';
    if (!kind.contains('lock_screen')) return false;
    if (observation.driverIdentity != record.intent['driver_identity']) {
      return false;
    }
    final observedRaw = observation.observation['lock_screen_image']
        ?.toString();
    if (observedRaw == null || observedRaw.isEmpty) return false;
    final observed = _normalizePath(observedRaw);
    final rawTargets = record.intent['targets'];
    if (rawTargets is! List || rawTargets.isEmpty) return false;
    for (final rawTarget in rawTargets) {
      if (rawTarget is! Map) return false;
      final expectedRaw = rawTarget['image_path']?.toString();
      if (expectedRaw == null || expectedRaw.isEmpty) return false;
      if (observed != _normalizePath(expectedRaw)) return false;
    }
    return true;
  }

  static bool _matchesObservedDesktop(
    WallpaperTransactionRecord record,
    WallpaperRecoveryObservation observation,
  ) {
    final kind = record.intent['kind']?.toString() ?? '';
    if (kind.contains('lock_screen')) return false;
    if (observation.driverIdentity != record.intent['driver_identity']) {
      return false;
    }
    final rawImages = observation.observation['images'];
    final rawTargets = record.intent['targets'];
    if (rawImages is! Map || rawTargets is! List || rawTargets.isEmpty) {
      return false;
    }
    final observed = <String, String>{};
    for (final entry in rawImages.entries) {
      final path = entry.value?.toString();
      if (path != null && path.isNotEmpty) {
        observed[entry.key.toString().toLowerCase()] = _normalizePath(path);
      }
    }
    if (observed.isEmpty) return false;

    final beforeImages = <String, String>{};
    final beforeState = record.intent['before_state'];
    if (beforeState is Map && beforeState['displays'] is List) {
      for (final display in beforeState['displays'] as List) {
        if (display is Map) {
          final id = display['id']?.toString();
          final path = display['imagePath']?.toString();
          if (id != null && path != null && path.isNotEmpty) {
            beforeImages[id.toLowerCase()] = _normalizePath(path);
          }
        }
      }
    }

    var anyChangedFromBefore = beforeImages.isEmpty;
    for (final rawTarget in rawTargets) {
      if (rawTarget is! Map) return false;
      final expectedRaw = rawTarget['image_path']?.toString();
      if (expectedRaw == null || expectedRaw.isEmpty) return false;
      final expected = _normalizePath(expectedRaw);
      final displayId = rawTarget['display_id']?.toString();
      if (displayId != null) {
        final key = displayId.toLowerCase();
        final actual =
            observed[key] ??
            observed['all'] ??
            (observed.length == 1 ? observed.values.single : null);
        if (actual != expected) return false;
        if (!anyChangedFromBefore && beforeImages[key] != expected) {
          anyChangedFromBefore = true;
        }
      } else {
        if (!observed.values.every((actual) => actual == expected)) {
          return false;
        }
        if (!anyChangedFromBefore &&
            beforeImages.values.any((before) => before != expected)) {
          anyChangedFromBefore = true;
        }
      }
    }
    return anyChangedFromBefore;
  }

  /// Called inside the existing actor before planning/executing new work.
  /// Returns the number of settled operations so an old rule plan can replan.
  Future<int> recover(
    Future<WallpaperRecoveryObservation> Function() observe,
  ) async {
    var settled = 0;
    final records = await store.listPending();
    _pending
      ..clear()
      ..addEntries(
        records.map((record) => MapEntry(record.operationId, record)),
      );
    WallpaperRecoveryObservation? observation;
    for (var record in records) {
      try {
        final acknowledgement = _acknowledged[record.operationId];
        if (acknowledgement != null) {
          await _settle(record.operationId, acknowledgement);
          settled++;
          continue;
        }
        if (record.state == WallpaperTransactionState.prepared ||
            record.state == WallpaperTransactionState.nativeApplied) {
          observation ??= await observe();
          record = await store.reconcile(
            record.operationId,
            driverIdentity: observation.driverIdentity,
            observation: observation.observation,
          );
          _remember(record);
        }
        if (record.state == WallpaperTransactionState.inDoubt) {
          observation ??= await observe();
          if (_matchesObservedDesktop(record, observation) ||
              _matchesObservedLockScreen(record, observation)) {
            record = await store.resolve(
              record.operationId,
              resolution: WallpaperTransactionResolution.confirmedApplied,
              appliedAt: DateTime.now(),
            );
            _remember(record);
          } else {
            final kind = record.intent['kind']?.toString() ?? '';
            final driverChanged =
                observation.driverIdentity != record.intent['driver_identity'];
            final isLock = kind.contains('lock_screen');
            final hasDesktopEvidence =
                !isLock && observation.observation['kind'] != 'unavailable';
            final hasLockEvidence =
                isLock &&
                observation.observation['lock_screen_image'] is String &&
                (observation.observation['lock_screen_image'] as String)
                    .isNotEmpty;
            if (driverChanged || hasDesktopEvidence || hasLockEvidence) {
              record = await store.resolve(
                record.operationId,
                resolution: WallpaperTransactionResolution.abandoned,
              );
              _remember(record);
            }
          }
        }
        if (record.state == WallpaperTransactionState.nativeApplied) {
          _remember(await store.commit(record.operationId));
          settled++;
        }
      } catch (failure) {
        error = failure;
        onChanged();
        rethrow;
      }
    }
    error = null;
    onChanged();
    return settled;
  }

  Future<void> resolve(
    String id,
    WallpaperTransactionResolution resolution,
  ) async {
    final record = await store.resolve(
      id,
      resolution: resolution,
      appliedAt: resolution == WallpaperTransactionResolution.confirmedApplied
          ? DateTime.now()
          : null,
    );
    _remember(record);
    if (record.state == WallpaperTransactionState.nativeApplied) {
      _remember(await store.commit(id));
    }
    error = null;
    onChanged();
  }
}
