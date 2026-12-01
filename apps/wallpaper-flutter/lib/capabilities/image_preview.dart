import 'package:flutter/foundation.dart';

import '../models/image_processor.dart';
import '../models/wallpaper_asset.dart';
import 'wallpaper_actions.dart';

@immutable
class ImagePreviewView {
  ImagePreviewView({
    Iterable<ImageProcessingChoice> options = const [],
    this.choice,
    this.hasOverride = false,
    this.target,
    this.configurationRevision = 0,
    this.canSelect = true,
    this.busy = false,
    this.taskLabel,
    this.progress,
    this.canCancel = false,
  }) : options = List.unmodifiable(options);
  final List<ImageProcessingChoice> options;
  final ImageProcessingChoice? choice;
  final bool hasOverride, canSelect, busy, canCancel;
  final WallpaperTarget? target;

  /// Changes only when render inputs change, never for task progress updates.
  final int configurationRevision;
  final String? taskLabel;
  final double? progress;
}

/// A bounded preview task, independent of the gallery and plugin management.
abstract class ImagePreviewCapability implements Listenable {
  ImagePreviewView get view;
  void selectChoice(ImageProcessingChoice choice);
  void resetChoice();
  Future<String?> render(
    WallpaperAsset asset, {
    required WallpaperTarget target,
    ImageProcessingChoice? choice,
  });
  Future<void> cancel();
}
