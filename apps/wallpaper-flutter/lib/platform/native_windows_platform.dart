import 'dart:io';

import '../services/core_bridge.dart';
import 'desktop_wallpaper_snapshot.dart';
import 'platform_driver.dart';
import 'wallpaper_platform.dart';

/// In-process Windows desktop backend wired through the Rust FFI bridge
/// (`IDesktopWallpaper`), eliminating per-operation helper subprocesses.
class NativeWindowsDesktopPlatform
    implements
        WallpaperPlatform,
        DesktopStatePlatform,
        WallpaperExecutionIdentity {
  NativeWindowsDesktopPlatform(this._bridge);

  static const identity = 'native:windows-idesktopwallpaper';

  final CoreBridge _bridge;

  @override
  Future<String> executionIdentity() => Future.value(identity);

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async {
    final result = await _bridge.request('native_desktop', const {
      'command': 'capabilities',
    });
    if (result is! Map<Object?, Object?>) {
      throw const PlatformDriverException(
        'Invalid native desktop capabilities',
      );
    }
    return WallpaperPlatformCapabilities.fromMap(result);
  }

  @override
  Future<List<DisplayDescriptor>> listDisplays() async {
    final result = await _bridge.request('native_desktop', const {
      'command': 'list_displays',
    });
    if (result is! List<Object?>) {
      throw const PlatformDriverException('Invalid native display descriptors');
    }
    return result
        .whereType<Map<Object?, Object?>>()
        .map(DisplayDescriptor.fromMap)
        .toList(growable: false);
  }

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async {
    final result = await _bridge.request('native_desktop', const {
      'command': 'current_desktop_wallpapers',
    });
    if (result is! Map<Object?, Object?>) {
      return const {};
    }
    return {
      for (final entry in result.entries)
        if (entry.key is String && entry.value is String)
          entry.key! as String: entry.value! as String,
    };
  }

  @override
  Future<DesktopWallpaperSnapshot?> captureDesktopState() async {
    final result = await _bridge.request('native_desktop', const {
      'command': 'capture_desktop_state',
    });
    if (result == null) return null;
    if (result is! Map<Object?, Object?>) {
      throw const PlatformDriverException('Invalid native desktop snapshot');
    }
    final state = result['state'];
    final driverIdentity = result['driverIdentity'];
    if (state is! Map<Object?, Object?> || driverIdentity is! String) {
      throw const PlatformDriverException('Invalid native desktop snapshot');
    }
    return DesktopWallpaperSnapshot.native(
      state.cast<String, Object?>(),
      driverIdentity: driverIdentity,
    );
  }

  @override
  Future<void> restoreDesktopState(DesktopWallpaperSnapshot snapshot) async {
    if (!snapshot.exact || snapshot.driverIdentity != identity) {
      throw const PlatformDriverException(
        'Desktop snapshot belongs to another driver or version',
      );
    }
    await _bridge.request('native_desktop', {
      'command': 'restore_desktop_state',
      'snapshot': {
        'driverIdentity': snapshot.driverIdentity,
        'state': snapshot.toNativeJson(),
      },
    });
  }

  @override
  Future<String?> currentLockScreenWallpaper() => Future.value(null);

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    await _bridge.request('native_desktop', {
      'command': 'set_desktop',
      'image': File(imagePath).absolute.path,
      'placement': placement.wireName,
      if (displayId != null && displayId.isNotEmpty) 'display': displayId,
    });
  }

  @override
  Future<void> setLockScreen({required String imagePath}) =>
      Future.error(const PlatformDriverException('lock_screen_unavailable'));
}
