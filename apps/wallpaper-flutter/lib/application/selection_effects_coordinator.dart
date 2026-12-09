import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../features/library_workspace/controller.dart';
import '../features/settings_workspace/controller.dart';
import '../features/wallpaper_session/controller.dart';
import '../features/wallpaper_sync/controller.dart';
import '../features/widgets_workspace/controller.dart';
import '../l10n/l10n.dart';
import '../models/asset_identity.dart';
import '../models/wallpaper_asset.dart';
import '../models/wallpaper_story.dart';
import '../services/core_bridge.dart';
import '../services/download_policy.dart';
import '../services/story_translation_service.dart';
import '../services/wallpaper_application_service.dart';
import 'wallpaper_sync_auth.dart';

/// Owns library selection side-effects: gallery/detail revision signals,
/// story translation projection, and best-effort preview-to-original upgrades.
final class SelectionEffectsCoordinator {
  SelectionEffectsCoordinator({
    required this.library,
    required this.wallpaperSession,
    required this.settingsWorkspace,
    required this.storyTranslation,
    required this.widgetsWorkspace,
    required this.wallpaperSync,
    required this.coreBridge,
    required this.downloadPolicy,
    required this.wallpaperService,
    required this.isInitializationComplete,
    required this.isDisposed,
    required this.isWindowVisible,
    required this.scheduleStatePersist,
    required this.notifySyncIfInitialized,
    required this.notifyHost,
    required this.recordError,
    this.pluginSupportsResolve,
  });

  final LibraryWorkspaceController library;
  final WallpaperSession wallpaperSession;
  final SettingsWorkspaceController settingsWorkspace;
  final StoryTranslationService storyTranslation;
  final WidgetsWorkspaceController widgetsWorkspace;
  final WallpaperSyncController wallpaperSync;
  final CoreBridge coreBridge;
  final DownloadPolicy downloadPolicy;
  final WallpaperApplicationService wallpaperService;
  final bool Function() isInitializationComplete;
  final bool Function() isDisposed;
  final bool Function() isWindowVisible;
  final VoidCallback scheduleStatePersist;
  final VoidCallback notifySyncIfInitialized;
  final VoidCallback notifyHost;
  final void Function(String component, String event, Object error) recordError;
  final bool Function(String pluginId)? pluginSupportsResolve;

  final ValueNotifier<int> _galleryRevision = ValueNotifier(0);
  final ValueNotifier<int> _detailRevision = ValueNotifier(0);
  final Set<String> _upgradingOriginalIds = {};
  final Set<String> _checkedOriginalIds = {};
  final Set<String> _resolvingMetadataIds = {};
  final Set<String> _checkedMetadataIds = {};
  String? _pendingVisibleSelectionId;
  int? _pendingVisibleSelectionSlot;

  ValueListenable<int> get galleryListenable => _galleryRevision;
  ValueListenable<int> get detailListenable => _detailRevision;

  void bind() {
    storyTranslation.addListener(_onStoryTranslationChanged);
  }

  void refreshGallery() {
    if (!isDisposed()) _galleryRevision.value++;
  }

  void refreshDetail() {
    if (isDisposed()) return;
    _updateStoryTranslation();
    _maybeUpgradeSelectedAsset(library.view.selected);
    _maybeResolveSelectedAssetMetadata(library.view.selected);
    _detailRevision.value++;
  }

  void handleLibraryChanged(LibraryChange change) {
    if (isDisposed()) return;
    if (change.domains.contains(LibraryChangeDomain.selection)) {
      wallpaperSession.preview.resetChoice();
    }
    if (change.domains.contains(LibraryChangeDomain.catalog)) {
      wallpaperSession.retainAssets(library.catalog.byId.keys.toSet());
      if (isInitializationComplete() &&
          (change.addedIds.isNotEmpty || change.removedIds.isNotEmpty)) {
        settingsWorkspace.scheduleCacheInspection();
      }
    }
    if (change.domains.contains(LibraryChangeDomain.persistence)) {
      scheduleStatePersist();
    }
    final galleryChanged = change.domains.any(
      (domain) =>
          domain != LibraryChangeDomain.selection &&
          domain != LibraryChangeDomain.persistence,
    );
    if (galleryChanged) refreshGallery();
    refreshDetail();
    if (change.domains.contains(LibraryChangeDomain.selection)) {
      widgetsWorkspace.notifyContextChanged(selectionChanged: true);
    }
    if (galleryChanged) notifyHost();
  }

  void handleAutomaticApplied(String id, {int? sequenceSlot}) {
    if (isDisposed()) return;
    final asset = library.asset(id);
    if (asset == null) return;
    final resolvedSlot = library.recordAppliedSlot(
      id,
      sequenceSlot: sequenceSlot,
    );
    if (isWindowVisible()) {
      _pendingVisibleSelectionId = null;
      _pendingVisibleSelectionSlot = null;
      library.select(id, reveal: true, slotIndex: resolvedSlot);
    } else {
      _pendingVisibleSelectionId = id;
      _pendingVisibleSelectionSlot = resolvedSlot;
    }
    triggerAutoWallpaperSync(
      wallpaperSync: wallpaperSync,
      asset: asset,
      fromAutomaticRotation: true,
      onError: recordError,
    );
  }

  void handleWindowVisibilityChanged({required bool visible}) {
    if (!visible || isDisposed()) return;
    final pending = _pendingVisibleSelectionId;
    final pendingSlot = _pendingVisibleSelectionSlot;
    _pendingVisibleSelectionId = null;
    _pendingVisibleSelectionSlot = null;
    if (pending == null || !library.catalog.byId.containsKey(pending)) {
      return;
    }
    if (pending != library.view.selected?.id ||
        (pendingSlot != null && pendingSlot != library.selectedSlotIndex)) {
      library.select(pending, reveal: true, slotIndex: pendingSlot);
    }
    library.syncAmbient();
    refreshDetail();
    notifyHost();
  }

  void _updateStoryTranslation() {
    final asset = library.view.selected;
    final language =
        settingsWorkspace.locale.value?.toLanguageTag() ??
        resolveAppLanguageTag(Platform.localeName);
    storyTranslation.setStory(
      text: asset == null ? '' : WallpaperStory.fromAsset(asset).body,
      targetLanguage: language,
    );
  }

  static void _recordBoundedChecked(Set<String> checked, String id) {
    if (checked.length >= 512) {
      checked.remove(checked.first);
    }
    checked.add(id);
  }

  void _maybeUpgradeSelectedAsset(WallpaperAsset? asset) {
    if (!isInitializationComplete() || isDisposed() || !coreBridge.available) {
      return;
    }
    if (asset == null || !isCoreAssetId(asset.id) || !asset.isPreview) return;
    if (_upgradingOriginalIds.contains(asset.id) ||
        _checkedOriginalIds.contains(asset.id)) {
      return;
    }
    _upgradingOriginalIds.add(asset.id);
    unawaited(() async {
      try {
        await downloadPolicy.check();
        await wallpaperService.ensureOriginal?.call(asset.id);
        _recordBoundedChecked(_checkedOriginalIds, asset.id);
      } catch (_) {
        // Offline, Wi-Fi-only paused, or transient error keeps asset retryable.
      } finally {
        _upgradingOriginalIds.remove(asset.id);
      }
    }());
  }

  void _maybeResolveSelectedAssetMetadata(WallpaperAsset? asset) {
    if (!isInitializationComplete() || isDisposed() || !coreBridge.available) {
      return;
    }
    if (asset == null || !isCoreAssetId(asset.id)) return;
    final pluginId = asset.sourcePluginId;
    if (pluginId == null ||
        asset.detailResolved ||
        !(pluginSupportsResolve?.call(pluginId) ?? false)) {
      return;
    }
    if (_resolvingMetadataIds.contains(asset.id) ||
        _checkedMetadataIds.contains(asset.id)) {
      return;
    }
    _resolvingMetadataIds.add(asset.id);
    unawaited(() async {
      try {
        await downloadPolicy.check();
        final result = await coreBridge.resolveAssetMetadata(asset.id);
        _recordBoundedChecked(_checkedMetadataIds, asset.id);
        if (result['resolved'] == true && !isDisposed()) {
          unawaited(library.refreshSources());
        }
      } catch (_) {
        // Offline, Wi-Fi-only paused, or rate-limited retains existing metadata for retry.
      } finally {
        _resolvingMetadataIds.remove(asset.id);
      }
    }());
  }

  void _onStoryTranslationChanged() {
    if (isDisposed()) return;
    _detailRevision.value++;
    widgetsWorkspace.notifyContextChanged();
    notifySyncIfInitialized();
    notifyHost();
  }

  void dispose() {
    storyTranslation.removeListener(_onStoryTranslationChanged);
    _galleryRevision.dispose();
    _detailRevision.dispose();
  }
}
