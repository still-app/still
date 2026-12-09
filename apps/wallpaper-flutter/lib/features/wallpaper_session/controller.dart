import 'dart:async';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../capabilities/wallpaper_actions.dart';
import '../../models/app_state_models.dart';
import '../../models/core_rule_action.dart';
import '../../models/image_processor.dart';
import '../../models/persisted_app_data.dart';
import '../../models/wallpaper_asset.dart';
import '../../services/automation_controller.dart';
import '../../services/core_bridge.dart';
import '../../services/image_processing_service.dart';
import '../../services/wallpaper_application_service.dart';
import '../../services/wallpaper_execution_queue.dart';
import '../../services/wallpaper_operations_service.dart';
import '../../services/wallpaper_transaction_store.dart';
import 'desktop.dart';
import 'displays.dart';
import 'drivers.dart';
import 'history.dart';
import 'lock_screen.dart';
import 'preview.dart';
import 'undo.dart';

/// Composition and lifetime of the wallpaper domain. Each child owns a single
/// changing concern; no gallery selection or global application state enters it.
final class WallpaperSession extends ChangeNotifier
    implements WallpaperActions {
  WallpaperSession({
    required this.application,
    required this.automation,
    required this.suspendAutomation,
    required this.resumeAutomation,
    required this.processing,
    required CoreBridge core,
    required ValueListenable<Locale?> locale,
    required Iterable<WallpaperAsset> Function() assets,
    required String Function() newId,
    required this.persistState,
    this.persistRoutineState,
    required this.persistSettings,
    required Future<void> Function(WallpaperDisplayData) checkpointSettings,
    required VoidCallback onManualPause,
    required void Function(String, {int? sequenceSlot}) onAutomaticApplied,
    required Duration Function() rotationInterval,
    void Function(WallpaperAsset asset, {String? displayId})? onDesktopApplied,
    void Function(WallpaperAsset asset, {String? displayId})? onDesktopRestored,
  }) {
    displays = WallpaperDisplays(
      platform: application.platform,
      checkpointSettings: checkpointSettings,
      migrateIdentities: processing.migrateDisplayIds,
      invalidateUndo: undo.clearDesktop,
      onStateChanged: (_) => persistState(),
      onDataChanged: (_) {
        persistState();
        persistSettings();
      },
    );
    operations = WallpaperOperationsService(
      application: application,
      core: core,
      onHistoryChanged: () => history.refresh(),
      onChanged: () {
        history.recordError(operations.transactions.error);
        _changed();
      },
    );
    history = WallpaperHistory(
      operations: operations,
      assets: assets,
      displays: () => displays.view.displays,
      displayAliases: () => displays.data.aliases,
      newId: newId,
      persist: persistState,
    );
    displays.addListener(history.reprojectDisplays);
    desktop = WallpaperDesktop(
      application: application,
      automation: automation,
      processing: processing,
      operations: operations,
      displays: displays,
      history: history,
      undo: undo,
      recover: recover,
      reportError: reportError,
      persist: persistState,
      persistRoutine: persistRoutineState,
      onManualPause: onManualPause,
      onAutomaticApplied: onAutomaticApplied,
      rotationInterval: rotationInterval,
      onDesktopApplied: onDesktopApplied,
      onDesktopRestored: onDesktopRestored,
    );
    lockScreen = WallpaperLockScreen(
      application: application,
      automation: automation,
      processing: processing,
      operations: operations,
      history: history,
      undo: undo,
      recover: recover,
      reportError: reportError,
      persist: persistState,
    );
    drivers = WallpaperDrivers(
      application: application,
      displays: displays,
      manual: automation.manual,
      operations: operations,
      recoverTransactions: recover,
      invalidateUndo: undo.clearDesktop,
      formatError: describeError,
    );
    preview = WallpaperSessionPreview(
      application: application,
      processing: processing,
      automation: automation,
      displays: displays,
      locale: locale,
    );
    for (final child in _children) child.addListener(_changed);
    automation.addListener(_changed);
  }
  final WallpaperApplicationService application;
  final AutomationController automation;
  final Future<void> Function() suspendAutomation, resumeAutomation;
  final ImageProcessingService processing;
  final VoidCallback persistState, persistSettings;
  final VoidCallback? persistRoutineState;
  final WallpaperUndo undo = WallpaperUndo();
  late final WallpaperOperationsService operations;
  late final WallpaperDisplays displays;
  late final WallpaperDrivers drivers;
  late final WallpaperHistory history;
  late final WallpaperDesktop desktop;
  late final WallpaperLockScreen lockScreen;
  late final WallpaperSessionPreview preview;
  Timer? _probeTimer;
  Future<void>? _probeOperation;
  bool _accepting = true, _disposed = false;
  String? _error;
  String? get error => _error ?? drivers.view.error ?? displays.view.error;
  Iterable<ChangeNotifier> get _children => [
    displays,
    drivers,
    history,
    desktop,
    lockScreen,
    undo,
  ];

  static String describeError(Object error) => error is PlatformException
      ? error.message ?? error.code
      : error.toString();
  String? reportError(Object? failure) {
    _error = failure == null ? null : describeError(failure);
    _changed();
    return _error;
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  WallpaperActionsView get view {
    final screen = displays.view;
    return WallpaperActionsView(
      targets: [
        for (final display in screen.displays)
          WallpaperTarget(id: display.id, name: display.name),
      ],
      target: WallpaperTarget(
        id: screen.targetId,
        name:
            screen.displays
                .where((d) => d.id == screen.targetId)
                .firstOrNull
                ?.name ??
            '',
      ),
      canSetDesktop: _accepting && (screen.capabilities?.desktop ?? false),
      canSetLockScreen:
          _accepting && (screen.capabilities?.lockScreen ?? false),
      canTargetDisplays: screen.canTargetIndividual,
      applyingDesktop: desktop.applying,
      applyingLockScreen: lockScreen.applying,
      desktopUndo: _accepting && undo.desktop != null
          ? WallpaperUndoState(
              seconds: undo.desktopSeconds,
              restoresAppearance: undo.desktop!.before.exact,
            )
          : null,
      lockScreenUndo: _accepting && undo.lockScreen != null
          ? WallpaperUndoState(seconds: undo.lockScreenSeconds)
          : null,
    );
  }

  @override
  void selectTarget(WallpaperTarget target) {
    if (target.id != null && displays.indexForId(target.id!) == 0) {
      throw StateError('The selected display is unavailable');
    }
    displays.selectTargetId(target.id);
  }

  @override
  bool isDesktop(WallpaperAsset asset, WallpaperTarget target) {
    final bindings = displays.data.stableBindings;
    if (target.id != null) return bindings[target.id] == asset.id;
    return displays.view.displays.isNotEmpty &&
        displays.view.displays.every(
          (display) => bindings[display.id] == asset.id,
        );
  }

  @override
  Future<void> applyDesktop(
    WallpaperAsset asset, {
    required WallpaperTarget target,
    ImageProcessingChoice? choice,
  }) => desktop.apply(asset, displayId: target.id, choice: choice);
  @override
  Future<void> applyLockScreen(
    WallpaperAsset asset, {
    ImageProcessingChoice? choice,
  }) => lockScreen.apply(asset, choice: choice);
  @override
  Future<void> undoDesktop() => desktop.restore();
  @override
  Future<void> undoLockScreen() => lockScreen.restore();
  Future<void> applyAutomatic(
    CoreRuleAction action,
    WallpaperExecutionLease lease,
  ) => desktop.applyAutomatic(action, lease);
  Future<void> applySyncedDesktop(
    WallpaperAsset asset, {
    required void Function() checkAdmission,
  }) => desktop.applySynced(asset, checkAdmission: checkAdmission);

  Future<int> recover() => operations.recover();

  Future<void> resolve(
    String id,
    WallpaperTransactionResolution resolution,
  ) async {
    if (!_accepting || _disposed) return;
    await automation.manual(WallpaperExecutionKind.platformChange, (_) async {
      await operations.transactions.resolve(id, resolution);
      await history.refresh();
      history.recordError(null);
      await displays.probe();
      await automation.reload(schedule: false);
    }, pauseAutomation: false);
  }

  Future<void> retryAccounting() async {
    if (!_accepting || _disposed) return;
    await automation.manual(
      WallpaperExecutionKind.displayProbe,
      (_) => recover(),
      pauseAutomation: false,
    );
  }

  Future<void> clearHistory() async {
    if (!_accepting || _disposed || history.entries.isEmpty) return;
    await automation.manual(
      WallpaperExecutionKind.displayProbe,
      (_) => history.clear(),
      pauseAutomation: false,
    );
  }

  Future<void> setDefaultProcessing(
    ImageProcessingChoice choice,
    String? displayId,
  ) async {
    if (!_accepting ||
        _disposed ||
        displayId == null ||
        displays.indexForId(displayId) == 0)
      return;
    try {
      await processing.select(choice, displayId);
      undo.clear();
      reportError(null);
    } catch (failure) {
      reportError(failure);
      rethrow;
    } finally {
      preview.refresh();
      _changed();
    }
  }

  Future<void> setProcessorEnabled(String id, bool enabled) async {
    if (!_accepting || _disposed)
      throw StateError('Wallpaper operations are suspended');
    try {
      await processing.setEnabled(id, enabled);
      reportError(null);
    } catch (failure) {
      reportError(failure);
      rethrow;
    } finally {
      preview.refresh();
      _changed();
    }
  }

  Future<void> refreshEnhancement(String id) async {
    await processing.enhancements.inspect(id);
    preview.refresh();
    _changed();
  }

  void restoreState(PersistedAppState saved, Set<String> availableIds) {
    final current = displays.data;
    displays.restore(
      WallpaperDisplayData(
        targetIndex: saved.displayTarget,
        targetId: saved.displayTargetId,
        indexBindings: {
          for (final entry in saved.desktopWallpaperIds.entries)
            if (availableIds.contains(entry.value)) entry.key: entry.value,
        },
        stableBindings: {
          for (final entry in saved.desktopWallpaperIdsByDisplay.entries)
            if (availableIds.contains(entry.value)) entry.key: entry.value,
        },
        indexFits: current.indexFits,
        stableFits: current.stableFits,
        aliases: current.aliases,
      ),
    );
    lockScreen.restoreBinding(
      availableIds.contains(saved.lockScreenWallpaperId)
          ? saved.lockScreenWallpaperId
          : null,
    );
    history.restore(saved.history);
  }

  void restoreSettings(PersistedAppSettings saved) {
    final current = displays.data;
    WallpaperFit? fit(String value) =>
        WallpaperFit.values.where((fit) => fit.name == value).firstOrNull;
    displays.restore(
      WallpaperDisplayData(
        targetIndex: current.targetIndex,
        targetId: current.targetId,
        indexBindings: current.indexBindings,
        stableBindings: current.stableBindings,
        indexFits: {
          for (final entry in saved.displayFits.entries)
            if (fit(entry.value) case final value?) entry.key: value,
        },
        stableFits: {
          for (final entry in saved.displayFitsByDisplay.entries)
            if (fit(entry.value) case final value?) entry.key: value,
        },
        aliases: saved.displayIdAliases,
      ),
    );
  }

  void retainAssets(Set<String> available) {
    final removed = {
      ...displays.data.indexBindings.values,
      ...displays.data.stableBindings.values,
      if (lockScreen.assetId case final id?) id,
    }.difference(available);
    if (removed.isEmpty) return;
    displays.removeAssets(removed);
    lockScreen.removeAssets(removed);
  }

  Future<void> initialize() async {
    try {
      await drivers.initialize();
      reportError(null);
    } catch (failure) {
      reportError(failure);
    }
  }

  void displayMetricsChanged() {
    if (!_accepting || _disposed) return;
    _probeTimer?.cancel();
    _probeTimer = Timer(const Duration(milliseconds: 500), () {
      if (!_accepting || _disposed) return;
      final previous = _probeOperation;
      final operation = () async {
        await previous;
        if (!_accepting || _disposed) return;
        final before = displays.view.displays.map((d) => d.id).toSet();
        try {
          await automation.execution.run(WallpaperExecutionKind.displayProbe, (
            lease,
          ) async {
            if (!_accepting || _disposed) return;
            lease.checkpoint();
            await displays.probe();
          });
          if (!_accepting || _disposed) return;
          final after = displays.view.displays.map((d) => d.id).toSet();
          await automation.reload(schedule: false);
          if (after.difference(before).isNotEmpty)
            await automation.event('display_connected', scheduleNext: false);
          await automation.event('timer');
        } catch (failure) {
          reportError(failure);
        }
      }();
      _probeOperation = operation;
      unawaited(
        operation.whenComplete(() {
          if (identical(_probeOperation, operation)) _probeOperation = null;
        }),
      );
    });
  }

  Future<void> suspend() async {
    _accepting = false;
    _probeTimer?.cancel();
    desktop.suspend();
    lockScreen.suspend();
    await preview.suspend();
    await drivers.suspend();
    await suspendAutomation();
    await _probeOperation;
    await automation.idle;
    await displays.suspend();
    await processing.suspend();
  }

  Future<void> resume() async {
    if (_disposed) return;
    processing.resume();
    displays.resume();
    drivers.resume();
    await displays.probe();
    await recover();
    preview.resume();
    desktop.resume();
    lockScreen.resume();
    _accepting = true;
    await resumeAutomation();
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    _probeTimer?.cancel();
    displays.removeListener(history.reprojectDisplays);
    automation.removeListener(_changed);
    for (final child in _children) child.removeListener(_changed);
    preview.dispose();
    for (final child in _children) child.dispose();
    processing.enhancements.dispose();
    super.dispose();
  }
}
