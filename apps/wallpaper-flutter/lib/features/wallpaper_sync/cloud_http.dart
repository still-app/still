import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../services/sync/models.dart';
import 'models.dart';

class CloudHttpResponse {
  const CloudHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyBytes,
  });

  final int statusCode;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  String get bodyText => utf8.decode(bodyBytes);
}

/// Abstract cloud auth bridge implemented on PortableOidcSyncService.
abstract interface class WallpaperSyncCloudAuth {
  bool get signedIn;
  Uri? get cloudBaseUrl;
  String get deviceId;
  List<SyncDevice> get devices;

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
  });
}

/// Optional shutdown/suspend hook for [WallpaperSyncCloudAuth] implementations
/// that pool a persistent [HttpClient] across requests (including long-polls).
abstract interface class AbortableWallpaperSyncCloudAuth
    implements WallpaperSyncCloudAuth {
  void abortAll();
}

/// Optional identity contract for account-backed transports. The scope is an
/// opaque hash, never a bearer token, email address, or raw account identifier.
abstract interface class WallpaperSyncAccountScope {
  String get wallpaperSyncAccountScope;
}

/// Optional server/account capabilities exposed by account-backed transports so
/// hosted metadata-only servers skip image blob uploads and unpaid accounts
/// pause background event polling cleanly.
abstract interface class WallpaperSyncCloudCapabilities {
  bool get cloudBlobRelaySupported;
  bool get cloudSyncEntitled;
  String get cloudBlobRelayMode;
  int? get cloudBlobTtlHours;
}

class CloudTransportException implements Exception {
  const CloudTransportException(
    this.code, {
    this.statusCode,
    this.serverCode,
    this.message,
  });

  final String code;
  final int? statusCode;
  final String? serverCode;
  final String? message;

  @override
  String toString() {
    final details = <String>[
      if (serverCode != null && serverCode!.isNotEmpty && serverCode != code)
        serverCode!,
      if (statusCode != null) 'HTTP $statusCode',
    ];
    final prefix = details.isEmpty ? code : '$code (${details.join(', ')})';
    return message == null
        ? 'CloudTransportException($prefix)'
        : '$prefix: $message';
  }
}

/// Reusable streaming HTTP executor for [WallpaperSyncCloudAuth] implementations.
Future<CloudHttpResponse> executeAuthorizedCloudHttp({
  required HttpClient Function() clientFactory,
  HttpClient? persistentClient,
  required Uri baseUrl,
  required String bearerToken,
  required String method,
  required String path,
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
}) async {
  cancelToken?.throwIfCancelled();
  final uri = baseUrl.replace(
    path: '${baseUrl.path.replaceFirst(RegExp(r'/$'), '')}$path',
    queryParameters: query,
  );
  final ownsClient = persistentClient == null;
  final client = persistentClient ?? clientFactory();
  if (ownsClient) {
    client.connectionTimeout = const Duration(seconds: 15);
    client.idleTimeout = const Duration(seconds: 40);
  }
  HttpClientRequest? activeRequest;
  final removeCancelListener = cancelToken?.onCancel(() {
    activeRequest?.abort();
    if (ownsClient) client.close(force: true);
  });
  try {
    cancelToken?.throwIfCancelled();
    final request = await client.openUrl(method, uri);
    activeRequest = request;
    // Prevent asynchronous socket write errors (e.g. peer closing early on 413)
    // from escaping as unhandled zone exceptions; close() surfaces failures.
    request.done.ignore();
    if (cancelToken?.isCancelled == true) {
      request.abort();
      cancelToken!.throwIfCancelled();
    }
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
    headers?.forEach(request.headers.set);
    final payloadBytes = jsonBody != null
        ? utf8.encode(jsonEncode(jsonBody))
        : bodyBytes;
    if (jsonBody != null) request.headers.contentType = ContentType.json;
    final effectiveStream = bodyStream ?? bodyStreamFactory?.call();
    if (payloadBytes != null) {
      request.contentLength = payloadBytes.length;
      request.add(payloadBytes);
      onProgress?.call(payloadBytes.length, payloadBytes.length);
    } else if (effectiveStream != null) {
      final total = contentLength ?? 0;
      if (contentLength != null) request.contentLength = contentLength;
      var sent = 0;
      await for (final chunk in effectiveStream) {
        cancelToken?.throwIfCancelled();
        request.add(chunk);
        sent += chunk.length;
        onProgress?.call(sent, total);
      }
    }
    if (cancelToken?.isCancelled == true) {
      request.abort();
      cancelToken!.throwIfCancelled();
    }
    final response = await request.close();
    final responseHeaders = <String, String>{};
    response.headers.forEach((k, v) {
      if (v.isNotEmpty) responseHeaders[k.toLowerCase()] = v.first;
    });
    final cap = maxResponseBytes ?? (2 * 1024 * 1024);
    final total = response.contentLength > 0 ? response.contentLength : 0;
    if (responseSink != null && response.statusCode == HttpStatus.ok) {
      var received = 0;
      await for (final chunk in response) {
        cancelToken?.throwIfCancelled();
        received += chunk.length;
        if (received > cap) {
          throw const CloudTransportException('response_too_large');
        }
        responseSink.add(chunk);
        onProgress?.call(received, total);
      }
      return CloudHttpResponse(
        statusCode: response.statusCode,
        headers: responseHeaders,
        bodyBytes: const [],
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      cancelToken?.throwIfCancelled();
      if (builder.length + chunk.length > cap) {
        throw const CloudTransportException('response_too_large');
      }
      builder.add(chunk);
    }
    return CloudHttpResponse(
      statusCode: response.statusCode,
      headers: responseHeaders,
      bodyBytes: builder.takeBytes(),
    );
  } finally {
    removeCancelListener?.call();
    if (ownsClient) client.close(force: false);
  }
}
