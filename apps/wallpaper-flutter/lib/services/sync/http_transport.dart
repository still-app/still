import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../platform/portable_paths.dart';
import 'models.dart';
import 'portable_store.dart';

/// Bounded JSON/form HTTP transport for Still Cloud and OIDC endpoints,
/// including retry-once bearer authentication and streaming atomic export.
class SyncHttpTransport {
  SyncHttpTransport({
    required HttpClient Function() httpClientFactory,
    required DateTime Function() clock,
  }) : _httpClientFactory = httpClientFactory,
       _clock = clock;

  static const _maximumResponseBytes = 2 * 1024 * 1024;

  final HttpClient Function() _httpClientFactory;
  final DateTime Function() _clock;
  HttpClient? _sharedClient;
  Duration _serverClockOffset = Duration.zero;
  Duration get serverClockOffset => _serverClockOffset;

  bool get _usesDefaultHttpClient =>
      identical(_httpClientFactory, HttpClient.new);

  HttpClient _acquireClient() {
    if (!_usesDefaultHttpClient) {
      final client = _httpClientFactory();
      client.connectionTimeout = const Duration(seconds: 8);
      return client;
    }
    return _sharedClient ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 45)
      ..maxConnectionsPerHost = 4;
  }

  void close({bool force = false}) {
    _sharedClient?.close(force: force);
    _sharedClient = null;
  }

  void _recordServerClock(HttpClientResponse response) {
    final raw = response.headers.value(HttpHeaders.dateHeader);
    if (raw == null || raw.isEmpty) return;
    try {
      final serverUtc = HttpDate.parse(raw).toUtc();
      _serverClockOffset = serverUtc.difference(_clock().toUtc());
    } on Object {
      // Ignore malformed Date headers.
    }
  }

  Uri cloudUri(SyncEndpointConfiguration configuration, String path) {
    final base = configuration.cloudBaseUrl;
    return base.replace(
      path: '${base.path.replaceFirst(RegExp(r'/$'), '')}$path',
    );
  }

  Future<SyncAccountSession> fetchAccountSession(
    SyncEndpointConfiguration configuration, {
    required String bearerToken,
  }) async {
    final account = requiredSyncMap(
      await requestJson(
        'GET',
        cloudUri(configuration, '/v1/account'),
        bearerToken: bearerToken,
      ),
      fieldName: 'account response',
    );
    final entitlement = requiredSyncMap(
      await requestJson(
        'GET',
        cloudUri(configuration, '/v1/entitlement'),
        bearerToken: bearerToken,
      ),
      fieldName: 'entitlement response',
    );
    return parseAccountSession(account, entitlement);
  }

  SyncAccountSession parseAccountSession(
    Map<String, Object?> account,
    Map<String, Object?> entitlement,
  ) {
    final id = requiredSyncString(account, 'id');
    final email = account['email'] as String?;
    final plan = entitlement['plan'] as String?;
    return SyncAccountSession(
      accountId: id,
      displayName: email?.isNotEmpty == true ? email! : id,
      planName: plan,
    );
  }

  Future<void> registerDevice(
    SyncEndpointConfiguration configuration, {
    required String bearerToken,
    required String deviceId,
    required String clientVersion,
    Map<String, Object?>? p2pMetadata,
    bool reactivate = false,
  }) async {
    await requestJson(
      'PUT',
      cloudUri(configuration, '/v1/devices/${Uri.encodeComponent(deviceId)}'),
      bearerToken: bearerToken,
      body: {
        'name': _deviceName(),
        'platform': Platform.operatingSystem,
        'clientVersion': clientVersion,
        if (p2pMetadata != null) 'p2pMetadata': p2pMetadata,
        if (reactivate) 'reactivate': true,
      },
    );
  }

  String deviceName() => _deviceName();

  String _deviceName() {
    try {
      final value = Platform.localHostname.trim();
      if (value.isNotEmpty) return value.substring(0, min(128, value.length));
    } on Object {
      // Fall through to a deterministic platform label.
    }
    return 'Still ${Platform.operatingSystem}';
  }

  Future<Map<String, Object?>> authorizedJson(
    String method,
    Uri uri, {
    required Future<StoredSyncSession> Function() resolveSession,
    required Future<StoredSyncSession> Function(StoredSyncSession)
    refreshSession,
    Map<String, Object?>? body,
    Duration timeout = const Duration(seconds: 15),
    void Function(void Function())? registerAbort,
  }) async {
    final value = await authorizedJsonValue(
      method,
      uri,
      resolveSession: resolveSession,
      refreshSession: refreshSession,
      body: body,
      timeout: timeout,
      registerAbort: registerAbort,
    );
    if (value is! Map<String, Object?>) {
      throw const SyncServiceException('invalid_server_response');
    }
    return value;
  }

  Future<Object?> authorizedJsonValue(
    String method,
    Uri uri, {
    required Future<StoredSyncSession> Function() resolveSession,
    required Future<StoredSyncSession> Function(StoredSyncSession)
    refreshSession,
    Map<String, Object?>? body,
    bool allowEmpty = false,
    Duration timeout = const Duration(seconds: 15),
    void Function(void Function())? registerAbort,
  }) async {
    final session = await resolveSession();
    try {
      return await requestJson(
        method,
        uri,
        bearerToken: session.accessToken,
        body: body,
        allowEmpty: allowEmpty,
        timeout: timeout,
        registerAbort: registerAbort,
      );
    } on SyncServiceException catch (error) {
      if (!error.reauthorizationRequired || session.refreshToken == null) {
        rethrow;
      }
      final refreshed = await refreshSession(session);
      return requestJson(
        method,
        uri,
        bearerToken: refreshed.accessToken,
        body: body,
        allowEmpty: allowEmpty,
        timeout: timeout,
        registerAbort: registerAbort,
      );
    }
  }

  Future<SyncAccountExportInfo> exportAccountData({
    required SyncEndpointConfiguration configuration,
    required PortablePaths paths,
    required Future<StoredSyncSession> Function() resolveSession,
    required Future<StoredSyncSession> Function(StoredSyncSession)
    refreshSession,
  }) async {
    await paths.ensureLayout();
    final createdAt = _clock().toUtc();
    final stamp = createdAt
        .toIso8601String()
        .replaceAll(RegExp(r'[-:]'), '')
        .replaceAll('.', '-');
    final target = File(
      '${paths.exports}${Platform.pathSeparator}'
      'still-cloud-account-$stamp.json',
    );
    final temporary = File('${target.path}.tmp');
    if (await temporary.exists()) await temporary.delete();
    final output = temporary.openWrite();
    var outputClosed = false;
    var cursor = 0;
    var throughCursor = 0;
    var changeCount = 0;
    var wroteChange = false;
    try {
      var firstPage = true;
      while (true) {
        final uri = cloudUri(configuration, '/v1/account/export').replace(
          queryParameters: {
            'cursor': '$cursor',
            'limit': '20',
            if (!firstPage) 'throughCursor': '$throughCursor',
          },
        );
        final page = await authorizedJson(
          'GET',
          uri,
          resolveSession: resolveSession,
          refreshSession: refreshSession,
        );
        if (page['format'] != 'still-cloud-account-export-page' ||
            page['version'] != 1) {
          throw const SyncServiceException('invalid_server_response');
        }
        final pageThrough = requiredSyncInt(page, 'throughCursor');
        if (firstPage) {
          throughCursor = pageThrough;
          output.write(
            jsonEncode({
              'format': 'still-cloud-account-export',
              'version': 1,
              'createdAt': createdAt.toIso8601String(),
              'serviceSnapshotAt': requiredSyncString(page, 'exportedAt'),
              'throughCursor': throughCursor,
              'account': requiredSyncMap(page['account'], fieldName: 'account'),
              'entitlement': page['entitlement'],
              'devices': requiredSyncList(page, 'devices'),
            }).replaceFirst(RegExp(r'}$'), ',"changes":['),
          );
        } else if (pageThrough != throughCursor) {
          throw const SyncServiceException('invalid_server_response');
        }

        for (final value in requiredSyncList(page, 'changes')) {
          final change = requiredSyncMap(value, fieldName: 'export change');
          RemoteSyncChange.fromJson(change);
          if (wroteChange) output.write(',');
          output.write(jsonEncode(change));
          wroteChange = true;
          changeCount++;
        }
        final nextCursor = requiredSyncInt(page, 'cursor');
        final hasMore = page['hasMore'] == true;
        if (!hasMore) break;
        if (nextCursor <= cursor || nextCursor > throughCursor) {
          throw const SyncServiceException('invalid_server_response');
        }
        cursor = nextCursor;
        firstPage = false;
      }
      output.write(']}\n');
      await output.flush();
      await output.close();
      outputClosed = true;
      await temporary.rename(target.path);
      return SyncAccountExportInfo(
        path: target.path,
        createdAt: createdAt,
        bytes: await target.length(),
        changeCount: changeCount,
      );
    } on Object {
      if (!outputClosed) await output.close();
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    }
  }

  Future<Map<String, Object?>> requestForm(
    Uri uri,
    Map<String, String> fields,
  ) async {
    final shared = _usesDefaultHttpClient;
    final client = _acquireClient();
    HttpClientRequest? activeRequest;
    try {
      final request = await client.postUrl(uri);
      activeRequest = request;
      request.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
        charset: 'utf-8',
      );
      request.write(Uri(queryParameters: fields).query);
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      return requiredSyncMap(
        await _decodeJsonResponse(response),
        fieldName: 'token response',
      );
    } on TimeoutException {
      activeRequest?.abort();
      rethrow;
    } finally {
      if (!shared) client.close(force: true);
    }
  }

  Future<Object?> requestJson(
    String method,
    Uri uri, {
    String? bearerToken,
    Map<String, Object?>? body,
    bool allowEmpty = false,
    Duration timeout = const Duration(seconds: 15),
    void Function(void Function())? registerAbort,
  }) async {
    final shared = _usesDefaultHttpClient;
    final client = _acquireClient();
    HttpClientRequest? activeRequest;
    var aborted = false;
    registerAbort?.call(() {
      aborted = true;
      activeRequest?.abort();
      if (!shared) client.close(force: true);
    });
    try {
      final request = await client.openUrl(method, uri);
      activeRequest = request;
      if (aborted) {
        request.abort();
        throw const SyncServiceException('request_aborted');
      }
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (bearerToken != null) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $bearerToken',
        );
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(timeout);
      _recordServerClock(response);
      if (allowEmpty && response.statusCode == HttpStatus.noContent) {
        await response.drain<void>();
        return null;
      }
      return await _decodeJsonResponse(response);
    } on TimeoutException {
      activeRequest?.abort();
      rethrow;
    } finally {
      if (!shared) client.close(force: true);
    }
  }

  Future<Object?> _decodeJsonResponse(HttpClientResponse response) async {
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
      if (bytes.length > _maximumResponseBytes) {
        throw const SyncServiceException('response_too_large');
      }
    }
    Object? decoded;
    if (bytes.isNotEmpty) {
      try {
        decoded = jsonDecode(utf8.decode(bytes));
      } on Object {
        throw SyncServiceException(
          'invalid_server_response',
          statusCode: response.statusCode,
        );
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final root = decoded is Map ? decoded['error'] : null;
      final Map<Object?, Object?> error = root is Map ? root : const {};
      // OAuth token endpoints use a string `error` and `error_description`.
      // Cloud APIs use a nested {code, message} object. Preserve both forms so
      // a revoked refresh grant is distinguished from a temporary outage.
      final oauthError = root is String && root.isNotEmpty;
      final code = oauthError
          ? root
          : error['code'] as String? ?? 'http_${response.statusCode}';
      final message = oauthError
          ? (decoded as Map)['error_description'] as String?
          : error['message'] as String?;
      throw SyncServiceException(
        code,
        statusCode: response.statusCode,
        message: message,
        reauthorizationRequired:
            response.statusCode == HttpStatus.unauthorized ||
            code == 'invalid_grant',
      );
    }
    return decoded;
  }
}
