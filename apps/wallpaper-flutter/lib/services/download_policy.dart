import 'package:flutter/services.dart';

class WifiRequired implements Exception {
  const WifiRequired();
  @override
  String toString() => 'Downloads are paused until Wi-Fi is available';
}

class DownloadPolicy {
  DownloadPolicy({
    bool Function()? wifiOnly,
    String Function()? quality,
    Future<String> Function()? networkType,
  }) : _wifiOnly = wifiOnly ?? (() => false),
       _quality = quality ?? (() => 'original'),
       _networkType = networkType ?? _nativeNetworkType;
  final bool Function() _wifiOnly;
  final String Function() _quality;
  final Future<String> Function() _networkType;
  String get quality => switch (_quality()) {
    'balanced' => 'balanced',
    'spaceSaver' => 'space_saver',
    _ => 'original',
  };
  Future<void> check() async {
    if (_wifiOnly() && await _networkType() != 'wifi')
      throw const WifiRequired();
  }

  static Future<String> _nativeNetworkType() async {
    try {
      return await const MethodChannel('com.still.app/platform')
              .invokeMethod<String>('networkType') ??
          'unknown';
    } on PlatformException {
      return 'unknown';
    } on MissingPluginException {
      return 'unknown';
    }
  }
}
