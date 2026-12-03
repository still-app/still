import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:still_desktop/capabilities/image_preview.dart';
import 'package:still_desktop/capabilities/wallpaper_actions.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';

const firstTarget = WallpaperTarget(id: 'monitor-one', name: 'First monitor');
const secondTarget = WallpaperTarget(id: 'monitor-two', name: 'Second monitor');
const fitChoice = ImageProcessingChoice(
  pluginId: 'test.processor',
  id: 'blur',
  labels: {'en': 'Blur background'},
  descriptions: {'en': 'Keep the complete image'},
);

class LibraryTestActions extends ChangeNotifier implements WallpaperActions {
  WallpaperTarget target = firstTarget;
  final calls = <({String asset, String? target, String? choice})>[];
  @override
  WallpaperActionsView get view => WallpaperActionsView(
    targets: const [firstTarget, secondTarget],
    target: target,
    canSetDesktop: true,
    canSetLockScreen: true,
    canTargetDisplays: true,
  );
  @override
  void selectTarget(WallpaperTarget value) {
    target = value;
    notifyListeners();
  }

  @override
  bool isDesktop(WallpaperAsset asset, WallpaperTarget target) => false;
  @override
  Future<void> applyDesktop(
    WallpaperAsset asset, {
    required WallpaperTarget target,
    ImageProcessingChoice? choice,
  }) async {
    calls.add((asset: asset.id, target: target.id, choice: choice?.key));
  }

  @override
  Future<void> applyLockScreen(
    WallpaperAsset asset, {
    ImageProcessingChoice? choice,
  }) async {}
  @override
  Future<void> undoDesktop() async {}
  @override
  Future<void> undoLockScreen() async {}
}

class LibraryTestPreview extends ChangeNotifier
    implements ImagePreviewCapability {
  bool enabled = false, hasOverride = false, cancelled = false;
  int revision = 0, renders = 0;
  double? progress;
  Completer<String?>? pending;
  ImageProcessingChoice? savedDefault;
  final calls = <({String asset, String? target})>[];
  @override
  ImagePreviewView get view => ImagePreviewView(
    options: enabled ? const [fitChoice] : const [],
    choice: enabled ? (savedDefault ?? fitChoice) : null,
    hasOverride: hasOverride,
    target: firstTarget,
    displayAspectRatio: 16 / 9,
    canSaveDefault: enabled,
    configurationRevision: revision,
    busy: pending != null,
    progress: progress,
    taskLabel: pending == null ? null : 'Preparing image',
    canCancel: pending != null,
  );
  @override
  void selectChoice(ImageProcessingChoice choice) {
    hasOverride = true;
    revision++;
    notifyListeners();
  }

  @override
  void resetChoice() {
    hasOverride = false;
    revision++;
    notifyListeners();
  }

  @override
  Future<void> saveAsDefault(ImageProcessingChoice choice) async {
    savedDefault = choice;
    hasOverride = false;
    revision++;
    notifyListeners();
  }

  @override
  Future<String?> render(
    WallpaperAsset asset, {
    required WallpaperTarget target,
    ImageProcessingChoice? choice,
  }) {
    renders++;
    calls.add((asset: asset.id, target: target.id));
    return pending?.future ?? Future.value(asset.assetPath);
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}
