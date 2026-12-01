import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/window_control.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.still.app/window');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  bool? acknowledged;

  test('native quit acknowledgement waits for the data session and reports failure', () async {
    const codec = StandardMethodCodec();
    final drained = Completer<void>();
    WindowControl.setSystemEventHandlers(
      onSystemWake: () async {},
      onDisplaysChanged: () {},
      onExternalCommand: (_) async {},
      onPrepareToQuit: () => drained.future,
    );
    final reply = Completer<ByteData?>();
    ServicesBinding.instance.channelBuffers.push(
      channel.name,
      codec.encodeMethodCall(const MethodCall('prepareToQuit')),
      reply.complete,
    );
    await Future<void>.delayed(Duration.zero);
    expect(reply.isCompleted, false);
    drained.completeError(StateError('Cannot save'));
    final data = await reply.future;
    expect(
      () => codec.decodeEnvelope(data!),
      throwsA(isA<PlatformException>()),
    );
  });

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    calls.clear();
    acknowledged = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'claimDataRoot' ? acknowledged : null;
    });
  });
  tearDown(() {
    WindowControl.clearSystemEventHandlers();
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'claim separates resolved root, literal content and background intent',
    () async {
      expect(
        await WindowControl.claimDataRoot('/chosen root', [
          '--background',
          'photo.jpg',
        ], background: false),
        isTrue,
      );
      expect(calls.single.method, 'claimDataRoot');
      expect(calls.single.arguments, {
        'dataRoot': '/chosen root',
        'arguments': ['--background', 'photo.jpg'],
        'background': false,
      });
    },
  );

  test('only an explicit acknowledgement allows secondary shutdown', () async {
    acknowledged = false;
    expect(
      await WindowControl.claimDataRoot('/root', [], background: true),
      isFalse,
    );
    acknowledged = null;
    await expectLater(
      WindowControl.claimDataRoot('/root', [], background: true),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'instance_claim_failed',
        ),
      ),
    );
  });

  test('Linux uses the same claim and readiness protocol', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(
      await WindowControl.claimDataRoot('/root', [], background: true),
      isTrue,
    );
    await WindowControl.applicationReady();
    expect(calls.map((call) => call.method), [
      'claimDataRoot',
      'applicationReady',
    ]);
  });

  test(
    'maintenance awaits native drain and never implicitly reopens',
    () async {
      final drained = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'setDataMaintenance' && call.arguments == true)
          await drained.future;
        return null;
      });
      var complete = false;
      final barrier = WindowControl.setDataMaintenance(true)
          .then((_) => complete = true);
      await Future<void>.delayed(Duration.zero);
      expect(complete, isFalse);
      expect(calls.single.arguments, isTrue);
      drained.complete();
      await barrier;
      expect(calls.length, 1);
      await WindowControl.setDataMaintenance(false);
      expect(calls.last.arguments, isFalse);
    },
  );

  test('native barrier failure propagates without reopening', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      throw PlatformException(
        code: 'data_maintenance_failed',
        message: 'in flight',
      );
    });
    await expectLater(
      WindowControl.setDataMaintenance(true),
      throwsA(isA<PlatformException>()),
    );
    expect(calls.map((e) => e.arguments), [true]);
  });

  test('native external command reply waits for the import Future', () async {
    const codec = StandardMethodCodec();
    final imported = Completer<void>();
    WindowControl.setSystemEventHandlers(
      onSystemWake: () async {},
      onDisplaysChanged: () {},
      onExternalCommand: (args) async {
        expect(args, ['--', '/image.jpg']);
        await imported.future;
      },
    );
    final reply = Completer<ByteData?>();
    ServicesBinding.instance.channelBuffers.push(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('externalCommand', ['--', '/image.jpg']),
      ),
      reply.complete,
    );
    await Future<void>.delayed(Duration.zero);
    expect(reply.isCompleted, isFalse);
    imported.complete();
    expect(codec.decodeEnvelope((await reply.future)!), isNull);
  });

  test(
    'Mac readiness participates in the same native barrier protocol',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await WindowControl.applicationReady();
      await WindowControl.setDataMaintenance(true);
      expect(calls.map((e) => e.method), [
        'applicationReady',
        'setDataMaintenance',
      ]);
    },
  );
}
