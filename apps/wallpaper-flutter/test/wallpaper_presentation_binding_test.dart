import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/capabilities/wallpaper_actions.dart';
import 'package:still_desktop/models/persisted_app_data.dart';

import 'support/state_fixture_actions.dart';
import 'support/ui_test_persistence.dart';
import 'support/wallpaper_presentation_fixture.dart';

const secondTarget = WallpaperTarget(
  id: 'test-2',
  name: 'Second physical display',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'explicit desktop B and physical target 2 never read gallery selection A',
    () async {
      final fixture = await WallpaperPresentationFixture.create();
      final actions = fixture.state.wallpaperSession;
      await actions.applyDesktop(presentationB, target: secondTarget);
      expect(fixture.state.library.view.selected!.id, presentationA.id);
      expect(fixture.platform.calls.single, (
        image: presentationB.assetPath,
        display: 'test-2',
      ));
      expect(actions.isDesktop(presentationB, secondTarget), isTrue);
      expect(fixture.state.desktopWallpaperFor(1)!.id, presentationA.id);
      final history = fixture.state.wallpaperSession.history.entries.single;
      expect(history.wallpaperId, presentationB.id);
      expect(history.displayId, 'test-2');
      expect(history.success, isTrue);
      final transaction = fixture.core.wallpaperTransactions.values.single;
      expect(transaction['state'], 'committed');
      expect((transaction['intent'] as Map)['asset_id'], presentationB.id);
      expect(
        ((transaction['intent'] as Map)['targets'] as List)
            .single['display_id'],
        'test-2',
      );
      await actions.undoDesktop();
      expect(fixture.platform.calls.last, (
        image: presentationA.assetPath,
        display: 'test-2',
      ));
      expect(fixture.state.library.view.selected!.id, presentationA.id);
      expect(fixture.state.desktopWallpaperFor(2)!.id, presentationA.id);
    },
  );

  test('a removed physical target rejects rather than falling back to all displays', () async {
    final fixture = await WallpaperPresentationFixture.create();
    final actions = fixture.state.wallpaperSession;
    fixture.platform.availableDisplays = [
      fixture.state.wallpaperSession.displays.view.displays.first,
    ];
    fixture.state.handleDisplayMetricsChanged();
    await presentationUntil(
      () => fixture.state.wallpaperSession.displays.view.displays.length == 1,
    );
    await expectLater(
      actions.applyDesktop(presentationB, target: secondTarget),
      throwsStateError,
    );
    expect(() => actions.selectTarget(secondTarget), throwsStateError);
    expect(fixture.platform.calls, isEmpty);
    expect(fixture.core.wallpaperTransactions, isEmpty);
    expect(fixture.state.library.view.selected!.id, presentationA.id);
  });

  test('platform failure reaches the caller and retains B failure accounting and previous bindings', () async {
    final fixture = await WallpaperPresentationFixture.create();
    final actions = fixture.state.wallpaperSession;
    fixture.platform.failNext = true;
    await expectLater(
      actions.applyDesktop(presentationB, target: secondTarget),
      throwsA(
        isA<StateError>().having(
          (error) => error.toString(),
          'message',
          contains('test_native_failure'),
        ),
      ),
    );
    expect(fixture.platform.calls.first, (
      image: presentationB.assetPath,
      display: 'test-2',
    ));
    expect(fixture.state.library.view.selected!.id, presentationA.id);
    expect(fixture.state.desktopWallpaperFor(2)!.id, presentationA.id);
    expect(fixture.state.wallpaperSession.error, isNotNull);
    final history = fixture.state.wallpaperSession.history.entries.single;
    expect(history.wallpaperId, presentationB.id);
    expect(history.success, isFalse);
    expect(history.displayId, 'test-2');
    final record = fixture.core.wallpaperTransactions.values.single;
    expect(record['state'], anyOf('failed', 'in_doubt'));
    expect(record['failure'], isNotNull);
  });

  test(
    'explicit lock screen B and its awaited undo also leave gallery A selected',
    () async {
      final fixture = await WallpaperPresentationFixture.create();
      final actions = fixture.state.wallpaperSession;
      await actions.applyLockScreen(presentationB);
      expect(fixture.platform.lockCalls.single, presentationB.assetPath);
      expect(fixture.state.library.view.selected!.id, presentationA.id);
      expect(
        fixture.state.wallpaperSession.history.entries.single.wallpaperId,
        presentationB.id,
      );
      await actions.undoLockScreen();
      expect(fixture.platform.lockCalls.last, presentationA.assetPath);
      expect(fixture.state.library.view.selected!.id, presentationA.id);
    },
  );

  test('preview progress and foreign preparation keep revision stable and cancellation scoped', () async {
    final fixture = await WallpaperPresentationFixture.create();
    await fixture.loadPreviewModes();
    final preview = fixture.state.wallpaperSession.preview;
    final revision = preview.view.configurationRevision;
    fixture.core.renderGate = Completer<Object?>();
    final rendering = preview.render(
      presentationB,
      target: secondTarget,
      choice: naturalChoice,
    );
    final failure = expectLater(rendering, throwsStateError);
    await fixture.core.renderStarted.future;
    expect(fixture.core.imageRenders.single['input'], presentationB.assetPath);
    expect(fixture.core.imageRenders.single['width'], 1920);
    expect(fixture.core.imageRenders.single['height'], 1200);
    expect(fixture.state.library.view.selected!.id, presentationA.id);
    expect(fixture.platform.calls, isEmpty);
    await presentationUntil(() => preview.view.progress == 0.55);
    expect(preview.view.configurationRevision, revision);
    final foreign = Completer<void>();
    addTearDown(() {
      if (!foreign.isCompleted) foreign.complete();
    });
    final preparing = fixture.state.wallpaperSession.processing.enhancements
        .track('another.processor', () => foreign.future);
    expect(preview.view.configurationRevision, revision);
    await preview.cancel();
    await failure;
    expect(fixture.core.cancelled, contains(previewPlugin));
    expect(fixture.core.cancelled, isNot(contains('another.processor')));
    expect(
      fixture.state.wallpaperSession.processing.enhancements.busy(
        'another.processor',
      ),
      isTrue,
    );
    expect(preview.view.busy, isFalse);
    expect(preview.view.canCancel, isFalse);
    expect(preview.view.configurationRevision, revision);
    foreign.complete();
    await preparing;
    expect(preview.view.configurationRevision, revision);
  });

  test(
    'only real choice, target or configuration inputs advance preview revision',
    () async {
      final fixture = await WallpaperPresentationFixture.create();
      await fixture.loadPreviewModes();
      final actions = fixture.state.wallpaperSession;
      final preview = actions.preview;
      var revision = preview.view.configurationRevision;
      fixture.state.library.select(presentationB.id);
      expect(preview.view.configurationRevision, revision);
      preview.selectChoice(blurChoice);
      expect(preview.view.configurationRevision, greaterThan(revision));
      revision = preview.view.configurationRevision;
      preview.selectChoice(blurChoice);
      expect(preview.view.configurationRevision, revision);
      actions.selectTarget(secondTarget);
      expect(preview.view.configurationRevision, greaterThan(revision));
      revision = preview.view.configurationRevision;
      actions.selectTarget(secondTarget);
      expect(preview.view.configurationRevision, revision);
      fixture.core.configuration = {
        'detail_strength': 0.25,
        'execution': 'local',
      };
      await fixture.state.wallpaperSession.refreshEnhancement(previewPlugin);
      expect(preview.view.configurationRevision, revision);
      fixture.core.configuration['detail_strength'] = 0.75;
      await fixture.state.wallpaperSession.refreshEnhancement(previewPlugin);
      expect(preview.view.configurationRevision, greaterThan(revision));
    },
  );

  test('undo retains the saved 45 second grace when the default policy has no interval trigger', () async {
    final fixture = await WallpaperPresentationFixture.create(
      repository: MemoryAppStateRepository(
        settings: const PersistedAppSettings(rotationIntervalSeconds: 45),
      ),
    );
    final state = fixture.state;
    final configuration = state.automationWorkspace.runtime.config!.toJson();
    configuration['enabled'] = true;
    for (final rule in configuration['rules'] as List) {
      if ((rule as Map)['id'] == configuration['defaultPolicyId']) {
        rule['triggers'] = [
          {'type': 'on_wake'},
        ];
      }
    }
    expect(
      await state.automationWorkspace.runtime.applyJson(
        jsonEncode(configuration),
        expectedRevision: state.automationWorkspace.runtime.revision!,
      ),
      isTrue,
      reason: state.automationWorkspace.runtime.error,
    );
    expect(
      state.automationWorkspace.view.interval,
      const Duration(seconds: 45),
    );
    expect(state.automationWorkspace.view.enabled, isTrue);
    final actions = state.wallpaperSession;
    await actions.applyDesktop(presentationB, target: secondTarget);
    expect(state.automationWorkspace.view.enabled, isFalse);

    final beforeUndo = DateTime.now();
    await actions.undoDesktop();
    final afterUndo = DateTime.now();
    expect(state.automationWorkspace.view.enabled, isTrue);
    final resumeAfter = state.automationWorkspace.runtime.config!.resumeAfter!;
    expect(
      resumeAfter.isBefore(beforeUndo.add(const Duration(seconds: 45))),
      isFalse,
    );
    expect(
      resumeAfter.isAfter(afterUndo.add(const Duration(seconds: 45))),
      isFalse,
    );
    expect(fixture.platform.calls.last, (
      image: presentationA.assetPath,
      display: 'test-2',
    ));
  });
}
