import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'application/bootstrap.dart';
import 'l10n/l10n.dart';
import 'platform/launch_options.dart';
import 'platform/portable_paths.dart';
import 'platform/private_storage.dart';
import 'services/core_bridge.dart';
import 'services/data_root_selection.dart';
import 'services/portable_log_service.dart';
import 'services/storage_path_resolver.dart';
import 'services/window_control.dart';
import 'theme/still_components.dart';
import 'theme/still_design_system.dart';
import 'widgets/glass_surface.dart';
import 'widgets/pages/page_labels.dart';
import 'widgets/still_brand.dart';

void main(List<String> arguments) {
  StillLogSink? logger;
  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();
      PaintingBinding.instance.imageCache
        ..maximumSize = 30
        ..maximumSizeBytes = 12 << 20;
      FlutterError.onError = (details) {
        FlutterError.presentError(details);
        _writeUnhandled(
          logger,
          event: 'flutter_error',
          error: details.exception,
        );
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        _writeUnhandled(logger, event: 'platform_error', error: error);
        return true;
      };
      runApp(
        StillBootstrap(
          arguments: arguments,
          onLogSinkChanged: (value) => logger = value,
        ),
      );
    },
    (error, stack) =>
        _writeUnhandled(logger, event: 'zone_error', error: error),
  );
}

/// Resolve storage before constructing services that write to it.
/// The recovery UI works without a writable root or its logger.
class StillBootstrap extends StatefulWidget {
  const StillBootstrap({
    super.key,
    required this.arguments,
    this.onLogSinkChanged,
    this.resolvePaths,
    this.rememberRoot,
    this.applicationBuilder,
    this.claimDataRoot,
    this.prepareRoot,
    this.openDataSession,
  });

  final List<String> arguments;
  final ValueChanged<StillLogSink?>? onLogSinkChanged;
  final Future<PortablePaths> Function(String? root)? resolvePaths;
  final Future<void> Function(PortablePaths paths)? prepareRoot;
  final Future<CoreBridge> Function(PortablePaths paths)? openDataSession;
  final Future<void> Function(String root, Iterable<String> alternatives)?
  rememberRoot;
  final Widget Function(PortablePaths paths, List<String> arguments)?
  applicationBuilder;
  final Future<bool> Function(
    String root,
    List<String> arguments, {
    required bool background,
  })?
  claimDataRoot;

  @override
  State<StillBootstrap> createState() => _StillBootstrapState();
}

class _StillBootstrapState extends State<StillBootstrap> {
  Widget? _application;
  Object? _error, _rememberError;
  PortableDataRootConflictException? _rootConflict;
  String? _attemptedRoot, _sessionRoot;
  bool _loading = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load([String? chosenRoot]) async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _rememberError = null;
    });
    widget.onLogSinkChanged?.call(null);
    CoreBridge? bootstrapCore;
    var handedOff = false;
    try {
      final options = LaunchOptions.parse(widget.arguments);
      final contentArguments = options.resolveContentArguments();
      final root = chosenRoot ?? options.dataRoot;
      final PortablePaths paths;
      if (widget.resolvePaths case final resolve?) {
        paths = await resolve(root);
      } else {
        paths = await resolveStoragePaths(
          root: root,
          mode: root == null ? options.storageMode : null,
        );
        _attemptedRoot = paths.root;
      }
      if (!mounted || generation != _generation) return;
      _attemptedRoot = paths.root;
      // Only the root and native coordination files may exist before ownership
      // and the shared data-session lease. No business service has started yet.
      await (widget.prepareRoot ?? _prepareRoot)(paths);
      final owner = await (widget.claimDataRoot ?? WindowControl.claimDataRoot)(
        paths.root,
        contentArguments,
        background: options.background,
      );
      if (!mounted || generation != _generation) return;
      if (!owner) {
        // Native IPC explicitly accepted this launch. Do not open any services
        // or write application state in the secondary process.
        await WindowControl.quit();
        return;
      }
      bootstrapCore = await (widget.openDataSession ?? _openDataSession)(paths);
      if (!mounted || generation != _generation) return;
      final logger = PortableLogService(paths: paths);
      widget.onLogSinkChanged?.call(logger);
      _application =
          widget.applicationBuilder?.call(paths, contentArguments) ??
          StillApp(
            key: ValueKey('still-data-${paths.root}'),
            wallpaperService: createDefaultWallpaperService(
              paths: paths,
              coreBridge: bootstrapCore,
            ),
            coreBridge: bootstrapCore,
            logSink: logger,
            initialLaunchArguments: contentArguments.isEmpty
                ? const []
                : ['--', ...contentArguments],
            onInitialized: WindowControl.applicationReady,
          );
      handedOff = true;
      setState(() => _loading = false);
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = error;
        if (error is PortableDataRootConflictException) _rootConflict = error;
        _loading = false;
      });
      unawaited(_showRecoveryWindow());
    } finally {
      if (!handedOff && bootstrapCore is NativeCoreBridge) {
        await bootstrapCore.closeUnusedProfileLease();
      }
    }
  }

  static Future<void> _prepareRoot(PortablePaths paths) =>
      ensurePrivateDirectory(paths.root, restrictExisting: false);

  static Future<CoreBridge> _openDataSession(PortablePaths paths) async {
    final bridge = NativeCoreBridge.discover(paths: paths);
    await bridge.withExclusiveRootLease(
      () => bridge.request('prepare_storage_profile', {
        'layout': paths.storageLayout,
      }),
    );
    await bridge.openProfileLease();
    try {
      await paths.ensureLayout();
      return bridge;
    } catch (_) {
      await bridge.closeUnusedProfileLease();
      rethrow;
    }
  }

  Future<void> _chooseRoot(
    String root,
    PortableDataRootConflictException conflict,
  ) async {
    setState(() {
      _loading = true;
      _rememberError = null;
    });
    try {
      await (widget.rememberRoot ?? rememberCoordinatedDataRoot)(root, [
        conflict.preferredRoot,
        conflict.legacyRoot,
      ]);
      if (mounted) await _load(root);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _rememberError = error;
        _sessionRoot = root;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loading && _error == null && _application != null)
      return _application!;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      localeResolutionCallback: (preferred, _) =>
          resolveSupportedLocale(preferred?.toLanguageTag()),
      theme: ThemeData(useMaterial3: true),
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF111619),
      ),
      home: Builder(
        builder: (context) {
          final l10n = context.l10n;
          return Scaffold(
            body: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF111619), Color(0xFF28353B)],
                ),
              ),
              child: SafeArea(
                child: Stack(
                  children: [
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: 44,
                      child: Row(
                        children: [
                          Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onPanStart: (_) => unawaited(_startWindowDrag()),
                              child: const SizedBox.expand(),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: IconButton(
                              key: const ValueKey('quit-data-bootstrap'),
                              onPressed: () => unawaited(_quitRecoveryWindow()),
                              icon: const Icon(Icons.close, size: 18),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: _loading ? 420 : 780,
                        ),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(28),
                          child: StillGlassSurface(
                            surfaceOpacity: 0.3,
                            blurSigma: 32,
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                key: const ValueKey('data-bootstrap-screen'),
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const Align(
                                    alignment: Alignment.centerLeft,
                                    child: StillWordmark(
                                      width: 150,
                                      height: 85,
                                      onDark: true,
                                    ),
                                  ),
                                  const SizedBox(height: 24),
                                  if (_loading) ...[
                                    const Align(
                                      alignment: Alignment.centerLeft,
                                      child: SizedBox.square(
                                        dimension: 24,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 14),
                                    Text(l10n.bootstrapLoading),
                                  ] else ...[
                                    Text(
                                      l10n.bootstrapDataUnavailable,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleLarge,
                                    ),
                                    const SizedBox(height: 12),
                                    SelectableText(_error.toString()),
                                    if (_attemptedRoot != null) ...[
                                      const SizedBox(height: 8),
                                      SelectableText(
                                        readableFolderPath(_attemptedRoot!),
                                      ),
                                    ],
                                    if (_rootConflict case final conflict?) ...[
                                      const SizedBox(height: 20),
                                      Text(l10n.bootstrapChooseRoot),
                                      const SizedBox(height: 12),
                                      for (final root in [
                                        conflict.preferredRoot,
                                        conflict.legacyRoot,
                                      ])
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 12,
                                          ),
                                          child: StillSurfaceCard(
                                            padding: const EdgeInsets.all(
                                              StillSpace.md,
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                SelectableText(
                                                  readableFolderPath(root),
                                                ),
                                                const SizedBox(height: 10),
                                                FilledButton(
                                                  key: ValueKey(
                                                    'choose-data-root-$root',
                                                  ),
                                                  onPressed: () => _chooseRoot(
                                                    root,
                                                    conflict,
                                                  ),
                                                  child: Text(
                                                    l10n.bootstrapUseRoot,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                    ],
                                    if (_rememberError != null) ...[
                                      Text(
                                        l10n.bootstrapRememberFailed,
                                        style: TextStyle(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .error,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      SelectableText(_rememberError.toString()),
                                      const SizedBox(height: 10),
                                      Align(
                                        alignment: Alignment.centerLeft,
                                        child: FilledButton(
                                          key: const ValueKey(
                                            'use-data-root-this-session',
                                          ),
                                          onPressed: () => _load(_sessionRoot),
                                          child: Text(
                                            l10n.bootstrapSessionOnly,
                                          ),
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 16),
                                    Text(l10n.bootstrapRootHint),
                                    const SizedBox(height: 12),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: OutlinedButton.icon(
                                        key: const ValueKey(
                                          'retry-data-bootstrap',
                                        ),
                                        onPressed: _load,
                                        icon: const Icon(
                                          Icons.refresh,
                                          size: 20,
                                        ),
                                        label: Text(l10n.bootstrapRetry),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

Future<void> _showRecoveryWindow() async {
  try {
    await WindowControl.show();
  } on Object {
    // Hosts without this window capability still render the recovery UI.
  }
}

Future<void> _quitRecoveryWindow() async {
  try {
    await WindowControl.quit();
  } on Object {
    // Hosts without this window capability ignore quit requests.
  }
}

Future<void> _startWindowDrag() async {
  try {
    await WindowControl.startDrag();
  } on Object {
    // Hosts without native drag ignore pointer drag on the bootstrap bar.
  }
}

void _writeUnhandled(
  StillLogSink? logger, {
  required String event,
  required Object error,
}) {
  if (logger == null) return;
  unawaited(
    logger
        .write(
          level: StillLogLevel.error,
          component: 'application',
          event: event,
          message: error.toString(),
          data: {'errorType': error.runtimeType.toString()},
        )
        .onError((_, __) {}),
  );
}
