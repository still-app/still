import '../models/asset_identity.dart';
import '../platform/desktop_wallpaper_snapshot.dart';
import '../platform/wallpaper_platform.dart';
import 'core_bridge.dart';
import 'wallpaper_application_service.dart';
import 'wallpaper_execution_queue.dart';
import 'wallpaper_transaction_coordinator.dart';
import 'wallpaper_transaction_store.dart';

/// One durable mutation boundary shared by manual, automatic, undo and tests.
/// Scheduling remains the responsibility of WallpaperExecutionQueue.
final class WallpaperOperationsService {
  WallpaperOperationsService({
    required this.application,
    required CoreBridge core,
    required void Function() onChanged,
    this.onHistoryChanged,
  }) : durable = core.available,
       transactions = WallpaperTransactionCoordinator(
         store: WallpaperTransactionStore(bridge: core),
         onChanged: onChanged,
       );

  final WallpaperApplicationService application;
  final bool durable;
  final WallpaperTransactionCoordinator transactions;
  final Future<void> Function()? onHistoryChanged;
  String? lastOperationId;

  Future<void> _refreshHistory() async {
    try {
      await onHistoryChanged?.call();
    } catch (failure) {
      transactions.error = failure;
      transactions.onChanged();
    }
  }

  Future<int> recover() async {
    if (!durable) return 0;
    final hadPending = transactions.hasPending;
    var settled = 0;
    try {
      settled = await transactions.recover(() async {
        var identity = 'unavailable';
        try {
          identity = await application.executionIdentity();
        } catch (_) {
          // A removed/unavailable driver cannot prove the old binding.
        }
        DesktopWallpaperSnapshot? current;
        try {
          current = await application.captureDesktopState();
        } catch (_) {
          // No query is not evidence that an interrupted setter succeeded.
        }
        String? lockScreenImage;
        try {
          lockScreenImage = await application.currentLockScreenWallpaper();
        } catch (_) {
          // Lock-screen query failures never confirm or abandon transactions.
        }
        return WallpaperRecoveryObservation(
          driverIdentity: identity,
          observation: {
            'kind': current?.exact == true
                ? 'exact'
                : current == null
                ? 'unavailable'
                : 'image_only',
            'observed_at': DateTime.now().toUtc().toIso8601String(),
            if (current?.exact == true) 'state': current!.toNativeJson(),
            if (current != null) 'images': current.images,
            if (lockScreenImage != null && lockScreenImage.isNotEmpty)
              'lock_screen_image': lockScreenImage,
          },
        );
      });
      return settled;
    } finally {
      if (settled > 0 || hadPending || transactions.hasPending) {
        await _refreshHistory();
      }
    }
  }

  Future<void> _execute({
    required String kind,
    required String identity,
    required List<Map<String, Object?>> targets,
    required WallpaperExecutionLease lease,
    required Future<void> Function(WallpaperMutationScope scope) mutate,
    String? assetId,
    String? ruleId,
    DesktopWallpaperSnapshot? before,
    DesktopWallpaperSnapshot? expected,
    Future<WallpaperTransactionCompensation> Function(Object error)? compensate,
    Future<Map<String, Object?>?> Function()? captureAfter,
  }) async {
    lease.checkpoint();
    lastOperationId = null;
    if (!durable) {
      final scope = WallpaperMutationScope();
      try {
        await mutate(scope);
      } catch (failure) {
        if (scope.started && compensate != null) {
          try {
            await compensate(failure);
          } catch (_) {
            /* Preserve the setter failure. */
          }
        }
        rethrow;
      }
    } else {
      lastOperationId = WallpaperTransactionStore.newOperationId();
      try {
        await transactions.execute<void>(
          intent: {
            'operation_id': lastOperationId,
            'kind': kind,
            if (assetId != null && isCoreAssetId(assetId)) 'asset_id': assetId,
            if (ruleId != null && isCoreAssetId(ruleId)) 'rule_id': ruleId,
            'driver_identity': identity,
            'targets': targets,
            if (before?.exact == true) 'before_state': before!.toNativeJson(),
            if (expected?.exact == true)
              'expected_state': expected!.toNativeJson(),
            'metadata': {'execution_kind': lease.kind.name},
          },
          mutate: mutate,
          compensate: compensate,
          captureAfter: captureAfter,
        );
      } finally {
        await _refreshHistory();
      }
    }
    lease.commit();
  }

  Future<Map<String, Object?>?> _captureAfter() async {
    final snapshot = await application.captureDesktopState();
    return snapshot.exact ? snapshot.toNativeJson() : null;
  }

  Future<WallpaperTransactionCompensation> _restoreVerified(
    DesktopWallpaperSnapshot before,
  ) async {
    await restoreSnapshot(before);
    final after = await application.captureDesktopState();
    return before.exact &&
            after.exact &&
            before.matches(after.forTargets(before.images.keys))
        ? WallpaperTransactionCompensation.verifiedRestored
        : WallpaperTransactionCompensation.unverified;
  }

  Future<void> applyDesktop({
    required List<DesktopApplicationPlan> plans,
    required DesktopWallpaperSnapshot before,
    required WallpaperExecutionLease lease,
    String? assetId,
    String? ruleId,
    String kind = 'desktop',
    void Function()? onNativeMutation,
    void Function()? checkAdmission,
  }) async {
    if (plans.isEmpty) throw StateError('No wallpaper targets');
    final identity = plans.first.identity;
    if (await application.executionIdentity() != identity && kind != 'test') {
      throw StateError('The active wallpaper driver changed');
    }
    final touched = <String?>{};
    var nativeStarted = false;
    await _execute(
      kind: kind,
      identity: identity,
      targets: [
        for (final plan in plans)
          for (final target in plan.targets)
            {
              'display_id': target.displayId,
              'image_path': target.imagePath,
              'placement': target.placement.wireName,
            },
      ],
      assetId: assetId,
      ruleId: ruleId,
      before: before,
      lease: lease,
      mutate: (scope) async {
        for (final plan in plans) {
          if (await plan.executionIdentity() != identity) {
            throw StateError('The prepared wallpaper driver changed');
          }
          await application.applyDesktopPlan(
            plan,
            execution: lease,
            onNativeMutation: (id) {
              // Admission is revocable until the first setter. Once native
              // work starts, finish/account the one multi-display transaction.
              if (!nativeStarted) checkAdmission?.call();
              nativeStarted = true;
              scope.beginNativeMutation();
              touched.add(id);
              onNativeMutation?.call();
            },
          );
        }
      },
      compensate: (_) async => before.isEmpty || touched.isEmpty
          ? WallpaperTransactionCompensation.unverified
          : _restoreVerified(before.forTargets(touched)),
      captureAfter: _captureAfter,
    );
  }

  Future<void> restoreDesktop({
    required DesktopWallpaperSnapshot snapshot,
    required DesktopWallpaperSnapshot current,
    required WallpaperExecutionLease lease,
    required Map<String, String> assetIds,
  }) async {
    final uniqueAssets = assetIds.values.toSet();
    final bindings = {
      ...assetIds,
      if (!assetIds.containsKey('all') && uniqueAssets.length == 1)
        'all': uniqueAssets.single,
    };
    await _execute(
      kind: 'undo_desktop',
      identity: await application.executionIdentity(),
      targets: [
        for (final entry in snapshot.images.entries)
          {
            'display_id': entry.key == 'all' ? null : entry.key,
            'image_path': entry.value,
            'placement': 'fill',
            if (bindings[entry.key] case final id? when isCoreAssetId(id))
              'asset_id': id,
          },
      ],
      before: current,
      expected: snapshot,
      lease: lease,
      mutate: (scope) async {
        lease.beginNativeMutation();
        scope.beginNativeMutation();
        await restoreSnapshot(snapshot);
      },
      compensate: (_) => _restoreVerified(current),
      captureAfter: _captureAfter,
    );
  }

  Future<void> applyLockScreen({
    required String imagePath,
    required WallpaperExecutionLease lease,
    String? previous,
    String? assetId,
    bool undo = false,
  }) async {
    await _execute(
      kind: undo ? 'undo_lock_screen' : 'lock_screen',
      identity: await application.executionIdentity(),
      targets: [
        {'image_path': imagePath, 'placement': 'fill'},
      ],
      assetId: assetId,
      lease: lease,
      mutate: (scope) async {
        lease.beginNativeMutation();
        scope.beginNativeMutation();
        await application.restoreLockScreen(imagePath);
      },
      compensate: (_) async {
        if (previous == null)
          return WallpaperTransactionCompensation.unverified;
        await application.restoreLockScreen(previous);
        return await application.currentLockScreenWallpaper() == previous
            ? WallpaperTransactionCompensation.verifiedRestored
            : WallpaperTransactionCompensation.unverified;
      },
    );
  }

  Future<void> restoreSnapshot(DesktopWallpaperSnapshot snapshot) async {
    if (snapshot.exact) return application.restoreDesktopState(snapshot);
    Object? failure;
    for (final entry in snapshot.images.entries) {
      try {
        await application.restoreDesktop(
          imagePath: entry.value,
          placement: WallpaperPlacement.fill,
          displayId: entry.key == 'all' ? null : entry.key,
        );
      } catch (error) {
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
  }
}
