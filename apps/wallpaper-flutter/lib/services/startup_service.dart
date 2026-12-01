import 'dart:io';

import 'package:flutter/services.dart';

abstract interface class StartupService {
  Future<bool> isEnabled();

  Future<void> setEnabled(bool enabled);
}

final class NativeStartupService implements StartupService {
  const NativeStartupService({required this.dataRoot});

  final String dataRoot;

  static const _channel = MethodChannel('com.still.app/window');

  @override
  Future<bool> isEnabled() async =>
      await _channel.invokeMethod<bool>('isLaunchAtStartupEnabled', {
        'dataRoot': _validatedRoot,
      }) ??
      false;

  @override
  Future<void> setEnabled(bool enabled) => _channel.invokeMethod<void>(
    'setLaunchAtStartupEnabled',
    {'enabled': enabled, 'dataRoot': _validatedRoot},
  );

  String get _validatedRoot {
    if (dataRoot.isEmpty ||
        dataRoot.contains('\u0000') ||
        !Directory(dataRoot).isAbsolute) {
      throw ArgumentError.value(
        dataRoot,
        'dataRoot',
        'Use an absolute data directory',
      );
    }
    return dataRoot;
  }
}
