import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

import '../platform/launch_options.dart';
import '../platform/native_windows_platform.dart';
import '../platform/platform_driver_manager.dart';
import '../platform/portable_paths.dart';
import '../services/core_bridge.dart';
import '../services/portable_log_service.dart';
import '../services/sync_service.dart';
import '../services/wallpaper_application_service.dart';

WallpaperApplicationService createDefaultWallpaperService({
  required PortablePaths paths,
  required CoreBridge coreBridge,
}) => WallpaperApplicationService(
  paths: paths,
  platform: Platform.isWindows && coreBridge is NativeCoreBridge
      ? PlatformDriverManager(
          paths: paths,
          nativePlatform: NativeWindowsDesktopPlatform(coreBridge),
          nativeBundledDriverId: 'org.still.platform.windows',
        )
      : null,
);

CoreBridge discoverCoreBridge(PortablePaths paths) {
  try {
    return NativeCoreBridge.discover(paths: paths);
  } on CoreBridgeUnavailableException catch (error) {
    return UnavailableCoreBridge(error.message);
  } on Object catch (error) {
    return UnavailableCoreBridge(error.toString());
  }
}

String newAppUuid() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0'));
  final value = hex.join();
  return '${value.substring(0, 8)}-'
      '${value.substring(8, 12)}-'
      '${value.substring(12, 16)}-'
      '${value.substring(16, 20)}-'
      '${value.substring(20)}';
}

void recordAppError(
  StillLogSink logSink,
  String component,
  String event,
  Object error,
) {
  final code = switch (error) {
    PlatformException value => value.code,
    SyncServiceException value => value.code,
    _ => error.runtimeType.toString(),
  };
  unawaited(
    logSink
        .write(
          level: StillLogLevel.error,
          component: component,
          event: event,
          message: error.toString(),
          data: {'code': code},
        )
        .onError((_, __) {}),
  );
}

List<String> resolveExternalImportImages(List<String> arguments) {
  final contentArguments = LaunchOptions.parse(arguments).contentArguments;
  final images = <String>[];
  final seen = <String>{};
  for (final argument in contentArguments) {
    if (argument.isEmpty) continue;
    final file = File(argument).absolute;
    final extension = file.path.split('.').last.toLowerCase();
    if (!const {'jpg', 'jpeg', 'png', 'webp', 'bmp'}.contains(extension) ||
        !FileSystemEntity.isFileSync(file.path) ||
        !seen.add(file.path)) {
      continue;
    }
    images.add(file.path);
  }
  return images;
}
