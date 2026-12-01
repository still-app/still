import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/main.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';

void main() {
  const window = MethodChannel('com.still.app/window');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          window,
          (call) async => call.method == 'claimDataRoot' ? true : null,
        );
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(window, null),
  );
  testWidgets('an acknowledged secondary launch never constructs services', (
    tester,
  ) async {
    var builds = 0;
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(window, (call) async {
          calls.add(call.method);
          return null;
        });
    await tester.pumpWidget(
      StillBootstrap(
        prepareRoot: (_) async {},
        openDataSession: (_) async =>
            const UnavailableCoreBridge('bootstrap fixture'),
        arguments: const [
          '--portable-root=/root',
          '--background',
          '/photo.jpg',
        ],
        resolvePaths: (_) async => PortablePaths.discover(root: '/root'),
        claimDataRoot: (root, arguments, {required background}) async {
          expect(root, endsWith('root'));
          expect(arguments, [File('/photo.jpg').absolute.path]);
          expect(background, isTrue);
          return false;
        },
        applicationBuilder: (_, _) {
          builds++;
          return const SizedBox();
        },
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(builds, 0);
    expect(calls, ['quit']);
  });
  testWidgets('business services wait for the root ownership acknowledgement', (
    tester,
  ) async {
    final ownership = Completer<bool>();
    var builds = 0;
    await tester.pumpWidget(
      StillBootstrap(
        prepareRoot: (_) async {},
        openDataSession: (_) async =>
            const UnavailableCoreBridge('bootstrap fixture'),
        arguments: const [],
        resolvePaths: (_) async => PortablePaths.discover(root: '/root'),
        claimDataRoot: (_, _, {required background}) => ownership.future,
        applicationBuilder: (_, _) {
          builds++;
          return const MaterialApp(home: Text('Owned app'));
        },
      ),
    );
    await tester.pump();
    expect(builds, 0);
    ownership.complete(true);
    await tester.pumpAndSettle();
    expect(builds, 1);
    expect(find.text('Owned app'), findsOneWidget);
  });
  testWidgets('an unacknowledged launch remains a visible retryable error', (
    tester,
  ) async {
    var builds = 0;
    await tester.pumpWidget(
      StillBootstrap(
        prepareRoot: (_) async {},
        openDataSession: (_) async =>
            const UnavailableCoreBridge('bootstrap fixture'),
        arguments: const [],
        resolvePaths: (_) async => PortablePaths.discover(root: '/root'),
        claimDataRoot: (root, arguments, {required background}) async =>
            throw PlatformException(
              code: 'instance_claim_failed',
              message: 'Owner is busy',
            ),
        applicationBuilder: (_, _) {
          builds++;
          return const SizedBox();
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(builds, 0);
    expect(find.textContaining('Owner is busy'), findsOneWidget);
    expect(find.byKey(const ValueKey('retry-data-bootstrap')), findsOneWidget);
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(window, (call) async {
          calls.add(call.method);
          return null;
        });
    await tester.tap(find.byKey(const ValueKey('quit-data-bootstrap')));
    await tester.pump();
    expect(calls, ['quit']);
  });
  testWidgets('services wait for storage and receive only image arguments', (
    tester,
  ) async {
    final completion = Completer<PortablePaths>();
    final seenRoots = <String?>[], imported = <List<String>>[];
    var builds = 0;
    await tester.pumpWidget(
      StillBootstrap(
        prepareRoot: (_) async {},
        openDataSession: (_) async =>
            const UnavailableCoreBridge('bootstrap fixture'),
        arguments: const [
          '--portable-root',
          '/selected/data.jpg',
          '--background',
          '/photo.png',
        ],
        resolvePaths: (root) {
          seenRoots.add(root);
          return completion.future;
        },
        applicationBuilder: (paths, arguments) {
          builds++;
          imported.add(arguments);
          return const MaterialApp(home: Text('Application ready'));
        },
      ),
    );
    await tester.pump();
    expect(builds, 0);
    expect(seenRoots, ['/selected/data.jpg']);
    completion.complete(PortablePaths.discover(root: '/selected/data.jpg'));
    await tester.pumpAndSettle();
    expect(builds, 1);
    expect(imported.single, [File('/photo.png').absolute.path]);
    expect(find.text('Application ready'), findsOneWidget);
  });

  testWidgets(
    'unwritable data shows recovery without constructing app services',
    (tester) async {
      var builds = 0;
      await tester.pumpWidget(
        StillBootstrap(
          prepareRoot: (_) async {},
          openDataSession: (_) async =>
              const UnavailableCoreBridge('bootstrap fixture'),
          arguments: const [],
          resolvePaths: (_) async => throw const PortableDirectoryException(
            '/readonly/StillData',
            'Read-only file system',
          ),
          applicationBuilder: (_, _) {
            builds++;
            return const SizedBox();
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(builds, 0);
      expect(find.text('Still could not open its data'), findsOneWidget);
      expect(find.textContaining('/readonly/StillData'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('retry-data-bootstrap')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a conflicting root choice is remembered before opening that root',
    (tester) async {
      const conflict = PortableDataRootConflictException(
        '/preferred',
        '/legacy',
      );
      final remembered = <String>[], resolutions = <String?>[];
      await tester.pumpWidget(
        StillBootstrap(
          prepareRoot: (_) async {},
          openDataSession: (_) async =>
              const UnavailableCoreBridge('bootstrap fixture'),
          arguments: const [],
          resolvePaths: (root) async {
            resolutions.add(root);
            if (root == null) throw conflict;
            return PortablePaths.discover(root: root);
          },
          rememberRoot: (root, alternatives) async {
            remembered.add(root);
            expect(alternatives, ['/preferred', '/legacy']);
          },
          applicationBuilder: (_, _) =>
              const MaterialApp(home: Text('Chosen application')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('/preferred'), findsOneWidget);
      expect(find.text('/legacy'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('choose-data-root-/legacy')),
      );
      await tester.tap(find.byKey(const ValueKey('choose-data-root-/legacy')));
      await tester.pumpAndSettle();
      expect(remembered, ['/legacy']);
      expect(resolutions, [null, '/legacy']);
      expect(find.text('Chosen application'), findsOneWidget);
    },
  );

  testWidgets('failed selection persistence offers explicit session-only use', (
    tester,
  ) async {
    var resolutions = 0;
    await tester.pumpWidget(
      StillBootstrap(
        prepareRoot: (_) async {},
        openDataSession: (_) async =>
            const UnavailableCoreBridge('bootstrap fixture'),
        arguments: const [],
        resolvePaths: (root) async {
          resolutions++;
          if (root == null)
            throw const PortableDataRootConflictException(
              '/preferred',
              '/legacy',
            );
          return PortablePaths.discover(root: root);
        },
        rememberRoot: (_, _) async => throw const PortableDirectoryException(
          '/legacy',
          'permission denied',
        ),
        applicationBuilder: (_, _) =>
            const MaterialApp(home: Text('Session application')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('choose-data-root-/legacy')),
    );
    await tester.tap(find.byKey(const ValueKey('choose-data-root-/legacy')));
    await tester.pumpAndSettle();
    expect(resolutions, 1);
    expect(
      find.textContaining('This choice could not be remembered.'),
      findsOneWidget,
    );
    final useOnce = find.byKey(const ValueKey('use-data-root-this-session'));
    await tester.ensureVisible(useOnce);
    await tester.tap(useOnce);
    await tester.pumpAndSettle();
    expect(resolutions, 2);
    expect(find.text('Session application'), findsOneWidget);
  });
}
