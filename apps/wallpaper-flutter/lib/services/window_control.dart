import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract final class WindowControl {
  static const _channel = MethodChannel('com.still.app/window');
  static final StreamController<String> _trayActionsController =
      StreamController<String>.broadcast();
  static final ValueNotifier<bool> windowVisible = ValueNotifier(true);
  static Future<void> Function()? _onSystemWake;
  static VoidCallback? _onDisplaysChanged;
  static Future<void> Function(List<String> arguments)? _onExternalCommand;
  static Future<void> Function()? _onPrepareToQuit;
  static void Function(String action)? _onTrayAction;
  static bool _channelHandlerRegistered = false;

  static Stream<String> get trayActions {
    _ensureMethodCallHandler();
    return _trayActionsController.stream;
  }

  static void setTrayActionHandler(void Function(String action)? handler) {
    _onTrayAction = handler;
    if (handler != null) {
      if (_hasBinding) {
        _channelHandlerRegistered = true;
        _channel.setMethodCallHandler(_handleMethodCall);
      }
    } else {
      _maybeClearMethodCallHandler();
    }
  }

  static bool get _hasBinding {
    try {
      ServicesBinding.instance;
      return true;
    } on Object {
      return false;
    }
  }

  static void _ensureMethodCallHandler() {
    if (_channelHandlerRegistered || !_hasBinding) return;
    _channelHandlerRegistered = true;
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  static void _maybeClearMethodCallHandler() {
    if (!_channelHandlerRegistered || !_hasBinding) return;
    if (_onSystemWake == null &&
        _onDisplaysChanged == null &&
        _onExternalCommand == null &&
        _onPrepareToQuit == null &&
        _onTrayAction == null &&
        !_trayActionsController.hasListener) {
      _channelHandlerRegistered = false;
      _channel.setMethodCallHandler(null);
    }
  }

  static Future<void> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'prepareToQuit':
        final handler = _onPrepareToQuit;
        if (handler == null) {
          throw PlatformException(
            code: 'handler_unavailable',
            message: 'The data session shutdown handler is unavailable.',
          );
        }
        await handler();
      case 'systemWake':
        await _onSystemWake?.call();
      case 'displaysChanged':
        _onDisplaysChanged?.call();
      case 'externalCommand':
        final arguments = (call.arguments as List<Object?>? ?? const [])
            .whereType<String>()
            .toList(growable: false);
        final handler = _onExternalCommand;
        if (handler == null) {
          throw PlatformException(
            code: 'handler_unavailable',
            message: 'The external command handler is unavailable.',
          );
        }
        await handler(arguments);
      case 'trayAction':
        final action = call.arguments;
        if (action is String && action.isNotEmpty) {
          _onTrayAction?.call(action);
          if (!_trayActionsController.isClosed) {
            _trayActionsController.add(action);
          }
        }
      case 'windowVisibilityChanged':
        final args = call.arguments;
        if (args is Map) {
          windowVisible.value = args['visible'] != false;
        }
    }
  }

  static void setSystemEventHandlers({
    required Future<void> Function() onSystemWake,
    required VoidCallback onDisplaysChanged,
    required Future<void> Function(List<String> arguments) onExternalCommand,
    Future<void> Function()? onPrepareToQuit,
  }) {
    _onSystemWake = onSystemWake;
    _onDisplaysChanged = onDisplaysChanged;
    _onExternalCommand = onExternalCommand;
    _onPrepareToQuit = onPrepareToQuit;
    _channelHandlerRegistered = true;
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  static void clearSystemEventHandlers() {
    _onSystemWake = null;
    _onDisplaysChanged = null;
    _onExternalCommand = null;
    _onPrepareToQuit = null;
    _maybeClearMethodCallHandler();
  }

  static Future<void> minimize() => _channel.invokeMethod<void>('minimize');

  static Future<void> show() => _channel.invokeMethod<void>('show');

  /// Returns true only when this process owns this physical data directory.
  /// False means the existing owner has acknowledged the launch arguments.
  static Future<bool> claimDataRoot(
    String root,
    List<String> arguments, {
    required bool background,
  }) async {
    if (defaultTargetPlatform != TargetPlatform.windows &&
        defaultTargetPlatform != TargetPlatform.linux &&
        defaultTargetPlatform != TargetPlatform.macOS)
      return true;
    _ensureMethodCallHandler();
    final owner = await _channel.invokeMethod<bool>('claimDataRoot', {
      'dataRoot': root,
      'arguments': arguments,
      'background': background,
    });
    if (owner == null)
      throw PlatformException(
        code: 'instance_claim_failed',
        message: 'The instance owner did not acknowledge this launch.',
      );
    if (owner && background) {
      windowVisible.value = false;
    }
    return owner;
  }

  static Future<void> applicationReady() async {
    if (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS)
      await _channel.invokeMethod<void>('applicationReady');
  }

  /// Close new launch imports and wait for all accepted imports to complete.
  /// A failed barrier remains closed. Reopening is explicit and requires drain.
  static Future<void> setDataMaintenance(bool enabled) =>
      _channel.invokeMethod<void>('setDataMaintenance', enabled);

  static Future<void> toggleMaximize() =>
      _channel.invokeMethod<void>('toggleMaximize');

  static Future<void> close() => _channel.invokeMethod<void>('close');

  static Future<void> quit() => _channel.invokeMethod<void>('quit');

  static Future<void> setLocale(String? languageCode) =>
      _channel.invokeMethod<void>('setLocale', languageCode);

  static Future<void> updateTrayTooltip(String tooltip) async {
    if (!_hasBinding) return;
    if (defaultTargetPlatform != TargetPlatform.windows &&
        defaultTargetPlatform != TargetPlatform.linux &&
        defaultTargetPlatform != TargetPlatform.macOS) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('updateTrayTooltip', tooltip);
    } on MissingPluginException {
      // Platforms without tray tooltip support can safely ignore updates.
    }
  }

  static Future<void> updateTrayMenu(List<Map<String, Object?>> items) async {
    if (!_hasBinding) return;
    if (defaultTargetPlatform != TargetPlatform.windows &&
        defaultTargetPlatform != TargetPlatform.linux &&
        defaultTargetPlatform != TargetPlatform.macOS) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('updateTrayMenu', items);
    } on MissingPluginException {
      // Platforms without dynamic tray menu support safely ignore updates.
    }
  }

  static Future<void> trimWorkingSet() async {
    if (!_hasBinding) return;
    if (defaultTargetPlatform != TargetPlatform.windows &&
        defaultTargetPlatform != TargetPlatform.linux &&
        defaultTargetPlatform != TargetPlatform.macOS) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('trimWorkingSet');
    } on MissingPluginException {
      // Ignore in headless/widget tests.
    }
  }

  static Future<void> startDrag() => _channel.invokeMethod<void>('startDrag');

  static Future<List<String>> pickImages() async {
    final values = await _channel.invokeListMethod<Object?>('pickImages');
    return (values ?? const []).whereType<String>().toList(growable: false);
  }

  static Future<String?> pickDirectory() =>
      _channel.invokeMethod<String>('pickDirectory');

  static Future<String?> pickFile({
    List<String> extensions = const [],
    String? title,
  }) {
    _validateExtensions(extensions);
    return _channel.invokeMethod<String>('pickFile', {
      'extensions': extensions,
      if (title != null) 'title': title,
    });
  }

  static Future<String?> saveFile({
    required String suggestedName,
    List<String> extensions = const [],
    String? title,
  }) {
    _validateExtensions(extensions);
    if (suggestedName.isEmpty || suggestedName.contains(RegExp(r'[/\\\x00]'))) {
      throw ArgumentError.value(
        suggestedName,
        'suggestedName',
        'Use a filename without a directory',
      );
    }
    return _channel.invokeMethod<String>('saveFile', {
      'suggestedName': suggestedName,
      'extensions': extensions,
      if (title != null) 'title': title,
    });
  }

  static void _validateExtensions(List<String> extensions) {
    if (extensions.any(
      (extension) => !RegExp(r'^[A-Za-z0-9]+$').hasMatch(extension),
    )) {
      throw ArgumentError.value(
        extensions,
        'extensions',
        'Use extensions without dots',
      );
    }
  }
}
