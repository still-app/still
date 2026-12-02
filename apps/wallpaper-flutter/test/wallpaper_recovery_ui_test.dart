import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/app.dart';
import 'package:still_desktop/features/wallpaper_session/views/recovery_panel.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/app_state_repository.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/core_cache_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';
import 'package:still_desktop/services/portable_data_service.dart';
import 'package:still_desktop/services/portable_log_service.dart';
import 'package:still_desktop/services/startup_service.dart';
import 'package:still_desktop/services/sync_service.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';
import 'package:still_desktop/state/still_app_state.dart';
import 'package:still_desktop/widgets/material_shell.dart';

class _RecordingAdapter implements WallpaperPlatform {
  _RecordingAdapter(this.image);
  final String image;
  int queries = 0, desktopSets = 0, lockSets = 0;
  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'recovery-ui-fixture',
        desktop: true,
        lockScreen: false,
        perDisplay: false,
        placements: {WallpaperPlacement.fill},
      );
  @override
  Future<Map<String, String>> currentDesktopWallpapers() async {
    queries++;
    return {'all': image};
  }

  @override
  Future<String?> currentLockScreenWallpaper() async => null;
  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'fixture-display',
      name: 'Fixture display',
      width: 1920,
      height: 1080,
      scale: 1,
      isPrimary: true,
    ),
  ];
  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    desktopSets++;
  }

  @override
  Future<void> setLockScreen({required String imagePath}) async {
    lockSets++;
  }
}

class _Repository implements AppStateRepository {
  PersistedAppState state = const PersistedAppState();
  PersistedAppSettings settings = const PersistedAppSettings(
    locale: 'en',
    autoCheckUpdates: false,
  );
  @override
  Future<PersistedAppState> loadState() async => state;
  @override
  Future<PersistedAppSettings> loadSettings() async => settings;
  @override
  Future<void> saveState(PersistedAppState value) async {
    state = value;
  }

  @override
  Future<void> saveSettings(PersistedAppSettings value) async {
    settings = value;
  }
}

class _Library implements LocalLibraryStore {
  _Library(this.asset);
  final WallpaperAsset asset;
  @override
  Future<List<WallpaperAsset>> scan() async => [asset];
  @override
  Future<List<WallpaperAsset>> importFiles(
    Iterable<String> sourcePaths,
  ) async => [];
  @override
  Stream<FileSystemEvent> watch() => const Stream.empty();
}

class _Cache implements CoreCacheStore {
  @override
  Future<CoreCacheUsage> inspect() async => CoreCacheUsage.empty;
  @override
  Future<CoreCacheMutation> enforceLimit(int maximumBytes) async =>
      const CoreCacheMutation(usage: CoreCacheUsage.empty);
  @override
  Future<CoreCacheMutation> clear() async =>
      const CoreCacheMutation(usage: CoreCacheUsage.empty);
}

class _Backups implements PortableDataStore {
  @override
  Future<List<PortableBackupInfo>> listBackups() async => [];
  @override
  Future<PortableBackupInfo> createBackup({
    bool includeCredentials = false,
    String? password,
  }) => throw UnsupportedError('Not used by recovery');
  @override
  Future<void> deleteBackup(String path) =>
      throw UnsupportedError('Not used by recovery');
  @override
  Future<void> restoreBackup(String path, {String? password}) =>
      throw UnsupportedError('Not used by recovery');
  @override
  Future<PortableDiagnosticsInfo> writeDiagnostics(
    Map<String, Object?> report,
  ) => throw UnsupportedError('Not used by recovery');
}

class _Logs implements StillLogSink {
  @override
  Future<List<Map<String, Object?>>> recent({int limit = 100}) async => [];
  @override
  Future<void> write({
    required StillLogLevel level,
    required String component,
    required String event,
    String? message,
    Map<String, Object?> data = const {},
  }) async {}
}

class _Startup implements StartupService {
  @override
  Future<bool> isEnabled() async => false;
  @override
  Future<void> setEnabled(bool enabled) async {}
}

class _NoSync implements SyncService {
  @override
  bool get available => false;
  @override
  Future<SyncAccountSession?> restoreSession() async => null;
  @override
  Future<SyncAccountSession> signIn() =>
      throw UnsupportedError('Not used by recovery');
  @override
  Future<void> signOut() async {}
}

class _Fixture {
  _Fixture(this.scratch, this.core, this.adapter, this.asset, this.prepared);
  final Directory scratch;
  final NativeCoreBridge core;
  final _RecordingAdapter adapter;
  final WallpaperAsset asset;
  final WallpaperTransactionRecord prepared;
  final repository = _Repository();

  static Future<_Fixture> create(File library) async {
    final scratch = await Directory.systemTemp.createTemp('still-recovery-ui-');
    final paths = PortablePaths.discover(root: '${scratch.path}/profile');
    final core = NativeCoreBridge.discover(
      paths: paths,
      libraryPath: library.path,
    );
    await core.openProfileLease();
    final image = File('${scratch.path}/Recovery fixture.png');
    await image.writeAsBytes(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==',
      ),
    );
    final scan = await core.request('scan_path', {'path': image.path}) as Map;
    final id = (scan['assetIds']! as List).single as String;
    await core.request('set_setting', {
      'key': 'plugins.updates',
      'value': jsonEncode({'channels': <String>[], 'automatic': false}),
    });
    await core.request('set_setting', {
      'key': 'sources.default_bootstrap_v1',
      'value': 'test-disabled',
    });
    final prepared = await WallpaperTransactionStore(bridge: core).prepare({
      'operation_id': WallpaperTransactionStore.newOperationId(),
      'kind': 'desktop',
      'driver_identity': 'adapter:recovery-ui-fixture',
      'asset_id': id,
      'targets': [
        {'image_path': image.path, 'placement': 'fill'},
      ],
    });
    final asset = WallpaperAsset(
      id: id,
      title: 'Recovery fixture',
      assetPath: image.path,
      sourceUri: image.uri.toString(),
      source: WallpaperSource.local,
      sourceDetail: 'Local fixture',
      width: 1,
      height: 1,
      fileSize: '68 B',
      author: '',
      license: '',
      palette: const [Colors.blue],
    );
    return _Fixture(
      scratch,
      core,
      _RecordingAdapter(image.path),
      asset,
      prepared,
    );
  }
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready, {
  String? reason,
}) async {
  if (ready()) return;
  final deadline = Stopwatch()..start();
  var attempt = 0;
  while (!ready() && deadline.elapsed < const Duration(seconds: 60)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.idle();
    if (ready()) {
      await tester.pump();
      return;
    }
    attempt++;
    if (attempt % 10 == 0) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
  if (ready()) {
    await tester.pump();
  }
  expect(ready(), true, reason: reason);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final name = Platform.isWindows
      ? 'wallpaper_flutter_bridge.dll'
      : Platform.isMacOS
      ? 'libwallpaper_flutter_bridge.dylib'
      : 'libwallpaper_flutter_bridge.so';
  final library = File(
    Platform.environment['STILL_TEST_CORE_LIBRARY'] ??
        '../../target/debug/$name',
  ).absolute;
  final skip = !library.existsSync();
  const channel = MethodChannel('com.still.app/window');
  setUp(() {
    // CachingAssetBundle keeps asset load Futures in the first test's
    // FakeAsync zone. Clear the bundle cache so each test gets fresh Futures.
    rootBundle.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => null);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  for (final confirmApplied in [true, false]) {
    testWidgets(
      'real unfinished intent is reviewed and ${confirmApplied ? 'confirmed' : 'discarded'} through the History UI without setting wallpaper',
      (tester) async {
        // Both placements exercise the contributed window action; compact
        // chrome must retain the same right-anchored native window controls.
        final width = confirmApplied ? 1440.0 : 520.0;
        await tester.binding.setSurfaceSize(Size(width, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = (await tester.runAsync(
          () => _Fixture.create(library),
        ))!;
        StillAppState? state;
        addTearDown(() async {
          final active = state;
          if (active != null) {
            var closed = false;
            Object? closeError;
            active.prepareToQuit().then(
              (_) => closed = true,
              onError: (Object error) {
                closeError = error;
                closed = true;
              },
            );
            await _waitFor(
              tester,
              () => closed,
              reason: 'Drain the app before releasing its profile lease',
            );
            expect(closeError, isNull);
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(() async {
            await fixture.core.closeUnusedProfileLease();
            await fixture.scratch.delete(recursive: true);
          });
        });
        expect(fixture.prepared.state, WallpaperTransactionState.prepared);
        var initialized = false;
        await tester.pumpWidget(
          StillApp(
            wallpaperService: WallpaperApplicationService(
              paths: fixture.core.paths,
              platform: fixture.adapter,
            ),
            coreBridge: fixture.core,
            stateRepository: fixture.repository,
            localLibraryRepository: _Library(fixture.asset),
            coreCacheStore: _Cache(),
            portableDataStore: _Backups(),
            logSink: _Logs(),
            startupService: _Startup(),
            syncService: _NoSync(),
            initialWallpapers: [fixture.asset],
            onInitialized: () async {
              initialized = true;
            },
          ),
        );
        state = tester
            .widget<MaterialStillShell>(find.byType(MaterialStillShell))
            .state;
        await _waitFor(tester, () => initialized);
        expect(
          state.wallpaperSession.operations.transactions.pending.single.state,
          WallpaperTransactionState.inDoubt,
        );
        expect(fixture.adapter.queries, greaterThan(0));
        expect(fixture.adapter.desktopSets, 0);
        expect(fixture.adapter.lockSets, 0);
        final review = find.byKey(const ValueKey('review-wallpaper-operation'));
        expect(review, findsOneWidget);
        final shell = tester.widget<MaterialStillShell>(
          find.byType(MaterialStillShell),
        );
        expect(
          shell.contributions
              .region('window_actions')
              .map((entry) => entry.route.key),
          contains('plugin:org.still.core.wallpaper:recovery-action'),
        );
        final chrome = tester.getRect(
          find.byKey(const ValueKey('window-chrome')),
        );
        final reviewBounds = tester.getRect(review);
        expect(reviewBounds.top, greaterThanOrEqualTo(chrome.top));
        expect(reviewBounds.bottom, lessThanOrEqualTo(chrome.bottom));
        expect(
          tester.getRect(find.byTooltip('Close')).right,
          closeTo(chrome.right, 0.01),
        );
        await tester.tap(review);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(const ValueKey('page-history')), findsOneWidget);
        expect(
          state.activePluginPage?.key,
          'plugin:org.still.core.wallpaper:history',
        );
        final panel = find.byType(WallpaperSessionRecoveryPanel);
        expect(panel, findsOneWidget);
        final recovery = tester.widget<WallpaperSessionRecoveryPanel>(panel);
        expect(recovery.operations, same(state.wallpaperSession.operations));
        expect(recovery.actions, same(state.wallpaperSession));
        expect(recovery.resolve, state.wallpaperSession.resolve);
        expect(recovery.retry, state.wallpaperSession.retryAccounting);
        expect(recovery.assetLookup!(fixture.asset.id)?.id, fixture.asset.id);
        final l10n = AppLocalizations.of(
          tester.element(find.byType(MaterialStillShell)),
        );
        final label = confirmApplied
            ? l10n.wallpaperRecoveryApplied
            : l10n.wallpaperRecoveryAbandon;
        expect(find.text(label), findsOneWidget);
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await _waitFor(
          tester,
          () => !state!.wallpaperSession.operations.transactions.hasPending,
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text(label), findsNothing);
        expect(
          find.byKey(const ValueKey('review-wallpaper-operation')),
          findsNothing,
        );
        expect(
          find.byKey(ValueKey('recovery-${fixture.prepared.operationId}')),
          findsNothing,
        );
        final record = (await tester.runAsync(
          () =>
              WallpaperTransactionStore(bridge: fixture.core)
                  .get(fixture.prepared.operationId),
        ))!;
        final snapshot =
            (await tester.runAsync(() => fixture.core.request('snapshot')))!
                as Map;
        final history = snapshot['history']! as List;
        expect(
          record.state,
          confirmApplied
              ? WallpaperTransactionState.committed
              : WallpaperTransactionState.abandoned,
        );
        expect(fixture.adapter.desktopSets, 0);
        expect(fixture.adapter.lockSets, 0);
        expect(history, hasLength(confirmApplied ? 1 : 0));
        if (confirmApplied) {
          final event = history.single as Map;
          expect(event['id'], fixture.prepared.historyEventIds.single);
          expect(event['asset_id'], fixture.asset.id);
          expect(event['succeeded'], true);
          expect(
            state.wallpaperSession.history.entries.map((entry) => entry.id),
            contains(event['id']),
            reason: 'The History UI must project the committed recovery event, not remain empty while SQLite contains it',
          );
          // The real FFI replies above may complete the projection after the
          // earlier frame. Render its notification before inspecting widgets.
          await tester.pump();
          expect(find.text(l10n.historyEmptyTitle), findsNothing);
        } else {
          expect(state.wallpaperSession.history.entries, isEmpty);
          expect(find.text(l10n.historyEmptyTitle), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
      skip: skip,
    );
  }
}
