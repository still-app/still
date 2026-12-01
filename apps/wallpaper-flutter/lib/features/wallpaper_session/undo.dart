import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/app_state_models.dart';
import '../../platform/desktop_wallpaper_snapshot.dart';

@immutable
final class DesktopUndo {
  DesktopUndo({
    required this.before,
    required this.expected,
    required this.targetId,
    required Map<String, String> stableBindings,
    required this.resumeAutomation,
    required this.automationIntent,
    required this.historyEntry,
  }) : stableBindings = Map.unmodifiable(stableBindings);
  final DesktopWallpaperSnapshot before;
  final DesktopWallpaperSnapshot? expected;
  final String? targetId;
  final Map<String, String> stableBindings;
  final bool resumeAutomation;
  final int automationIntent;
  final WallpaperHistoryEntry historyEntry;
}

@immutable
final class LockScreenUndo {
  const LockScreenUndo({
    required this.imagePath,
    required this.assetId,
    required this.historyEntry,
  });
  final String imagePath;
  final String? assetId;
  final WallpaperHistoryEntry historyEntry;
}

/// Timed mementos only. Replaying them remains in the desktop/lock-screen
/// owners and uses the same operation journal as a normal apply.
final class WallpaperUndo extends ChangeNotifier {
  DesktopUndo? desktop;
  LockScreenUndo? lockScreen;
  int desktopSeconds = 0, lockScreenSeconds = 0;
  Timer? _timer;

  void rememberDesktop(DesktopUndo value) {
    desktop = value;
    desktopSeconds = 6;
    _start();
    notifyListeners();
  }

  void rememberLockScreen(LockScreenUndo value) {
    lockScreen = value;
    lockScreenSeconds = 6;
    _start();
    notifyListeners();
  }

  void clearDesktop() {
    desktop = null;
    desktopSeconds = 0;
    _stopIfEmpty();
    notifyListeners();
  }

  void clearLockScreen() {
    lockScreen = null;
    lockScreenSeconds = 0;
    _stopIfEmpty();
    notifyListeners();
  }

  void clear() {
    desktop = null;
    lockScreen = null;
    desktopSeconds = lockScreenSeconds = 0;
    _timer?.cancel();
    _timer = null;
    notifyListeners();
  }

  void _start() {
    _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (desktopSeconds > 0 && --desktopSeconds == 0) desktop = null;
      if (lockScreenSeconds > 0 && --lockScreenSeconds == 0) lockScreen = null;
      _stopIfEmpty();
      notifyListeners();
    });
  }

  void _stopIfEmpty() {
    if (desktopSeconds > 0 || lockScreenSeconds > 0) return;
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
