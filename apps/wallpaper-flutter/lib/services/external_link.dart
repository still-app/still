import 'package:flutter/services.dart';

abstract final class ExternalLink {
  static const _channel = MethodChannel('com.still.app/window');

  static Future<bool> open(String uri) async {
    try {
      return await _channel.invokeMethod<bool>('openExternal', uri) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
