import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_session/displays.dart';
import 'package:still_desktop/models/app_state_models.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';

import 'support/ui_test_platform.dart';

const a = DisplayDescriptor(
  id: 'panel-a',
  name: 'A',
  width: 3840,
  height: 2160,
  scale: 2,
  isPrimary: true,
  legacyIds: ['0'],
);
const b = DisplayDescriptor(
  id: 'panel-b',
  name: 'B',
  width: 2560,
  height: 1440,
  scale: 1.5,
  isPrimary: false,
  legacyIds: ['1'],
);

class DisplayPlatform extends FakeWallpaperPlatform {
  List<DisplayDescriptor> screens = [a, b];
  Set<WallpaperPlacement> supported = {...WallpaperPlacement.values};
  Object? failure;
  Completer<void>? gate;
  int probes = 0;
  @override
  Future<WallpaperPlatformCapabilities> capabilities() async {
    probes++;
    await gate?.future;
    if (failure case final value?) throw value;
    return WallpaperPlatformCapabilities(
      adapter: 'test',
      desktop: true,
      lockScreen: false,
      perDisplay: true,
      placements: supported,
    );
  }

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => screens;
}

void main() {
  test('legacy indexes migrate once; reorder and reconnect retain identity and physical pixels', () async {
    final platform = DisplayPlatform();
    final events = <String>[];
    final displays = WallpaperDisplays(
      platform: platform,
      checkpointSettings: (data) async {
        expect(data.aliases, {'0': 'panel-a', '1': 'panel-b'});
        events.add('checkpoint');
      },
      migrateIdentities: (_) async => events.add('processor'),
      invalidateUndo: () {},
    );
    addTearDown(displays.dispose);
    displays.restore(
      WallpaperDisplayData(
        targetIndex: 2,
        indexBindings: {1: 'image-a', 2: 'image-b'},
        indexFits: {2: WallpaperFit.contain},
      ),
    );
    await displays.probe();
    expect(events, ['checkpoint', 'processor']);
    expect(displays.view.targetId, 'panel-b');
    expect(displays.data.stableBindings, {
      'panel-a': 'image-a',
      'panel-b': 'image-b',
    });
    expect(displays.view.displays.first.width, 3840);
    expect(displays.view.displays.first.scale, 2);
    platform.screens = [b, a];
    await displays.probe();
    expect(displays.view.targetIndex, 1);
    expect(displays.fitForIndex(1), WallpaperFit.contain);
    platform.screens = [a];
    await displays.probe();
    expect(displays.view.targetId, 'panel-a');
    expect(displays.view.rememberedTargetId, 'panel-b');
    expect(displays.data.stableBindings['panel-b'], 'image-b');
    platform.screens = [b, a];
    await displays.probe();
    expect(displays.view.targetId, 'panel-b');
    expect(events.where((e) => e == 'checkpoint'), hasLength(1));
  });

  test(
    'saved stable data never reinterprets old indexes on a later boot',
    () async {
      final platform = DisplayPlatform()..screens = [b, a];
      final displays = WallpaperDisplays(
        platform: platform,
        checkpointSettings: (_) async {},
        migrateIdentities: (_) async {},
        invalidateUndo: () {},
      );
      addTearDown(displays.dispose);
      displays.restore(
        WallpaperDisplayData(
          targetIndex: 1,
          targetId: 'panel-a',
          indexBindings: {1: 'wrong-a', 2: 'wrong-b'},
          stableBindings: {'panel-a': 'correct-a', 'offline': 'keep'},
        ),
      );
      await displays.probe();
      expect(displays.view.targetIndex, 2);
      expect(displays.data.stableBindings, {
        'panel-a': 'correct-a',
        'offline': 'keep',
      });
      expect(displays.data.indexBindings, {2: 'correct-a'});
    },
  );

  test('saved ordinals survive unavailable enumeration without remapping stable identities', () async {
    final platform = DisplayPlatform()..screens = [];
    final displays = WallpaperDisplays(
      platform: platform,
      checkpointSettings: (_) async {},
      migrateIdentities: (_) async {},
      invalidateUndo: () {},
    );
    addTearDown(displays.dispose);
    displays.restore(
      WallpaperDisplayData(
        indexBindings: {1: 'saved-a', 2: 'stale-b'},
        stableBindings: {'panel-a': 'stable-a'},
        indexFits: {1: WallpaperFit.center, 2: WallpaperFit.contain},
        stableFits: {'panel-a': WallpaperFit.center},
      ),
    );
    expect(displays.data.indexBindings, {1: 'saved-a', 2: 'stale-b'});
    await displays.probe();
    expect(displays.data.indexBindings, {1: 'saved-a', 2: 'stale-b'});
    expect(displays.data.indexFits[2], WallpaperFit.contain);
    expect(displays.data.stableBindings, {'panel-a': 'stable-a'});

    // A valid enumeration replaces the ordinal snapshot using stable IDs only.
    platform.screens = [b, a];
    await displays.probe();
    expect(displays.data.indexBindings, {2: 'stable-a'});
    expect(displays.fitForIndex(1), WallpaperFit.cover);
    displays.rememberWallpaper('panel-b', 'new-b');
    platform.screens = [];
    await displays.probe();
    expect(displays.data.indexBindings, {1: 'new-b', 2: 'stable-a'});
    expect(displays.data.indexFits[2], WallpaperFit.center);
    platform.screens = [a, b];
    await displays.probe();
    expect(displays.data.indexBindings, {1: 'stable-a', 2: 'new-b'});
    expect(displays.data.stableBindings, {
      'panel-a': 'stable-a',
      'panel-b': 'new-b',
    });
  });

  test('empty first probe leaves legacy ordinals available for one later migration', () async {
    final platform = DisplayPlatform()..screens = [];
    final displays = WallpaperDisplays(
      platform: platform,
      checkpointSettings: (_) async {},
      migrateIdentities: (_) async {},
      invalidateUndo: () {},
    );
    addTearDown(displays.dispose);
    displays.restore(WallpaperDisplayData(indexBindings: {1: 'legacy'}));
    await displays.probe();
    expect(displays.data.indexBindings, {1: 'legacy'});
    expect(displays.data.legacyMigrated, false);
    platform.screens = [a, b];
    await displays.probe();
    expect(displays.data.stableBindings, {'panel-a': 'legacy'});
    platform.screens = [b];
    await displays.probe();
    expect(displays.data.indexBindings, isEmpty);
    platform.screens = [];
    await displays.probe();
    expect(displays.data.indexBindings, isEmpty);
    expect(displays.data.stableBindings, {'panel-a': 'legacy'});
  });

  test('alias save barrier failure cannot migrate downstream; retry replays committed aliases', () async {
    final platform = DisplayPlatform();
    var failSave = true, failProcessor = false;
    var migrated = 0;
    final displays = WallpaperDisplays(
      platform: platform,
      checkpointSettings: (_) async {
        if (failSave) throw StateError('disk full');
      },
      migrateIdentities: (_) async {
        migrated++;
        if (failProcessor) throw StateError('processor');
      },
      invalidateUndo: () {},
    );
    addTearDown(displays.dispose);
    displays.restore(
      WallpaperDisplayData(targetId: '1', stableBindings: {'1': 'saved'}),
    );
    await expectLater(displays.probe(), throwsStateError);
    expect(displays.data.aliases, isEmpty);
    expect(migrated, 0);
    failSave = false;
    failProcessor = true;
    await expectLater(displays.probe(), throwsStateError);
    expect(displays.data.aliases, {'0': 'panel-a', '1': 'panel-b'});
    expect(displays.data.stableBindings, {'1': 'saved'});
    expect(displays.view.displays, isEmpty);
    failProcessor = false;
    await displays.probe();
    expect(displays.data.stableBindings, {'panel-b': 'saved'});
    expect(displays.view.targetId, 'panel-b');
    expect(displays.view.error, isNull);
  });

  test('temporary driver limitation preserves the stored fit and failed probe preserves ready snapshot', () async {
    final platform = DisplayPlatform();
    final displays = WallpaperDisplays(
      platform: platform,
      checkpointSettings: (_) async {},
      migrateIdentities: (_) async {},
      invalidateUndo: () {},
    );
    addTearDown(displays.dispose);
    displays.restore(
      WallpaperDisplayData(stableFits: {'panel-a': WallpaperFit.center}),
    );
    platform.supported = {WallpaperPlacement.fill};
    await displays.probe();
    expect(displays.fitForIndex(1), WallpaperFit.cover);
    expect(displays.data.stableFits['panel-a'], WallpaperFit.center);
    platform.failure = StateError('offline');
    await expectLater(displays.probe(), throwsStateError);
    await displays.pending;
    expect(displays.view.displays, [a, b]);
    expect(displays.view.error, contains('offline'));
    platform.failure = null;
    platform.supported = {WallpaperPlacement.fill, WallpaperPlacement.center};
    await displays.probe();
    expect(displays.fitForIndex(1), WallpaperFit.center);
  });

  test('partial undo, removal and library identity migration preserve unrelated screen bindings', () async {
    final displays = WallpaperDisplays(
      platform: DisplayPlatform(),
      checkpointSettings: (_) async {},
      migrateIdentities: (_) async {},
      invalidateUndo: () {},
    );
    addTearDown(displays.dispose);
    displays.restore(
      WallpaperDisplayData(
        stableBindings: {
          'panel-a': 'old',
          'panel-b': 'other',
          'offline': 'offline-image',
        },
      ),
    );
    await displays.probe();
    displays.rememberWallpaper('panel-a', 'new');
    displays.restoreBindings({'panel-a': 'old'}, targetId: 'panel-a');
    expect(displays.data.stableBindings, {
      'panel-a': 'old',
      'panel-b': 'other',
      'offline': 'offline-image',
    });
    displays.migrateAssets({'old': 'canonical'});
    displays.removeAssets({'other'});
    expect(displays.data.stableBindings, {
      'panel-a': 'canonical',
      'offline': 'offline-image',
    });
    expect(displays.displayForTarget('removed'), isNull);
  });

  test('coalesced probe drains before suspension and does not publish after maintenance begins', () async {
    final platform = DisplayPlatform()..gate = Completer<void>();
    final displays = WallpaperDisplays(
      platform: platform,
      checkpointSettings: (_) async {},
      migrateIdentities: (_) async {},
      invalidateUndo: () {},
    );
    addTearDown(displays.dispose);
    final first = displays.probe();
    final second = displays.probe();
    final drain = displays.suspend();
    platform.gate!.complete();
    await Future.wait([first, second, drain]);
    expect(platform.probes, 1);
    expect(displays.view.displays, isEmpty);
    displays.resume();
    await displays.probe();
    expect(displays.view.displays, [a, b]);
  });

  test(
    'ambiguous legacy aliases are rejected before any identity write',
    () async {
      final platform = DisplayPlatform()
        ..screens = [
          a,
          const DisplayDescriptor(
            id: 'other',
            name: 'other',
            width: 1,
            height: 1,
            scale: 1,
            isPrimary: false,
            legacyIds: ['0'],
          ),
        ];
      var checkpoints = 0;
      final displays = WallpaperDisplays(
        platform: platform,
        checkpointSettings: (_) async {
          checkpoints++;
        },
        migrateIdentities: (_) async {},
        invalidateUndo: () {},
      );
      addTearDown(displays.dispose);
      await expectLater(displays.probe(), throwsStateError);
      expect(checkpoints, 0);
      expect(displays.data.aliases, isEmpty);
    },
  );
}
