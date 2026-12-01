import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/byos_storage.dart';

void main() {
  test('BYOS WebDAV client creates directories, uploads, checks HEAD, and downloads', () async {
    final stored = <String, List<int>>{};
    final mkcols = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((request) async {
      final auth = request.headers.value(HttpHeaders.authorizationHeader);
      final expectedAuth = 'Basic ${base64Encode(utf8.encode('alice:s3cr3t'))}';
      if (auth != expectedAuth) {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
        return;
      }
      final path = request.uri.path;
      switch (request.method) {
        case 'OPTIONS':
          request.response.statusCode = HttpStatus.ok;
        case 'MKCOL':
          mkcols.add(path);
          request.response.statusCode = HttpStatus.created;
        case 'HEAD':
          request.response.statusCode = stored.containsKey(path)
              ? HttpStatus.ok
              : HttpStatus.notFound;
        case 'PUT':
          final bytes = <int>[];
          await for (final chunk in request) {
            bytes.addAll(chunk);
          }
          stored[path] = bytes;
          request.response.statusCode = HttpStatus.created;
        case 'GET':
          final bytes = stored[path];
          if (bytes == null) {
            request.response.statusCode = HttpStatus.notFound;
          } else {
            request.response.statusCode = HttpStatus.ok;
            request.response.contentLength = bytes.length;
            request.response.add(bytes);
          }
        default:
          request.response.statusCode = HttpStatus.methodNotAllowed;
      }
      await request.response.close();
    });

    final dir = await Directory.systemTemp.createTemp('still-byos-webdav-');
    addTearDown(() => dir.delete(recursive: true));
    final payload = utf8.encode('webdav-wallpaper-bytes-12345');
    final hash = sha256.convert(payload).toString();
    final src = File('${dir.path}/src.bin')..writeAsBytesSync(payload);
    final dst = File('${dir.path}/dst.bin');

    final client = ByosBlobStorageClient(
      config: ByosStorageConfig(
        kind: ByosStorageKind.webdav,
        endpointUrl: 'http://127.0.0.1:${server.port}/dav',
        username: 'alice',
        secret: 's3cr3t',
        prefix: 'still-blobs',
        allowInsecurePrivateNetwork: true,
      ),
    );
    addTearDown(() => client.close(force: true));

    await client.testConnection();
    expect(await client.blobExists(hash), isFalse);
    await client.uploadBlob(
      sha256: hash,
      file: src,
      contentType: 'application/octet-stream',
    );
    expect(mkcols, contains('/dav/still-blobs/'));
    expect(mkcols, contains('/dav/still-blobs/${hash.substring(0, 2)}/'));
    expect(await client.blobExists(hash), isTrue);

    final sink = dst.openWrite();
    await client.downloadBlob(sha256: hash, sink: sink);
    await sink.close();
    expect(await dst.readAsBytes(), payload);
  });

  test(
    'BYOS S3/R2 client signs requests with AWS SigV4 and round-trips blobs',
    () async {
      final stored = <String, List<int>>{};
      final authHeaders = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        final auth =
            request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        authHeaders.add(auth);
        expect(auth, startsWith('AWS4-HMAC-SHA256 Credential=AKIA_TEST/'));
        expect(request.headers.value('x-amz-date'), isNotNull);
        expect(request.headers.value('x-amz-content-sha256'), isNotNull);
        final path = request.uri.path;
        switch (request.method) {
          case 'HEAD':
            if (path == '/my-wallpapers') {
              request.response.statusCode = HttpStatus.ok;
            } else {
              request.response.statusCode = stored.containsKey(path)
                  ? HttpStatus.ok
                  : HttpStatus.notFound;
            }
          case 'PUT':
            final bytes = <int>[];
            await for (final chunk in request) {
              bytes.addAll(chunk);
            }
            stored[path] = bytes;
            request.response.statusCode = HttpStatus.ok;
          case 'GET':
            final bytes = stored[path];
            if (bytes == null) {
              request.response.statusCode = HttpStatus.notFound;
            } else {
              request.response.statusCode = HttpStatus.ok;
              request.response.contentLength = bytes.length;
              request.response.add(bytes);
            }
          default:
            request.response.statusCode = HttpStatus.methodNotAllowed;
        }
        await request.response.close();
      });

      final dir = await Directory.systemTemp.createTemp('still-byos-s3-');
      addTearDown(() => dir.delete(recursive: true));
      final payload = utf8.encode('s3-wallpaper-bytes-67890');
      final hash = sha256.convert(payload).toString();
      final src = File('${dir.path}/src.bin')..writeAsBytesSync(payload);
      final dst = File('${dir.path}/dst.bin');

      final client = ByosBlobStorageClient(
        config: ByosStorageConfig(
          kind: ByosStorageKind.s3,
          endpointUrl: 'http://127.0.0.1:${server.port}',
          username: 'AKIA_TEST',
          secret: 'SECRET_TEST',
          bucket: 'my-wallpapers',
          region: 'auto',
          prefix: 'still',
          allowInsecurePrivateNetwork: true,
        ),
      );
      addTearDown(() => client.close(force: true));

      await client.testConnection();
      expect(await client.blobExists(hash), isFalse);
      await client.uploadBlob(
        sha256: hash,
        file: src,
        contentType: 'application/octet-stream',
      );
      expect(await client.blobExists(hash), isTrue);

      final sink = dst.openWrite();
      await client.downloadBlob(sha256: hash, sink: sink);
      await sink.close();
      expect(await dst.readAsBytes(), payload);
      expect(authHeaders.length, 5);
    },
  );

  test('BYOS rejects public HTTP endpoints unless HTTPS is used', () {
    const publicHttp = ByosStorageConfig(
      kind: ByosStorageKind.webdav,
      endpointUrl: 'http://dav.example.com/still',
      allowInsecurePrivateNetwork: true,
    );
    expect(publicHttp.isValid, isFalse);

    const publicHttps = ByosStorageConfig(
      kind: ByosStorageKind.webdav,
      endpointUrl: 'https://dav.example.com/still',
    );
    expect(publicHttps.isValid, isTrue);
  });
}
