import 'package:flutter/foundation.dart';

import '../../capabilities/wallpaper_actions.dart'
    show UnresolvedWallpaperTransactions;
import '../../models/app_state_models.dart';
import '../../models/core_rule_action.dart';
import '../../models/image_processor.dart';
import '../../models/wallpaper_asset.dart';
import '../../platform/desktop_wallpaper_snapshot.dart';
import '../../platform/wallpaper_platform.dart';
import '../../services/automation_controller.dart';
import '../../services/image_processing_service.dart';
import '../../services/wallpaper_application_service.dart';
import '../../services/wallpaper_execution_queue.dart';
import '../../services/wallpaper_operations_service.dart';
import 'displays.dart';
import 'history.dart';
import 'undo.dart';

/// Desktop mutation and replay. The automation owner supplies the one queue;
/// every native operation still goes through WallpaperOperationsService.
final class WallpaperDesktop extends ChangeNotifier {
  WallpaperDesktop({
    required this.application,
    required this.automation,
    required this.processing,
    required this.operations,
    required this.displays,
    required this.history,
    required this.undo,
    required this.recover,
    required this.reportError,
    required this.persist,
    this.persistRoutine,
    required this.onManualPause,
    required this.onAutomaticApplied,
    required this.rotationInterval,
    this.onDesktopApplied,
    this.onDesktopRestored,
  });
  final WallpaperApplicationService application;
  final AutomationController automation;
  final ImageProcessingService processing;
  final WallpaperOperationsService operations;
  final WallpaperDisplays displays;
  final WallpaperHistory history;
  final WallpaperUndo undo;
  final Future<int> Function() recover;
  final String? Function(Object?) reportError;
  final VoidCallback persist, onManualPause;
  final VoidCallback? persistRoutine;
  final void Function(String assetId, {int? sequenceSlot}) onAutomaticApplied;
  final Duration Function() rotationInterval;
  final void Function(
    WallpaperAsset asset, {
    String? displayId,
  })? onDesktopApplied,
      onDesktopRestored;
  bool _accepting = true, _disposed = false;

  bool get applying => const {
    WallpaperExecutionKind.manualDesktop,
    WallpaperExecutionKind.undoDesktop,
  }.contains(automation.execution.running);

  Future<void> apply(
    WallpaperAsset asset, {
    required String? displayId,
    ImageProcessingChoice? choice,
  }) async {
    if (!_accepting || _disposed)
      throw StateError('Wallpaper operations are paused');
    if (applying) throw StateError('A wallpaper operation is already running');
    final target = displayId == null ? 0 : displays.indexForId(displayId);
    if (displayId != null &&
        (target == 0 || !(displays.view.capabilities?.perDisplay ?? false))) {
      throw StateError('The selected display is unavailable');
    }
    _validateChoice(choice);
    final wasEnabled = automation.enabled;
    var pauseIntent = automation.intentGeneration;
    onManualPause();
    await automation.manual(WallpaperExecutionKind.manualDesktop, (
      lease,
    ) async {
      final bindings = displays.data;
      try {
        final before = await _applyTransaction(
          asset: asset,
          displayIds: displayId == null ? const [] : [displayId],
          placement: displays.placementForTarget(target),
          useDisplayDefault: true,
          choice: choice,
          lease: lease,
        );
        if (_disposed) return;
        undo.clearDesktop();
        DesktopWallpaperSnapshot? expected;
        if (before.exact) {
          try {
            final current = await application.captureDesktopState();
            if (current.exact &&
                current.driverIdentity == before.driverIdentity) {
              expected = current;
            }
          } catch (_) {
            /* Without a verified after-state, exact undo is unavailable. */
          }
        }
        if (_disposed) return;
        displays.rememberWallpaper(
          displayId,
          asset.id,
          notifyPersistence: false,
        );
        final entry = history.record(
          asset.id,
          HistoryAction.desktop,
          target,
          notifyPersistence: false,
        );
        final targets = displayId == null
            ? displays.view.displays.map((display) => display.id)
            : [displayId];
        if ((!before.exact || expected != null) && before.covers(targets)) {
          undo.rememberDesktop(
            DesktopUndo(
              before: before,
              expected: expected,
              targetId: displayId,
              stableBindings: bindings.stableBindings,
              resumeAutomation: wasEnabled,
              automationIntent: pauseIntent,
              historyEntry: entry,
            ),
          );
        }
        (persistRoutine ?? persist)();
        notifyListeners();
        onDesktopApplied?.call(asset, displayId: displayId);
      } on WallpaperExecutionCancelled {
        rethrow;
      } on UnresolvedWallpaperTransactions {
        rethrow;
      } catch (failure) {
        if (_disposed) return;
        final message = reportError(failure);
        history.record(
          asset.id,
          HistoryAction.desktop,
          target,
          success: false,
          error: message,
          notifyPersistence: false,
        );
        (persistRoutine ?? persist)();
        notifyListeners();
        rethrow;
      }
    }, onPauseIntentClaimed: (generation) => pauseIntent = generation);
  }

  void _validateChoice(ImageProcessingChoice? choice) {
    if (choice != null &&
        !processing.options.any((option) => option.key == choice.key)) {
      throw StateError('The selected image processing mode is unavailable');
    }
  }

  Future<DesktopWallpaperSnapshot> _applyTransaction({
    WallpaperAsset? asset,
    String? assetId,
    String? ruleId,
    String? imagePath,
    required List<String> displayIds,
    required WallpaperPlacement placement,
    required bool useDisplayDefault,
    ImageProcessingChoice? choice,
    required WallpaperExecutionLease lease,
    void Function()? checkAdmission,
  }) async {
    lease.beginTransaction();
    checkAdmission?.call();
    await recover();
    final view = displays.view;
    if (!(view.capabilities?.desktop ?? false)) {
      throw StateError('The active platform adapter cannot set wallpaper');
    }
    final normalizedDisplayIds = normalizeTransactionDisplayIds(displayIds);
    if (normalizedDisplayIds.isNotEmpty &&
        !(view.capabilities?.perDisplay ?? false)) {
      throw StateError('Per-display wallpaper control is unavailable');
    }
    reportError(null);
    var snapshot = DesktopWallpaperSnapshot.images(const {});
    try {
      snapshot = await application.captureDesktopState();
    } catch (_) {}
    lease.checkpoint();
    final image = imagePath != null
        ? await application.materializeOriginalPath(
            assetId: assetId ?? asset?.id,
            fallbackPath: imagePath,
          )
        : await application.materializeOriginal(asset!);
    final targets = normalizedDisplayIds.isNotEmpty
        ? normalizedDisplayIds.map<String?>((id) => id).toList()
        : useDisplayDefault &&
              processing.options.isEmpty &&
              (view.capabilities?.perDisplay ?? false) &&
              view.displays.isNotEmpty
        ? view.displays.map<String?>((display) => display.id).toList()
        : <String?>[null];
    final plans = <DesktopApplicationPlan>[];
    for (final id in targets) {
      lease.checkpoint();
      final index = id == null ? 0 : displays.indexForId(id);
      if (id != null && index == 0)
        throw StateError('The target screen is no longer available');
      plans.add(
        await application.prepareDesktopPath(
          imagePath: image,
          displayId: id,
          placement: useDisplayDefault
              ? displays.placementForTarget(index)
              : placement,
          processingChoice: choice,
          execution: lease,
          useImageProcessing: useDisplayDefault || choice != null,
        ),
      );
    }
    await operations.applyDesktop(
      plans: plans,
      before: snapshot,
      assetId: assetId ?? asset?.id,
      ruleId: ruleId,
      lease: lease,
      checkAdmission: checkAdmission,
    );
    return snapshot;
  }

  /// Runs on the incoming automatic lease, never requeues an automatic action.
  Future<void> applyAutomatic(
    CoreRuleAction action,
    WallpaperExecutionLease lease,
  ) async {
    if (await recover() > 0) throw const WallpaperExecutionReplan();
    ImageProcessingChoice? choice;
    if (action.processorChoiceKey case final key?) {
      choice = processing.options
          .where((option) => option.key == key)
          .firstOrNull;
      if (choice == null)
        throw StateError('automation_processor_unavailable:$key');
    }
    var succeeded = false;
    String? message;
    try {
      await _applyTransaction(
        imagePath: action.imagePath,
        assetId: action.assetId,
        ruleId: action.ruleId,
        displayIds: action.displayIds,
        placement: action.placement,
        useDisplayDefault: action.usesDisplayDefault,
        choice: choice,
        lease: lease,
      );
      succeeded = true;
      if (_disposed) return;
      undo.clearDesktop();
      if (action.displayIds.isEmpty) {
        displays.rememberWallpaper(
          null,
          action.assetId,
          notifyPersistence: false,
        );
      } else {
        for (final id in action.displayIds) {
          displays.rememberWallpaper(
            id,
            action.assetId,
            notifyPersistence: false,
          );
        }
      }
      final primary = displays.view.displays
          .where((d) => d.isPrimary)
          .firstOrNull;
      if (action.displayIds.isEmpty ||
          action.displayIds.contains(primary?.id)) {
        onAutomaticApplied(action.assetId, sequenceSlot: action.sequenceSlot);
      }
    } on WallpaperExecutionCancelled {
      rethrow;
    } catch (failure) {
      message = reportError(failure);
    }
    if (_disposed) return;
    for (final id
        in action.displayIds.isEmpty ? <String?>[null] : action.displayIds) {
      history.record(
        action.assetId,
        HistoryAction.rotation,
        id == null ? 0 : displays.indexForId(id),
        success: succeeded,
        error: message,
        title: action.title,
        assetPath: action.imagePath,
        sourceUri: action.sourcePageUrl,
        notifyPersistence: false,
      );
    }
    (persistRoutine ?? persist)();
    notifyListeners();
    if (!succeeded) throw StateError(message ?? 'wallpaper_application_failed');
    if (operations.transactions.hasPending)
      throw StateError('automation_history_write_failed');
  }

  Future<void> restore() async {
    if (!_accepting || _disposed || applying) return;
    // Capture before waiting behind an in-flight native call or timer expiry.
    final memento = undo.desktop;
    if (memento == null || memento.before.isEmpty) return;
    final snapshot = memento.before.forTargets([memento.targetId]);
    if (snapshot.isEmpty) return;
    final mayResume =
        memento.resumeAutomation &&
        memento.automationIntent == automation.intentGeneration;
    var intent = automation.intentGeneration;
    await automation.manual(WallpaperExecutionKind.undoDesktop, (lease) async {
      reportError(null);
      try {
        final current = await application.captureDesktopState();
        if (snapshot.exact &&
            (memento.expected == null ||
                !current
                    .forTargets([memento.targetId])
                    .matches(
                      memento.expected!.forTargets([memento.targetId]),
                    ))) {
          throw StateError('desktop_snapshot_conflict');
        }
        await recover();
        await operations.restoreDesktop(
          snapshot: snapshot,
          current: current.forTargets([memento.targetId]),
          lease: lease,
          assetIds: memento.stableBindings,
        );
        if (_disposed) return;
        displays.restoreBindings(
          memento.stableBindings,
          targetId: memento.targetId,
          notifyPersistence: false,
        );
        history.removeLegacy(memento.historyEntry, notifyPersistence: false);
        undo.clearDesktop();
        if (mayResume) {
          await automation.setEnabled(
            true,
            resumeAfter: DateTime.now().add(rotationInterval()),
            ifIntentGeneration: intent,
          );
        }
        (persistRoutine ?? persist)();
        final primaryId = displays.view.primaryDisplay?.id;
        final restoredId =
            (memento.targetId != null
                ? displays.data.stableBindings[memento.targetId]
                : null) ??
            (primaryId != null
                ? displays.data.stableBindings[primaryId]
                : null) ??
            displays.data.stableBindings.values.firstOrNull;
        final restoredAsset = restoredId == null
            ? null
            : history.assets().where((a) => a.id == restoredId).firstOrNull;
        if (restoredAsset != null) {
          onDesktopRestored?.call(restoredAsset, displayId: memento.targetId);
        }
      } on WallpaperExecutionCancelled {
        rethrow;
      } on UnresolvedWallpaperTransactions {
        rethrow;
      } catch (failure) {
        reportError(failure);
      } finally {
        if (!_disposed) notifyListeners();
      }
    }, onPauseIntentClaimed: (generation) => intent = generation);
  }

  /// Applies a wallpaper received from cross-device sync onto this device's
  /// own displays using local default fit/processing. Never triggers outbound
  /// sync callbacks to prevent echo loops.
  Future<void> applySynced(
    WallpaperAsset asset, {
    required void Function() checkAdmission,
  }) async {
    if (!_accepting || _disposed) {
      throw StateError('Wallpaper operations are paused');
    }
    var nativeCompleted = false;
    await automation.manual(WallpaperExecutionKind.remoteSync, (lease) async {
      var admissionRejected = false;
      void guard() {
        try {
          checkAdmission();
        } catch (_) {
          admissionRejected = true;
          rethrow;
        }
      }

      try {
        guard();
        await _applyTransaction(
          asset: asset,
          displayIds: const [],
          placement: displays.placementForTarget(0),
          useDisplayDefault: true,
          lease: lease,
          checkAdmission: guard,
        );
        nativeCompleted = true;
        if (_disposed) return;
        undo.clearDesktop();
        displays.rememberWallpaper(null, asset.id, notifyPersistence: false);
        history.record(
          asset.id,
          HistoryAction.desktop,
          0,
          notifyPersistence: false,
        );
        if (automation.enabled) {
          try {
            await automation.setEnabled(
              true,
              resumeAfter: DateTime.now().add(rotationInterval()),
            );
          } catch (_) {
            // Keep synced wallpaper applied even if automation config cannot save.
          }
        }
        (persistRoutine ?? persist)();
        notifyListeners();
      } on WallpaperExecutionCancelled {
        rethrow;
      } catch (failure) {
        if (admissionRejected) rethrow;
        if (_disposed) return;
        final message = reportError(failure);
        history.record(
          asset.id,
          HistoryAction.desktop,
          0,
          success: false,
          error: message,
          notifyPersistence: false,
        );
        (persistRoutine ?? persist)();
        notifyListeners();
        rethrow;
      }
    }, pauseAutomation: false);
    if (!nativeCompleted) throw const WallpaperExecutionCancelled();
  }

  void suspend() => _accepting = false;
  void resume() => _accepting = true;
  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    super.dispose();
  }
}

List<String> normalizeTransactionDisplayIds(List<String> displayIds) =>
    displayIds.where((id) => id.isNotEmpty).toSet().toList(growable: false);
