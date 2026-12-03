import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets(
    'desktop actions create history and displays only manage local fit',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('wallpaper-alpine')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-target-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-target-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('set-desktop-button')));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('打开菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('历史'));
      await tester.pumpAndSettle();
      expect(find.text('静水山脊'), findsOneWidget);
      expect(find.text('设为桌面 · Test display 2'), findsOneWidget);
      expect(find.text('刚刚'), findsOneWidget);

      await tester.tap(find.byTooltip('打开菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示器'));
      await tester.pumpAndSettle();
      expect(find.text('按屏幕单独设置'), findsNothing);
      expect(find.byType(SegmentedButton<int>), findsNothing);
      expect(find.text('适配方式'), findsNWidgets(2));
      expect(find.text('更换壁纸'), findsOneWidget);
      expect(find.text('选择壁纸'), findsOneWidget);
    },
  );

  testWidgets(
    'undo restores exact native appearance with global option scope',
    (tester) async {
      final platform = NativeAppearancePlatform();
      final before = await platform.captureDesktopState();
      await tester.pumpWidget(
        testApp(platform: platform, useRealApplicationService: true),
      );
      await waitForAutomation(tester);
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      state.wallpaperSession.displays.selectTargetIndex(2);
      state.library.select('iceland');
      state.setSelectedAsDesktopWallpaper();
      await pumpUntil(
        tester,
        () => state.canUndoDesktop && !state.wallpaperSession.desktop.applying,
      );
      expect(state.desktopUndoRestoresAppearance, isTrue);
      expect(platform.position, isNot(2));
      expect(platform.images['test-1'], before.images['test-1']);
      state.wallpaperSession.undoDesktop();
      await pumpUntil(
        tester,
        () =>
            platform.restoreCalls == 1 &&
            !state.wallpaperSession.desktop.applying,
      );
      expect((await platform.captureDesktopState()).matches(before), isTrue);
    },
  );

  testWidgets(
    'undo refuses to overwrite a later external native appearance change',
    (tester) async {
      final platform = NativeAppearancePlatform();
      await tester.pumpWidget(
        testApp(platform: platform, useRealApplicationService: true),
      );
      await waitForAutomation(tester);
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      state.wallpaperSession.displays.selectTargetIndex(2);
      state.library.select('iceland');
      state.setSelectedAsDesktopWallpaper();
      await pumpUntil(
        tester,
        () => state.canUndoDesktop && !state.wallpaperSession.desktop.applying,
      );
      platform.position = 3;
      final external = await platform.captureDesktopState();
      state.wallpaperSession.undoDesktop();
      await pumpUntil(
        tester,
        () =>
            state.wallpaperSession.error != null &&
            !state.wallpaperSession.desktop.applying,
      );
      expect(platform.restoreCalls, 0);
      expect((await platform.captureDesktopState()).matches(external), isTrue);
    },
  );

  testWidgets(
    'partial native undo compensates the complete appearance before retry',
    (tester) async {
      final platform = NativeAppearancePlatform();
      final before = await platform.captureDesktopState();
      await tester.pumpWidget(
        testApp(platform: platform, useRealApplicationService: true),
      );
      await waitForAutomation(tester);
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      state.wallpaperSession.displays.selectTargetIndex(0);
      state.library.select('iceland');
      state.setSelectedAsDesktopWallpaper();
      await pumpUntil(
        tester,
        () => state.canUndoDesktop && !state.wallpaperSession.desktop.applying,
      );
      final applied = await platform.captureDesktopState();
      platform.failNextRestore = true;
      state.wallpaperSession.undoDesktop();
      await pumpUntil(
        tester,
        () =>
            state.wallpaperSession.error != null &&
            !state.wallpaperSession.desktop.applying,
      );
      expect(platform.restoreCalls, 2);
      expect((await platform.captureDesktopState()).matches(applied), isTrue);
      expect(state.canUndoDesktop, isTrue);
      state.wallpaperSession.undoDesktop();
      await pumpUntil(
        tester,
        () =>
            platform.restoreCalls == 3 &&
            !state.wallpaperSession.desktop.applying,
      );
      expect((await platform.captureDesktopState()).matches(before), isTrue);
    },
  );

  testWidgets(
    'failed single-screen native transaction rolls back only its target',
    (tester) async {
      final platform = RecordingNativePlatform()..failNext = true;
      await tester.pumpWidget(
        testApp(platform: platform, useRealApplicationService: true),
      );
      await waitForAutomation(tester);
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      state.wallpaperSession.displays.selectTargetIndex(2);
      state.library.select('iceland');
      state.setSelectedAsDesktopWallpaper();
      await pumpUntil(
        tester,
        () =>
            platform.calls.length == 2 &&
            !state.wallpaperSession.desktop.applying,
      );
      expect(platform.calls.map((call) => call.display), ['test-2', 'test-2']);
      expect(platform.calls.last.image, '/previous/two.png');
      expect(state.wallpaperSession.history.entries.first.success, isFalse);
    },
  );

  testWidgets(
    'a later pause during native undo wins over restoring old playback',
    (tester) async {
      final platform = RecordingNativePlatform();
      await tester.pumpWidget(
        testApp(platform: platform, useRealApplicationService: true),
      );
      await waitForAutomation(tester);
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      unawaited(state.automationWorkspace.runtime.setEnabled(true));
      await pumpUntil(tester, () => state.automationWorkspace.view.enabled);
      state.wallpaperSession.displays.selectTargetIndex(1);
      state.library.select('iceland');
      state.setSelectedAsDesktopWallpaper();
      await pumpUntil(
        tester,
        () => state.canUndoDesktop && !state.wallpaperSession.desktop.applying,
      );
      expect(state.automationWorkspace.view.enabled, isFalse);
      final gate = Completer<void>();
      platform.gate = gate;
      state.wallpaperSession.undoDesktop();
      await pumpUntil(tester, () => platform.calls.length == 2);
      unawaited(state.automationWorkspace.runtime.setEnabled(false));
      await tester.pump();
      gate.complete();
      await pumpUntil(
        tester,
        () => !state.canUndoDesktop && !state.wallpaperSession.desktop.applying,
      );
      expect(state.automationWorkspace.view.enabled, isFalse);
      expect(state.automationWorkspace.runtime.config!.resumeAfter, isNull);
      expect(platform.calls.map((call) => call.display), ['test-1', 'test-1']);
    },
  );

  testWidgets(
    'a native automatic mutation without query support finishes accounting before manual intent',
    (tester) async {
      final platform = RecordingNativePlatform(desktopSnapshot: const {});
      final core = MemoryCoreBridge();
      await tester.pumpWidget(
        testApp(
          coreAssetIds: true,
          platform: platform,
          coreBridge: core,
          useRealApplicationService: true,
        ),
      );
      await waitForAutomation(tester);
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      unawaited(state.automationWorkspace.runtime.setEnabled(true));
      await pumpUntil(tester, () => state.automationWorkspace.view.enabled);
      await tester.pump();
      core.nextActions = [
        {
          'ruleId': state.automationWorkspace.runtime.config!.defaultPolicyId,
          'assetId': coreFixtureIds['iceland']!,
          'imagePath': File('test/fixtures/images/iceland-coast.png')
              .absolute
              .path,
          'displayIds': ['test-1'],
          'placement': 'fill',
        },
      ];
      final gate = Completer<void>();
      platform.gate = gate;
      unawaited(state.automationWorkspace.runtime.event('timer'));
      await pumpUntil(tester, () => platform.calls.length == 1);
      state.wallpaperSession.displays.selectTargetIndex(1);
      state.library.select(coreFixtureIds['alpine']!);
      state.setSelectedAsDesktopWallpaper();
      await tester.pump();
      gate.complete();
      await pumpUntil(
        tester,
        () => platform.calls.length == 2 && core.executionResults.length == 2,
      );
      expect(core.executionResults.map((result) => result['asset_id']), [
        coreFixtureIds['iceland']!,
        coreFixtureIds['alpine']!,
      ]);
      expect(
        core.executionResults.every((result) => result['succeeded'] == true),
        isTrue,
      );
      expect(state.desktopWallpaperFor(1)?.id, coreFixtureIds['alpine']!);
      expect(state.automationWorkspace.view.enabled, isFalse);
    },
  );

  testWidgets(
    'history recovery replans without repeating the completed native mutation',
    (tester) async {
      final platform = RecordingNativePlatform();
      final core = MemoryCoreBridge();
      await tester.pumpWidget(
        testApp(
          coreAssetIds: true,
          platform: platform,
          coreBridge: core,
          useRealApplicationService: true,
        ),
      );
      await waitForAutomation(tester);
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      unawaited(state.automationWorkspace.runtime.setEnabled(true));
      await pumpUntil(tester, () => state.automationWorkspace.view.enabled);
      await tester.pump();
      final action = <String, Object?>{
        'ruleId': state.automationWorkspace.runtime.config!.defaultPolicyId,
        'assetId': coreFixtureIds['iceland']!,
        'imagePath': File('test/fixtures/images/iceland-coast.png')
            .absolute
            .path,
        'displayIds': ['test-1'],
        'placement': 'fill',
      };
      core.failExecutionResults = true;
      core.nextActions = [action];
      unawaited(state.automationWorkspace.runtime.event('timer'));
      await pumpUntil(
        tester,
        () =>
            platform.calls.length == 1 &&
            state.automationWorkspace.runtime.error != null,
      );
      expect(core.executionResults, isEmpty);
      core.failExecutionResults = false;
      // The plan was calculated before the failed record could advance its due
      // cursor. Recovery must discard it and let the core calculate again.
      core.nextActions = [action];
      unawaited(state.automationWorkspace.runtime.event('timer'));
      await pumpUntil(
        tester,
        () =>
            core.executionResults.length == 1 &&
            state.rotationRulesError == null,
      );
      await tester.pump();
      expect(platform.calls, hasLength(1));
      expect(
        core.executionResults.single['asset_id'],
        coreFixtureIds['iceland']!,
      );
      expect(state.desktopWallpaperFor(1)?.id, coreFixtureIds['iceland']!);
    },
  );

  testWidgets(
    'global undo records the restored asset in the global candidate history',
    (tester) async {
      final core = MemoryCoreBridge();
      await tester.pumpWidget(
        testApp(
          coreAssetIds: true,
          coreBridge: core,
          platform: RecordingNativePlatform(
            trackCurrent: true,
            perDisplay: false,
            desktopSnapshot: {'all': '/previous/global.png'},
          ),
        ),
      );
      await waitForAutomation(tester);
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      state.library.select(coreFixtureIds['iceland']!);
      state.setSelectedAsDesktopWallpaper();
      await pumpUntil(
        tester,
        () =>
            core.executionResults.length == 1 &&
            !state.wallpaperSession.desktop.applying,
      );
      state.library.select(coreFixtureIds['alpine']!);
      state.setSelectedAsDesktopWallpaper();
      await pumpUntil(
        tester,
        () =>
            core.executionResults.length == 2 &&
            !state.wallpaperSession.desktop.applying,
      );
      expect(state.canUndoDesktop, isTrue);
      state.wallpaperSession.undoDesktop();
      await pumpUntil(
        tester,
        () => !state.canUndoDesktop && !state.wallpaperSession.desktop.applying,
      );
      expect(
        core.executionResults,
        hasLength(3),
        reason:
            'Global Undo must preserve its restored asset in the journal: ${jsonEncode(core.wallpaperTransactions.values.toList())}',
      );
      expect(
        core.executionResults.last['asset_id'],
        coreFixtureIds['iceland']!,
      );
      expect(core.executionResults.last['display_id'], isNull);
      expect(state.desktopWallpaperFor(1)?.id, coreFixtureIds['iceland']!);
      expect(state.desktopWallpaperFor(2)?.id, coreFixtureIds['iceland']!);
    },
  );

  testWidgets('desktop and lock actions expose a timed reversible state', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wallpaper-iceland')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('set-desktop-button')));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('undo-desktop-button')),
        matching: find.byIcon(Icons.undo),
      ),
      findsOneWidget,
    );
    expect(find.text('撤销 · 6 秒'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('undo-desktop-button')));
    await tester.pumpAndSettle();
    expect(find.text('设为桌面'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('display-target-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('set-lock-screen-button')));
    await tester.pump();
    expect(find.text('撤销 · 6 秒'), findsOneWidget);
    await tester.pump(const Duration(seconds: 7));
    await tester.pump();
    expect(find.text('设为锁屏'), findsOneWidget);

    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('历史'));
    await tester.pumpAndSettle();
    expect(find.text('设为桌面 · Test display 1'), findsNothing);
    expect(find.text('设为锁屏 · 锁屏'), findsOneWidget);
  });

  testWidgets('history keeps a disabled snapshot after its image is removed', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MemoryAppStateRepository(
      state: PersistedAppState(
        history: [
          PersistedHistoryItem(
            id: 'removed-history',
            wallpaperId: 'removed-local-file',
            action: 'desktop',
            occurredAt: DateTime.utc(2026, 8, 5, 12),
            title: 'Removed local file',
          ),
        ],
      ),
    );

    await tester.pumpWidget(testApp(repository: repository));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('历史'));
    await tester.pumpAndSettle();

    expect(find.text('Removed local file'), findsOneWidget);
    expect(find.text('原图已不可用'), findsOneWidget);
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('clear-history')));
    await tester.pumpAndSettle();
    expect(find.text('清空所有本地应用记录？此操作不会删除壁纸文件。'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('confirm-clear-history')));
    await tester.pumpAndSettle();
    expect(find.text('Removed local file'), findsNothing);
    expect(find.text('还没有应用记录'), findsOneWidget);
  });
}
