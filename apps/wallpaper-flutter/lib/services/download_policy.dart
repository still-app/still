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
    bool Function()? landscapeOnly,
    String Function()? minResolution,
    (int, int) Function()? primaryDisplaySize,
    Future<String> Function()? networkType,
  }) : _wifiOnly = wifiOnly ?? (() => false),
       _quality = quality ?? (() => 'original'),
       _landscapeOnly = landscapeOnly ?? (() => false),
       _minResolution = minResolution ?? (() => 'any'),
       _primaryDisplaySize = primaryDisplaySize ?? (() => (0, 0)),
       _networkType = networkType ?? _nativeNetworkType;
  final bool Function() _wifiOnly;
  final String Function() _quality;
  final bool Function() _landscapeOnly;
  final String Function() _minResolution;
  final (int, int) Function() _primaryDisplaySize;
  final Future<String> Function() _networkType;
  String get quality => switch (_quality()) {
    'balanced' => 'balanced',
    'spaceSaver' => 'space_saver',
    _ => 'original',
  };
  bool get landscapeOnly => _landscapeOnly();
  (int, int) get minDimensions => switch (_minResolution()) {
    'matchDisplay' => () {
      final (w, h) = _primaryDisplaySize();
      if (w > 0 && h > 0) {
        return ((w * 0.8).round(), (h * 0.8).round());
      }
      return (1536, 864);
    }(),
    'fhd' => (1920, 1080),
    'qhd' => (2560, 1440),
    'uhd' => (3840, 2160),
    _ => (0, 0),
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
