import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_http.dart';
import 'package:still_desktop/features/wallpaper_sync/sync_primitives.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/download_policy.dart';
import 'package:still_desktop/services/plugin_updates.dart';
import 'package:still_desktop/services/sync/models.dart';

class _HangingPersistentCloudAuth implements AbortableWallpaperSyncCloudAuth {
  final HttpClient client = HttpClient();

  @override
  bool get signedIn => true;

  @override
  Uri? get cloudBaseUrl => null;

  @override
  String get deviceId => 'dev-1';

  @override
  List<SyncDevice> get devices => const [];

  @override
  void abortAll() => client.close(force: true);

  @override
  Future<CloudHttpResponse> authorizedRequest(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    List<int>? bodyBytes,
    Map<String, Object?>? jsonBody,
    Stream<List<int>>? bodyStream,
    Stream<List<int>> Function()? bodyStreamFactory,
    int? contentLength,
    IOSink? responseSink,
    int? maxResponseBytes,
    void Function(int transferred, int total)? onProgress,
    SyncCancelToken? cancelToken,
  }) => throw UnimplementedError();
}

void main() {
  test('executeAuthorizedCloudHttp and persistent client abort immediately on shutdown', () async {
    final arrived = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    unawaited(
      server.forEach((request) {
        if (!arrived.isCompleted) arrived.complete();
        // Hold open indefinitely to simulate a 25s long-poll.
      }),
    );

    final auth = _HangingPersistentCloudAuth();
    final future = executeAuthorizedCloudHttp(
      clientFactory: HttpClient.new,
      persistentClient: auth.client,
      baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
      bearerToken: 'token',
      method: 'GET',
      path: '/v1/wallpaper-sync/events',
    );

    await arrived.future;
    final sw = Stopwatch()..start();
    auth.abortAll();

    await expectLater(future, throwsA(anything));
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test(
    'downloadChannelFile active client aborts immediately when closed',
    () async {
      final accepted = Completer<Socket>();
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(proxy.close);
      unawaited(
        proxy.forEach((socket) {
          if (!accepted.isCompleted) accepted.complete(socket);
          // Hold CONNECT handshake open without replying.
        }),
      );

      final activeClients = <HttpClient>{};
      final future = downloadChannelFile(
        Uri.parse('https://example.invalid/catalog.json'),
        1024 * 1024,
        proxyUrl: 'http://127.0.0.1:${proxy.port}',
        activeClients: activeClients,
      );

      final serverSideSocket = await accepted.future;
      addTearDown(serverSideSocket.destroy);
      expect(activeClients, hasLength(1));

      final sw = Stopwatch()..start();
      for (final client in activeClients.toList()) {
        client.close(force: true);
      }

      await expectLater(future, throwsA(anything));
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(500));
      expect(activeClients, isEmpty);
    },
  );

  test('PluginUpdates with DownloadPolicy uses tracked HttpClient and aborts immediately on abortNetwork()', () async {
    final arrived = Completer<void>();
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(proxy.close);
    final sockets = <Socket>[];
    unawaited(
      proxy.forEach((socket) {
        sockets.add(socket);
        if (!arrived.isCompleted) arrived.complete();
      }),
    );
    addTearDown(() async {
      for (final s in sockets) {
        s.destroy();
      }
    });

    final dir = Directory.systemTemp.createTempSync('still-plugin-abort-');
    addTearDown(() => dir.deleteSync(recursive: true));

    final bridge = _PluginAbortBridge('http://127.0.0.1:${proxy.port}');
    final updates = PluginUpdates(
      bridge,
      PortablePaths.discover(root: dir.path),
      assets: _EmptyAssetBundle(),
      downloadPolicy: DownloadPolicy(),
    );
    addTearDown(updates.dispose);

    await updates.configure(
      channels: const ['https://example.invalid/catalog.json'],
    );
    final browseFuture = updates.browse();

    await arrived.future;
    final sw = Stopwatch()..start();
    updates.abortNetwork();

    await browseFuture;
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(500));
  });
}

class _PluginAbortBridge implements CoreBridge {
  _PluginAbortBridge(this.proxyUrl);
  final String proxyUrl;

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'sources' && arguments['command'] == 'get_proxy') {
      return {'url': proxyUrl};
    }
    return null;
  }
}

class _EmptyAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      throw FlutterError('No bundled asset $key');
}
