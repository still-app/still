import 'package:flutter/foundation.dart';

import '../models/image_processor.dart';
import '../models/wallpaper_asset.dart';

@immutable
class WallpaperTarget {
  const WallpaperTarget({required this.id, required this.name});

  /// Null means all displays. Physical display IDs never depend on list order.
  final String? id;
  final String name;
  @override
  bool operator ==(Object other) => other is WallpaperTarget && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

@immutable
class WallpaperUndoState {
  const WallpaperUndoState({
    required this.seconds,
    this.restoresAppearance = false,
  });
  final int seconds;
  final bool restoresAppearance;
}

@immutable
class WallpaperActionsView {
  WallpaperActionsView({
    Iterable<WallpaperTarget> targets = const [],
    this.target = const WallpaperTarget(id: null, name: ''),
    this.canSetDesktop = false,
    this.canSetLockScreen = false,
    this.canTargetDisplays = false,
    this.applyingDesktop = false,
    this.applyingLockScreen = false,
    this.desktopUndo,
    this.lockScreenUndo,
  }) : targets = List.unmodifiable(targets);

  /// Individual displays; the all-displays choice is represented by null ID.
  final List<WallpaperTarget> targets;
  final WallpaperTarget target;
  final bool canSetDesktop, canSetLockScreen, canTargetDisplays;
  final bool applyingDesktop, applyingLockScreen;
  final WallpaperUndoState? desktopUndo, lockScreenUndo;
}

class UnresolvedWallpaperTransactions implements Exception {
  const UnresolvedWallpaperTransactions();
  @override
  String toString() =>
      'Review the unfinished wallpaper operation before continuing';
}

/// Only wallpaper application and target state cross this boundary. The
/// capability never owns gallery assets, selection, filtering or navigation.
abstract class WallpaperActions implements Listenable {
  WallpaperActionsView get view;
  void selectTarget(WallpaperTarget target);
  bool isDesktop(WallpaperAsset asset, WallpaperTarget target);
  Future<void> applyDesktop(
    WallpaperAsset asset, {
    required WallpaperTarget target,
    ImageProcessingChoice? choice,
  });
  Future<void> applyLockScreen(
    WallpaperAsset asset, {
    ImageProcessingChoice? choice,
  });
  Future<void> undoDesktop();
  Future<void> undoLockScreen();
}
