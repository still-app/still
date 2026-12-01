import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';

void main() {
  test(
    'manual intent cancels running/queued automation and follows its cleanup',
    () async {
      final entered = Completer<void>(), release = Completer<void>();
      final events = <String>[];
      final queue = WallpaperExecutionQueue(onChanged: () {});
      final automatic = queue.run(WallpaperExecutionKind.automatic, (
        lease,
      ) async {
        events.add('automatic:start');
        entered.complete();
        try {
          await release.future;
          lease.checkpoint();
          events.add('automatic:apply');
        } finally {
          events.add('automatic:cleanup');
        }
      });
      await entered.future;
      final stale = queue.run(WallpaperExecutionKind.automatic, (_) async {
        events.add('stale');
      });
      final manual = queue.run(WallpaperExecutionKind.manualDesktop, (
        lease,
      ) async {
        events.add('manual:apply');
        lease.commit();
        events.add('manual:binding');
      });
      release.complete();
      await Future.wait([automatic, stale, manual]);
      expect(events, [
        'automatic:start',
        'automatic:cleanup',
        'manual:apply',
        'manual:binding',
      ]);
      expect(queue.running, isNull);
    },
  );

  test('a committed operation finishes persistence before undo and failures do not poison the queue', () async {
    final entered = Completer<void>(), release = Completer<void>();
    final events = <String>[];
    final queue = WallpaperExecutionQueue(onChanged: () {});
    final automatic = queue.run(WallpaperExecutionKind.automatic, (
      lease,
    ) async {
      lease.commit();
      entered.complete();
      await release.future;
      lease.checkpoint();
      events.add('persist');
    });
    await entered.future;
    final undo = queue.run(WallpaperExecutionKind.undoDesktop, (_) async {
      events.add('undo');
    });
    release.complete();
    await Future.wait([automatic, undo]);
    expect(events, ['persist', 'undo']);
    await expectLater(
      queue.run(WallpaperExecutionKind.manualDesktop, (_) async {
        throw StateError('failed');
      }),
      throwsStateError,
    );
    await queue.run(WallpaperExecutionKind.manualDesktop, (_) async {
      events.add('recovered');
    });
    expect(events.last, 'recovered');
  });

  test('maintenance drains accepted manual work, rejects new work and drops pending automatic plans', () async {
    final entered = Completer<void>(), release = Completer<void>();
    final events = <String>[];
    final queue = WallpaperExecutionQueue(onChanged: () {});
    final manual = queue.run(WallpaperExecutionKind.manualDesktop, (_) async {
      entered.complete();
      await release.future;
      events.add('manual');
    });
    await entered.future;
    final automatic = queue.run(WallpaperExecutionKind.automatic, (_) async {
      events.add('automatic');
    });
    queue.suspend();
    await queue.run(WallpaperExecutionKind.manualDesktop, (_) async {
      events.add('rejected');
    });
    release.complete();
    await Future.wait([manual, automatic, queue.idle]);
    expect(events, ['manual']);
    queue.resume();
    await queue.run(WallpaperExecutionKind.manualDesktop, (_) async {
      events.add('resumed');
    });
    queue.dispose();
    await queue.run(WallpaperExecutionKind.manualDesktop, (_) async {
      events.add('disposed');
    });
    expect(events, ['manual', 'resumed']);
  });
}
