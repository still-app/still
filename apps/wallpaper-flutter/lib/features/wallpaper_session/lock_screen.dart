import 'package:flutter/foundation.dart';

import '../../capabilities/wallpaper_actions.dart'
    show UnresolvedWallpaperTransactions;
import '../../models/app_state_models.dart';
import '../../models/image_processor.dart';
import '../../models/wallpaper_asset.dart';
import '../../services/automation_controller.dart';
import '../../services/image_processing_service.dart';
import '../../services/wallpaper_application_service.dart';
import '../../services/wallpaper_execution_queue.dart';
import '../../services/wallpaper_operations_service.dart';
import 'history.dart';
import 'undo.dart';

final class WallpaperLockScreen extends ChangeNotifier {
  WallpaperLockScreen({
    required this.application,
    required this.automation,
    required this.processing,
    required this.operations,
    required this.history,
    required this.undo,
    required this.recover,
    required this.reportError,
    required this.persist,
  });
  final WallpaperApplicationService application;
  final AutomationController automation;
  final ImageProcessingService processing;
  final WallpaperOperationsService operations;
  final WallpaperHistory history;
  final WallpaperUndo undo;
  final Future<int> Function() recover;
  final String? Function(Object?) reportError;
  final VoidCallback persist;
  String? _assetId;
  bool _accepting = true, _disposed = false;
  String? get assetId => _assetId;
  bool get applying => const {
    WallpaperExecutionKind.manualLockScreen,
    WallpaperExecutionKind.undoLockScreen,
  }.contains(automation.execution.running);

  void restoreBinding(String? id) {
    _assetId = id;
  }

  void removeAssets(Set<String> ids) {
    if (ids.contains(_assetId)) _assetId = null;
  }

  void migrateAssets(Map<String, String> identities) {
    _assetId = identities[_assetId] ?? _assetId;
  }

  Future<void> apply(
    WallpaperAsset asset, {
    ImageProcessingChoice? choice,
  }) async {
    if (_disposed || !_accepting)
      throw StateError('Wallpaper operations are paused');
    if (applying)
      throw StateError('A lock screen operation is already running');
    if (choice != null &&
        !processing.options.any((option) => option.key == choice.key)) {
      throw StateError('The selected image processing mode is unavailable');
    }
    await automation.manual(WallpaperExecutionKind.manualLockScreen, (
      lease,
    ) async {
      String? snapshot;
      try {
        try {
          snapshot = await application.currentLockScreenWallpaper();
        } catch (_) {}
        lease.checkpoint();
        await recover();
        final image = await application.prepareLockScreen(
          asset,
          processingChoice: choice,
          execution: lease,
        );
        await operations.applyLockScreen(
          imagePath: image,
          previous: snapshot,
          assetId: asset.id,
          lease: lease,
        );
        if (_disposed) return;
        final previousAsset = _assetId;
        _assetId = asset.id;
        final entry = history.record(asset.id, HistoryAction.lockScreen, null);
        undo.clearLockScreen();
        if (snapshot?.isNotEmpty ?? false) {
          undo.rememberLockScreen(
            LockScreenUndo(
              imagePath: snapshot!,
              assetId: previousAsset,
              historyEntry: entry,
            ),
          );
        }
        persist();
        notifyListeners();
      } on WallpaperExecutionCancelled {
        rethrow;
      } on UnresolvedWallpaperTransactions {
        rethrow;
      } catch (failure) {
        if (_disposed) return;
        final message = reportError(failure);
        history.record(
          asset.id,
          HistoryAction.lockScreen,
          null,
          success: false,
          error: message,
        );
        persist();
        notifyListeners();
        rethrow;
      }
    }, pauseAutomation: false);
  }

  Future<void> restore() async {
    if (_disposed || !_accepting || applying) return;
    final memento = undo.lockScreen;
    if (memento == null || memento.imagePath.isEmpty) return;
    await automation.manual(WallpaperExecutionKind.undoLockScreen, (
      lease,
    ) async {
      reportError(null);
      try {
        await recover();
        final current = await application.currentLockScreenWallpaper();
        await operations.applyLockScreen(
          imagePath: memento.imagePath,
          previous: current,
          assetId: memento.assetId,
          undo: true,
          lease: lease,
        );
        if (_disposed) return;
        _assetId = memento.assetId;
        history.removeLegacy(memento.historyEntry);
        undo.clearLockScreen();
        persist();
      } on WallpaperExecutionCancelled {
        rethrow;
      } on UnresolvedWallpaperTransactions {
        rethrow;
      } catch (failure) {
        reportError(failure);
      } finally {
        if (!_disposed) notifyListeners();
      }
    }, pauseAutomation: false);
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
