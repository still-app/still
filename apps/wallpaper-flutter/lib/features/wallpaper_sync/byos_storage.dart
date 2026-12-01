import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../platform/portable_paths.dart';
import '../../platform/private_storage.dart';
import 'models.dart';

enum ByosStorageKind {
  none('none'),
  webdav('webdav'),
  s3('s3');

  const ByosStorageKind(this.wireName);
  final String wireName;

  static ByosStorageKind fromWire(String? value) => switch (value) {
    'webdav' => ByosStorageKind.webdav,
    's3' => ByosStorageKind.s3,
    _ => ByosStorageKind.none,
  };
}

@immutable
class ByosStorageConfig {
  const ByosStorageConfig({
    this.kind = ByosStorageKind.none,
    this.endpointUrl = '',
    this.username = '',
    this.secret = '',
    this.bucket = '',
    this.region = 'auto',
    this.prefix = 'still-blobs',
    this.e2eePassphrase = '',
    this.allowInsecurePrivateNetwork = false,
  });

  factory ByosStorageConfig.fromJson(Map<String, Object?> json) =>
      ByosStorageConfig(
        kind: ByosStorageKind.fromWire(optionalSyncString(json['kind'])),
        endpointUrl: optionalSyncString(json['endpointUrl']) ?? '',
        username: optionalSyncString(json['username']) ?? '',
        secret: optionalSyncString(json['secret']) ?? '',
        bucket: optionalSyncString(json['bucket']) ?? '',
        region: optionalSyncString(json['region']) ?? 'auto',
        prefix: optionalSyncString(json['prefix']) ?? 'still-blobs',
        e2eePassphrase: optionalSyncString(json['e2eePassphrase']) ?? '',
        allowInsecurePrivateNetwork:
            json['allowInsecurePrivateNetwork'] == true,
      );

  final ByosStorageKind kind;
  final String endpointUrl;
  final String username;
  final String secret;
  final String bucket;
  final String region;
  final String prefix;
  final String e2eePassphrase;
  final bool allowInsecurePrivateNetwork;

  bool get enabled => kind != ByosStorageKind.none && isValid;

  bool get hasPassphrase => e2eePassphrase.trim().isNotEmpty;

  bool get isValid {
    if (kind == ByosStorageKind.none) return true;
    final parsed = _parseEndpoint(endpointUrl, allowInsecurePrivateNetwork);
    if (parsed == null) return false;
    if (kind == ByosStorageKind.s3) {
      return bucket.trim().isNotEmpty &&
          username.trim().isNotEmpty &&
          secret.trim().isNotEmpty;
    }
    return true;
  }

  ByosStorageConfig copyWith({
    ByosStorageKind? kind,
    String? endpointUrl,
    String? username,
    String? secret,
    String? bucket,
    String? region,
    String? prefix,
    String? e2eePassphrase,
    bool? allowInsecurePrivateNetwork,
  }) => ByosStorageConfig(
    kind: kind ?? this.kind,
    endpointUrl: endpointUrl ?? this.endpointUrl,
    username: username ?? this.username,
    secret: secret ?? this.secret,
    bucket: bucket ?? this.bucket,
    region: region ?? this.region,
    prefix: prefix ?? this.prefix,
    e2eePassphrase: e2eePassphrase ?? this.e2eePassphrase,
    allowInsecurePrivateNetwork:
        allowInsecurePrivateNetwork ?? this.allowInsecurePrivateNetwork,
  );

  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'kind': kind.wireName,
    'endpointUrl': endpointUrl.trim(),
    'username': username.trim(),
    'secret': secret,
    'bucket': bucket.trim(),
    'region': region.trim().isEmpty ? 'auto' : region.trim(),
    'prefix': prefix.trim(),
    'e2eePassphrase': e2eePassphrase,
    'allowInsecurePrivateNetwork': allowInsecurePrivateNetwork,
  };
}

class ByosStorageException implements Exception {
  const ByosStorageException(this.code, {this.statusCode, this.message});

  final String code;
  final int? statusCode;
  final String? message;

  @override
  String toString() =>
      message == null ? 'ByosStorageException($code)' : '$code: $message';
}

/// Persists user BYOS WebDAV/S3 credentials and optional E2EE passphrase in
/// `data/permissions/wallpaper-sync-byos.json` (private mode 0600, never synced).
class ByosStorageStore {
  ByosStorageStore({required this.paths});

  final PortablePaths paths;

  String get filePath =>
      '${paths.permissions}${Platform.pathSeparator}wallpaper-sync-byos.json';

  Future<ByosStorageConfig> load() async {
    final file = File(filePath);
    if (!await file.exists()) return const ByosStorageConfig();
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return const ByosStorageConfig();
      return ByosStorageConfig.fromJson(decoded.cast<String, Object?>());
    } on Object {
      return const ByosStorageConfig();
    }
  }

  Future<void> save(ByosStorageConfig config) async {
    await ensurePrivateDirectory(paths.permissions);
    await writePrivateText(filePath, '${jsonEncode(config.toJson())}\n');
    await protectPrivateFile(filePath, missingOk: false);
  }
}

/// Content-addressed blob transport for user-provided WebDAV or S3/R2 storage.
class ByosBlobStorageClient {
  ByosBlobStorageClient({
    required this.config,
    HttpClient Function()? httpClientFactory,
    DateTime Function()? clock,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _clock = clock ?? DateTime.now;

  final ByosStorageConfig config;
  final HttpClient Function() _httpClientFactory;
  final DateTime Function() _clock;
  HttpClient? _sharedClient;

  bool get _usesDefaultClient => identical(_httpClientFactory, HttpClient.new);

  HttpClient _acquireClient() {
    if (!_usesDefaultClient) {
      return _httpClientFactory()
        ..connectionTimeout = const Duration(seconds: 15);
    }
    return _sharedClient ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 45)
      ..maxConnectionsPerHost = 4;
  }

  void close({bool force = false}) {
    _sharedClient?.close(force: force);
    _sharedClient = null;
  }

  Uri _requireBaseUri() {
    final parsed = _parseEndpoint(
      config.endpointUrl,
      config.allowInsecurePrivateNetwork,
    );
    if (parsed == null) {
      throw const ByosStorageException(
        'invalid_byos_endpoint',
        message: 'BYOS endpoint must be a valid HTTPS URL (or private HTTP URL when enabled).',
      );
    }
    return parsed;
  }

  String _cleanPrefix() {
    final segments = config.prefix
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList(growable: false);
    return segments.join('/');
  }

  String objectKey(String sha256) {
    final hash = sha256.toLowerCase();
    if (!isValidSha256Hex(hash)) {
      throw const ByosStorageException('invalid_sha256');
    }
    final prefix = _cleanPrefix();
    final shard = hash.substring(0, 2);
    return prefix.isEmpty ? '$shard/$hash.bin' : '$prefix/$shard/$hash.bin';
  }

  Future<void> testConnection({SyncCancelToken? cancelToken}) async {
    if (config.kind == ByosStorageKind.none) {
      throw const ByosStorageException('byos_disabled');
    }
    if (config.kind == ByosStorageKind.webdav) {
      final base = _requireBaseUri();
      final resp = await _sendWebDav(
        method: 'OPTIONS',
        uri: base,
        cancelToken: cancelToken,
      );
      if (resp.statusCode == HttpStatus.unauthorized ||
          resp.statusCode == HttpStatus.forbidden) {
        throw ByosStorageException(
          'byos_auth_failed',
          statusCode: resp.statusCode,
        );
      }
      if (resp.statusCode >= 400 &&
          resp.statusCode != HttpStatus.methodNotAllowed) {
        throw ByosStorageException(
          'byos_connection_failed',
          statusCode: resp.statusCode,
        );
      }
      return;
    }
    // S3 / R2: HEAD /<bucket>
    final resp = await _sendS3(
      method: 'HEAD',
      objectPath: '',
      payloadSha256: _emptySha256,
      cancelToken: cancelToken,
    );
    if (resp.statusCode == HttpStatus.unauthorized ||
        resp.statusCode == HttpStatus.forbidden) {
      throw ByosStorageException(
        'byos_auth_failed',
        statusCode: resp.statusCode,
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ByosStorageException(
        'byos_connection_failed',
        statusCode: resp.statusCode,
      );
    }
  }

  Future<bool> blobExists(String sha256, {SyncCancelToken? cancelToken}) async {
    final key = objectKey(sha256);
    if (config.kind == ByosStorageKind.webdav) {
      final resp = await _sendWebDav(
        method: 'HEAD',
        uri: _webDavUri(key),
        cancelToken: cancelToken,
      );
      if (resp.statusCode == HttpStatus.ok ||
          resp.statusCode == HttpStatus.noContent) {
        return true;
      }
      if (resp.statusCode == HttpStatus.notFound) return false;
      throw ByosStorageException(
        'byos_head_failed',
        statusCode: resp.statusCode,
      );
    }
    final resp = await _sendS3(
      method: 'HEAD',
      objectPath: key,
      payloadSha256: _emptySha256,
      cancelToken: cancelToken,
    );
    if (resp.statusCode == HttpStatus.ok ||
        resp.statusCode == HttpStatus.noContent) {
      return true;
    }
    if (resp.statusCode == HttpStatus.notFound) return false;
    throw ByosStorageException('byos_head_failed', statusCode: resp.statusCode);
  }

  Future<void> uploadBlob({
    required String sha256,
    required File file,
    required String contentType,
    void Function(int sentBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    final key = objectKey(sha256);
    final length = await file.length();
    if (length <= 0 || length > maxSyncedWallpaperBytes + 64) {
      throw const ByosStorageException('blob_size_invalid');
    }
    if (config.kind == ByosStorageKind.webdav) {
      await _ensureWebDavParents(key, cancelToken: cancelToken);
      final resp = await _sendWebDav(
        method: 'PUT',
        uri: _webDavUri(key),
        contentType: contentType,
        bodyFile: file,
        contentLength: length,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw ByosStorageException(
          'byos_upload_failed',
          statusCode: resp.statusCode,
        );
      }
      return;
    }
    final resp = await _sendS3(
      method: 'PUT',
      objectPath: key,
      payloadSha256: sha256.toLowerCase(),
      contentType: contentType,
      bodyFile: file,
      contentLength: length,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ByosStorageException(
        'byos_upload_failed',
        statusCode: resp.statusCode,
      );
    }
  }

  Future<void> downloadBlob({
    required String sha256,
    required IOSink sink,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    final key = objectKey(sha256);
    if (config.kind == ByosStorageKind.webdav) {
      final resp = await _sendWebDav(
        method: 'GET',
        uri: _webDavUri(key),
        responseSink: sink,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
      if (resp.statusCode != HttpStatus.ok) {
        throw ByosStorageException(
          'byos_download_failed',
          statusCode: resp.statusCode,
        );
      }
      return;
    }
    final resp = await _sendS3(
      method: 'GET',
      objectPath: key,
      payloadSha256: _emptySha256,
      responseSink: sink,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    if (resp.statusCode != HttpStatus.ok) {
      throw ByosStorageException(
        'byos_download_failed',
        statusCode: resp.statusCode,
      );
    }
  }

  Uri _webDavUri(String relativePath) {
    final base = _requireBaseUri();
    final basePath = base.path.replaceFirst(RegExp(r'/+$'), '');
    final rel = relativePath.replaceFirst(RegExp(r'^/+'), '');
    return base.replace(path: '$basePath/$rel');
  }

  Future<void> _ensureWebDavParents(
    String key, {
    SyncCancelToken? cancelToken,
  }) async {
    final parts = key.split('/');
    if (parts.length <= 1) return;
    final current = <String>[];
    for (var i = 0; i < parts.length - 1; i++) {
      current.add(parts[i]);
      final dirUri = _webDavUri('${current.join('/')}/');
      final resp = await _sendWebDav(
        method: 'MKCOL',
        uri: dirUri,
        cancelToken: cancelToken,
      );
      // 201 Created, 405 Method Not Allowed (already exists), 301/409 ok.
      if (resp.statusCode == HttpStatus.unauthorized ||
          resp.statusCode == HttpStatus.forbidden) {
        throw ByosStorageException(
          'byos_auth_failed',
          statusCode: resp.statusCode,
        );
      }
    }
  }

  Future<({int statusCode})> _sendWebDav({
    required String method,
    required Uri uri,
    String? contentType,
    File? bodyFile,
    int? contentLength,
    IOSink? responseSink,
    void Function(int transferred, int total)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    final headers = <String, String>{};
    if (config.username.trim().isNotEmpty || config.secret.isNotEmpty) {
      final token = base64Encode(
        utf8.encode('${config.username.trim()}:${config.secret}'),
      );
      headers[HttpHeaders.authorizationHeader] = 'Basic $token';
    }
    if (contentType != null) {
      headers[HttpHeaders.contentTypeHeader] = contentType;
    }
    return _executeRequest(
      method: method,
      uri: uri,
      headers: headers,
      bodyFile: bodyFile,
      contentLength: contentLength,
      responseSink: responseSink,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  Future<({int statusCode})> _sendS3({
    required String method,
    required String objectPath,
    required String payloadSha256,
    String? contentType,
    File? bodyFile,
    int? contentLength,
    IOSink? responseSink,
    void Function(int transferred, int total)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    final base = _requireBaseUri();
    final bucket = config.bucket.trim();
    if (bucket.isEmpty) {
      throw const ByosStorageException('invalid_byos_bucket');
    }
    final region = config.region.trim().isEmpty ? 'auto' : config.region.trim();
    final encodedBucket = _awsUriEncode(bucket);
    final canonicalPath = objectPath.isEmpty
        ? '/$encodedBucket'
        : '/$encodedBucket/${objectPath.split('/').map(_awsUriEncode).join('/')}';
    final uri = base.replace(path: canonicalPath);

    final now = _clock().toUtc();
    final dateStamp = _formatDateStamp(now);
    final amzDate = _formatAmzDate(now);
    final hostHeader = base.hasPort ? '${base.host}:${base.port}' : base.host;

    final signedHeadersMap = <String, String>{
      'host': hostHeader,
      'x-amz-content-sha256': payloadSha256,
      'x-amz-date': amzDate,
      if (contentType != null) 'content-type': contentType,
    };
    final sortedKeys = signedHeadersMap.keys.toList()..sort();
    final canonicalHeaders = sortedKeys
        .map((k) => '$k:${signedHeadersMap[k]!.trim()}\n')
        .join();
    final signedHeaders = sortedKeys.join(';');
    final canonicalRequest =
        '$method\n$canonicalPath\n\n$canonicalHeaders\n$signedHeaders\n$payloadSha256';
    final credentialScope = '$dateStamp/$region/s3/aws4_request';
    final stringToSign =
        'AWS4-HMAC-SHA256\n$amzDate\n$credentialScope\n${sha256.convert(utf8.encode(canonicalRequest))}';
    final signingKey = _deriveSigV4Key(config.secret, dateStamp, region, 's3');
    final signature = Hmac(
      sha256,
      signingKey,
    ).convert(utf8.encode(stringToSign)).toString();

    final headers = <String, String>{
      'x-amz-date': amzDate,
      'x-amz-content-sha256': payloadSha256,
      HttpHeaders.authorizationHeader:
          'AWS4-HMAC-SHA256 Credential=${config.username.trim()}/$credentialScope, '
          'SignedHeaders=$signedHeaders, Signature=$signature',
      if (contentType != null) HttpHeaders.contentTypeHeader: contentType,
    };

    return _executeRequest(
      method: method,
      uri: uri,
      headers: headers,
      bodyFile: bodyFile,
      contentLength: contentLength,
      responseSink: responseSink,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  Future<({int statusCode})> _executeRequest({
    required String method,
    required Uri uri,
    required Map<String, String> headers,
    File? bodyFile,
    int? contentLength,
    IOSink? responseSink,
    void Function(int transferred, int total)? onProgress,
    SyncCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final shared = _usesDefaultClient;
    final client = _acquireClient();
    HttpClientRequest? activeRequest;
    cancelToken?.onCancel(() {
      activeRequest?.abort();
      if (!shared) client.close(force: true);
    });
    try {
      final request = await client.openUrl(method, uri);
      activeRequest = request;
      if (cancelToken?.isCancelled == true) {
        request.abort();
        cancelToken!.throwIfCancelled();
      }
      request.followRedirects = false;
      headers.forEach(request.headers.set);
      if (bodyFile != null) {
        final total = contentLength ?? await bodyFile.length();
        request.contentLength = total;
        var sent = 0;
        await for (final chunk in bodyFile.openRead()) {
          cancelToken?.throwIfCancelled();
          request.add(chunk);
          sent += chunk.length;
          onProgress?.call(sent, total);
        }
      }
      final response = await request.close().timeout(
        const Duration(seconds: 45),
      );
      if (responseSink != null && response.statusCode == HttpStatus.ok) {
        const cap = maxSyncedWallpaperBytes + 64;
        final total = response.contentLength > 0 ? response.contentLength : 0;
        var received = 0;
        await for (final chunk in response.timeout(
          const Duration(seconds: 45),
        )) {
          cancelToken?.throwIfCancelled();
          received += chunk.length;
          if (received > cap) {
            throw const ByosStorageException('response_too_large');
          }
          responseSink.add(chunk);
          onProgress?.call(received, total);
        }
      } else {
        await response.drain<void>();
      }
      return (statusCode: response.statusCode);
    } on TimeoutException {
      activeRequest?.abort();
      throw const ByosStorageException('byos_timeout');
    } finally {
      if (!shared) client.close(force: false);
    }
  }
}

const _emptySha256 =
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

Uri? _parseEndpoint(String raw, bool allowInsecurePrivateNetwork) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'https') return uri;
  if (scheme == 'http' &&
      allowInsecurePrivateNetwork &&
      _isPrivateHost(uri.host)) {
    return uri;
  }
  return null;
}

bool _isPrivateHost(String host) {
  final lower = host.toLowerCase();
  if (lower == 'localhost' ||
      lower.endsWith('.local') ||
      lower.endsWith('.lan')) {
    return true;
  }
  final ip = InternetAddress.tryParse(host);
  if (ip == null) return false;
  if (ip.isLoopback || ip.isLinkLocal) return true;
  final raw = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv4 && raw.length == 4) {
    final a = raw[0];
    final b = raw[1];
    return a == 10 ||
        a == 127 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168);
  }
  return false;
}

List<int> _hmacSha256(List<int> key, List<int> data) =>
    Hmac(sha256, key).convert(data).bytes;

List<int> _deriveSigV4Key(
  String secret,
  String dateStamp,
  String region,
  String service,
) {
  final kDate = _hmacSha256(utf8.encode('AWS4$secret'), utf8.encode(dateStamp));
  final kRegion = _hmacSha256(kDate, utf8.encode(region));
  final kService = _hmacSha256(kRegion, utf8.encode(service));
  return _hmacSha256(kService, utf8.encode('aws4_request'));
}

String _formatDateStamp(DateTime utc) =>
    '${utc.year.toString().padLeft(4, '0')}'
    '${utc.month.toString().padLeft(2, '0')}'
    '${utc.day.toString().padLeft(2, '0')}';

String _formatAmzDate(DateTime utc) =>
    '${_formatDateStamp(utc)}T'
    '${utc.hour.toString().padLeft(2, '0')}'
    '${utc.minute.toString().padLeft(2, '0')}'
    '${utc.second.toString().padLeft(2, '0')}Z';

String _awsUriEncode(String input) {
  final bytes = utf8.encode(input);
  final buf = StringBuffer();
  for (final byte in bytes) {
    if ((byte >= 0x41 && byte <= 0x5A) ||
        (byte >= 0x61 && byte <= 0x7A) ||
        (byte >= 0x30 && byte <= 0x39) ||
        byte == 0x2D ||
        byte == 0x5F ||
        byte == 0x2E ||
        byte == 0x7E) {
      buf.writeCharCode(byte);
    } else {
      buf.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return buf.toString();
}
