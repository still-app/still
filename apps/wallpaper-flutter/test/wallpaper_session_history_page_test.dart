import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/capabilities/wallpaper_actions.dart';
import 'package:still_desktop/features/wallpaper_session/history.dart';
import 'package:still_desktop/features/wallpaper_session/views/history_page.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/app_state_models.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';
import 'package:still_desktop/services/wallpaper_operations_service.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';

import 'support/ui_test_core.dart';
import 'support/ui_test_platform.dart';
import 'support/wallpaper_presentation_fixture.dart' show presentationA;

void main() {
  testWidgets(
    'live history keeps missing-image snapshot and only opens existing library assets',
    (tester) async {
      final f = await _Fixture.create();
      f.history.restore([
        _saved('present', presentationA.id, title: 'Saved title'),
        _saved('missing', 'removed', title: 'A removed coastline'),
      ]);
      await tester.pumpWidget(_app(f.page()));
      await tester.pumpAndSettle();
      expect(find.text(presentationA.title), findsOneWidget);
      expect(find.text('A removed coastline'), findsOneWidget);
      expect(find.text('Original image is unavailable'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('history-entry-missing')));
      expect(f.shown, isEmpty);
      await tester.tap(find.byKey(const ValueKey('history-entry-present')));
      expect(f.shown, [presentationA.id]);
      f.history.restore([_saved('replacement', presentationA.id)]);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('history-entry-missing')), findsNothing);
      expect(
        find.byKey(const ValueKey('history-entry-replacement')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'clear confirmation delegates to the one queue and clears the same durable ledger',
    (tester) async {
      final f = await _Fixture.create();
      final record = await f.prepare();
      await f.operations.transactions.store.markNativeApplied(
        record.operationId,
        appliedAt: DateTime.now(),
      );
      await f.operations.transactions.store.commit(record.operationId);
      await f.history.refresh();
      await tester.pumpWidget(_app(f.page()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('clear-history')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(f.clearCalls, 0);
      final gate = Completer<void>();
      final blocker = f.queue.run(
        WallpaperExecutionKind.displayProbe,
        (_) => gate.future,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('clear-history')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-clear-history')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(f.clearCalls, 0);
      expect(f.history.entries, hasLength(1));
      gate.complete();
      await blocker;
      await tester.pumpAndSettle();
      expect(f.clearCalls, 1);
      expect(f.history.entries, isEmpty);
      expect(await f.operations.transactions.store.history(), isEmpty);
      expect(
        f.core.wallpaperTransactions[record.operationId]!['state'],
        'committed',
      );
      expect(f.platform.calls, isEmpty);
    },
  );

  testWidgets(
    'uncertain operation auto-reconciles silently without manual confirm UI or native replay',
    (tester) async {
      final f = await _Fixture.create();
      final record = await f.prepare();
      await f.operations.recover();
      await tester.pumpWidget(_app(f.page()));
      await tester.pumpAndSettle();
      expect(f.operations.transactions.hasPending, isFalse);
      expect(
        find.byKey(ValueKey('recovery-${record.operationId}')),
        findsNothing,
      );
      expect(f.platform.calls, isEmpty);
    },
  );

  testWidgets(
    'failed accounting stays visible and explicit retry settles existing journal',
    (tester) async {
      final f = await _Fixture.create();
      final record = await f.prepare();
      await f.operations.transactions.store.markNativeApplied(
        record.operationId,
        appliedAt: DateTime.now(),
      );
      f.core.failExecutionResults = true;
      await expectLater(f.operations.recover(), throwsStateError);
      await tester.pumpWidget(_app(f.page()));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('history_database_unavailable'),
        findsOneWidget,
      );
      expect(f.core.executionResults, isEmpty);
      f.core.failExecutionResults = false;
      await tester.tap(find.byKey(const ValueKey('retry-history')));
      await tester.pumpAndSettle();
      expect(f.retryCalls, 1);
      expect(f.operations.transactions.hasPending, isFalse);
      expect(find.textContaining('history_database_unavailable'), findsNothing);
      expect(f.history.entries, hasLength(1));
      expect(f.core.executionResults, hasLength(1));
      expect(f.platform.calls, isEmpty);
    },
  );

  testWidgets(
    'synced and Windows Default_Monitor history entries never mislabel active displays as disconnected',
    (tester) async {
      final f = await _Fixture.create();
      final syntheticJournal = await f.operations.transactions.store.prepare({
        'operation_id': WallpaperTransactionStore.newOperationId(),
        'kind': 'desktop',
        'driver_identity': 'test',
        'asset_id': presentationA.id,
        'targets': [
          {
            'display_id': r'\\?\DISPLAY#Default_Monitor#1&c528b8a&0&UID256#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}',
            'image_path': presentationA.assetPath,
            'placement': 'fill',
          },
        ],
      });
      await f.operations.transactions.store.markNativeApplied(
        syntheticJournal.operationId,
        appliedAt: DateTime.now(),
      );
      await f.operations.transactions.store.commit(
        syntheticJournal.operationId,
      );
      f.displays = const [
        DisplayDescriptor(
          id: r'\\?\DISPLAY#AUS2719#5&1faef57&0&UID4356#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}',
          name: 'VG27AQL5A',
          width: 2560,
          height: 1440,
          scale: 1,
          isPrimary: true,
        ),
      ];
      await f.history.refresh();
      f.history.merge(
        'synced-no-display',
        WallpaperHistoryEntry(
          id: 'synced-no-display',
          wallpaperId: presentationA.id,
          action: HistoryAction.desktop,
          displayTarget: null,
          occurredAt: DateTime.now().subtract(const Duration(minutes: 5)),
          title: 'Remote synced wallpaper',
        ),
      );
      f.history.merge(
        'synced-named-display',
        WallpaperHistoryEntry(
          id: 'synced-named-display',
          wallpaperId: presentationA.id,
          action: HistoryAction.rotation,
          displayTarget: null,
          displayName: 'Studio Display',
          occurredAt: DateTime.now().subtract(const Duration(minutes: 10)),
          title: 'Remote named wallpaper',
        ),
      );
      await tester.pumpWidget(_app(f.page()));
      await tester.pumpAndSettle();

      expect(find.textContaining('VG27AQL5A'), findsOneWidget);
      expect(find.textContaining('Studio Display'), findsOneWidget);
      expect(find.text('Disconnected display'), findsNothing);
      expect(find.textContaining('Disconnected display'), findsNothing);
    },
  );

  testWidgets(
    'narrow layout and large type retain snapshot and optional extensions',
    (tester) async {
      final f = await _Fixture.create();
      f.history.restore([
        _saved(
          'missing',
          'removed',
          title:
              'A long, preserved photograph title for a disconnected display',
          failure: 'The old driver could not finish setting this image.',
        ),
      ]);
      tester.view.physicalSize = const Size(480, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        _app(
          MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
            child: f.page(extensions: (_) => const Text('History extension')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('A long, preserved'), findsOneWidget);
      expect(find.text('History extension'), findsOneWidget);
      expect(
        tester
            .widget<InkWell>(
              find.byKey(const ValueKey('history-entry-missing')),
            )
            .onTap,
        isNull,
      );
    },
  );

  testWidgets(
    'cross-device synced history entry resolves local asset via sourceUri and opens local asset id',
    (tester) async {
      final f = await _Fixture.create();
      f.history.restore([
        PersistedHistoryItem(
          id: 'synced-entry',
          wallpaperId: 'remote-device-uuid',
          action: 'rotation',
          occurredAt: DateTime.now().subtract(const Duration(minutes: 2)),
          title: 'Different Remote Title',
          sourceUri: '${presentationA.sourceUri}?utm_source=Still',
        ),
      ]);
      await tester.pumpWidget(
        _app(
          f.page(
            resolveEntryAsset: (entry) =>
                entry.sourceUri != null &&
                    entry.sourceUri!.startsWith(presentationA.sourceUri)
                ? presentationA
                : null,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Original image is unavailable'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('history-entry-synced-entry')),
      );
      expect(f.shown, [presentationA.id]);
    },
  );
}

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);
PersistedHistoryItem _saved(
  String id,
  String asset, {
  String? title,
  String? failure,
}) => PersistedHistoryItem(
  id: id,
  wallpaperId: asset,
  action: 'desktop',
  occurredAt: DateTime.now().subtract(const Duration(hours: 19)),
  displayTarget: 1,
  title: title,
  success: failure == null,
  error: failure,
);

class _Actions extends ChangeNotifier implements WallpaperActions {
  void changed() => notifyListeners();
  @override
  WallpaperActionsView get view => WallpaperActionsView(
    targets: const [WallpaperTarget(id: 'physical-1', name: 'Physical screen')],
  );
  @override
  void selectTarget(WallpaperTarget target) =>
      throw UnsupportedError('No display mutation in history');
  @override
  bool isDesktop(WallpaperAsset asset, WallpaperTarget target) => false;
  @override
  Future<void> applyDesktop(
    WallpaperAsset asset, {
    required WallpaperTarget target,
    ImageProcessingChoice? choice,
  }) => throw UnsupportedError('No native application in history');
  @override
  Future<void> applyLockScreen(
    WallpaperAsset asset, {
    ImageProcessingChoice? choice,
  }) => throw UnsupportedError('No native application in history');
  @override
  Future<void> undoDesktop() => throw UnsupportedError('No undo in history');
  @override
  Future<void> undoLockScreen() => throw UnsupportedError('No undo in history');
}

class _Fixture {
  _Fixture(
    this.root,
    this.core,
    this.platform,
    this.operations,
    this.history,
    this.actions,
    this.queue,
  );
  final Directory root;
  final MemoryCoreBridge core;
  final RecordingNativePlatform platform;
  final WallpaperOperationsService operations;
  final WallpaperHistory history;
  final _Actions actions;
  final WallpaperExecutionQueue queue;
  List<DisplayDescriptor> displays = const [];
  final shown = <String>[];
  int clearCalls = 0, retryCalls = 0;
  static Future<_Fixture> create() async {
    final root = Directory.systemTemp.createTempSync('still-history-page-');
    final core = MemoryCoreBridge();
    final actions = _Actions();
    final platform = RecordingNativePlatform();
    late _Fixture fixture;
    late WallpaperHistory history;
    late WallpaperOperationsService operations;
    operations = WallpaperOperationsService(
      application: FakeWallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
        platform: platform,
      ),
      core: core,
      onChanged: () {
        history.recordError(operations.transactions.error);
        actions.changed();
      },
    );
    history = WallpaperHistory(
      operations: operations,
      assets: () => [presentationA],
      displays: () => fixture.displays,
      newId: () => 'local-history',
      persist: () {},
    );
    final queue = WallpaperExecutionQueue(onChanged: actions.changed);
    fixture = _Fixture(
      root,
      core,
      platform,
      operations,
      history,
      actions,
      queue,
    );
    addTearDown(() {
      queue.dispose();
      history.dispose();
      actions.dispose();
      root.deleteSync(recursive: true);
    });
    return fixture;
  }

  Future<WallpaperTransactionRecord> prepare() =>
      operations.transactions.store.prepare({
        'operation_id': WallpaperTransactionStore.newOperationId(),
        'kind': 'desktop',
        'driver_identity': 'test',
        'asset_id': presentationA.id,
        'targets': [
          {
            'display_id': 'physical-1',
            'image_path': presentationA.assetPath,
            'placement': 'fill',
          },
        ],
      });
  WallpaperHistoryPage page({
    WidgetBuilder? extensions,
    WallpaperAsset? Function(WallpaperHistoryEntry)? resolveEntryAsset,
  }) => WallpaperHistoryPage(
    history: history,
    actions: actions,
    retry: () async {
      await queue.run(WallpaperExecutionKind.platformChange, (_) async {
        retryCalls++;
        await operations.recover();
        await history.refresh();
      });
    },
    clear: () async {
      await queue.run(WallpaperExecutionKind.platformChange, (_) async {
        clearCalls++;
        await history.clear();
      });
    },
    assetLookup: (id) => id == presentationA.id ? presentationA : null,
    resolveEntryAsset: resolveEntryAsset,
    showAsset: shown.add,
    extensions: extensions,
  );
}
