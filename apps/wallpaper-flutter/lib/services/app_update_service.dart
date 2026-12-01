import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'external_link.dart';

const String currentAppVersion = '0.1.0';
const String defaultLatestReleaseUrl =
    'https://still.numolen.com/v1/public/releases/latest';
const String defaultTranslationsGuideUrl =
    'https://still.numolen.com/docs/reference/translations/';

enum AppUpdateStatus { idle, checking, upToDate, available, error }

@immutable
final class AppReleaseAsset {
  const AppReleaseAsset({
    required this.url,
    this.sha256,
    this.packageType,
  });

  factory AppReleaseAsset.fromJson(Map<String, Object?> json) => AppReleaseAsset(
    url: json['url'] as String? ?? '',
    sha256: json['sha256'] as String?,
    packageType: json['packageType'] as String?,
  );

  final String url;
  final String? sha256;
  final String? packageType;
}

@immutable
final class AppReleaseInfo {
  const AppReleaseInfo({
    required this.version,
    required this.tag,
    this.publishedAt,
    this.notesUrl,
    this.releaseUrl,
    this.platforms = const {},
  });

  factory AppReleaseInfo.fromJson(Map<String, Object?> json) {
    final rawPlatforms = json['platforms'];
    final platforms = <String, AppReleaseAsset>{};
    if (rawPlatforms is Map) {
      for (final entry in rawPlatforms.entries) {
        if (entry.key is String && entry.value is Map) {
          final parsed = AppReleaseAsset.fromJson(
            (entry.value as Map).cast<String, Object?>(),
          );
          if (parsed.url.isNotEmpty) {
            platforms[entry.key as String] = parsed;
          }
        }
      }
    }
    final version = (json['version'] as String? ?? '').trim();
    if (version.isEmpty) {
      throw const FormatException('Missing release version');
    }
    return AppReleaseInfo(
      version: version,
      tag: (json['tag'] as String? ?? 'v$version').trim(),
      publishedAt: (json['publishedAt'] as String?)?.trim(),
      notesUrl: (json['notesUrl'] as String?)?.trim(),
      releaseUrl: (json['releaseUrl'] as String?)?.trim(),
      platforms: Map.unmodifiable(platforms),
    );
  }

  final String version;
  final String tag;
  final String? publishedAt;
  final String? notesUrl;
  final String? releaseUrl;
  final Map<String, AppReleaseAsset> platforms;

  AppReleaseAsset? assetForPlatform([String? platformKey]) {
    final key = platformKey ?? currentReleasePlatformKey();
    return key == null ? null : platforms[key];
  }

  String? resolveDownloadUrl([String? platformKey]) {
    final candidate =
        assetForPlatform(platformKey)?.url ?? releaseUrl ?? notesUrl;
    if (candidate == null || candidate.isEmpty) return null;
    final uri = Uri.tryParse(candidate);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return null;
    }
    return uri.toString();
  }
}

String? currentReleasePlatformKey() {
  if (Platform.isWindows) return 'windows';
  if (Platform.isLinux) return 'linux';
  if (Platform.isMacOS) return 'macos';
  return null;
}

/// Compares semantic versions like `0.1.0` vs `0.2.0` (returns `> 0` when `a > b`).
int compareReleaseVersions(String a, String b) {
  List<int> parseCore(String raw) {
    var cleaned = raw.trim();
    if (cleaned.startsWith('v') || cleaned.startsWith('V')) {
      cleaned = cleaned.substring(1);
    }
    final plus = cleaned.indexOf('+');
    if (plus != -1) cleaned = cleaned.substring(0, plus);
    final dash = cleaned.indexOf('-');
    if (dash != -1) cleaned = cleaned.substring(0, dash);
    return cleaned
        .split('.')
        .map((part) => int.tryParse(part.trim()) ?? 0)
        .toList(growable: false);
  }

  String? prerelease(String raw) {
    var cleaned = raw.trim();
    final plus = cleaned.indexOf('+');
    if (plus != -1) cleaned = cleaned.substring(0, plus);
    final dash = cleaned.indexOf('-');
    return dash == -1 ? null : cleaned.substring(dash + 1);
  }

  final ca = parseCore(a);
  final cb = parseCore(b);
  final len = ca.length > cb.length ? ca.length : cb.length;
  for (var i = 0; i < len; i++) {
    final va = i < ca.length ? ca[i] : 0;
    final vb = i < cb.length ? cb[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }
  final pa = prerelease(a);
  final pb = prerelease(b);
  if (pa == null && pb != null) return 1;
  if (pa != null && pb == null) return -1;
  if (pa != null && pb != null) return pa.compareTo(pb);
  return 0;
}

typedef ReleaseManifestFetcher = Future<AppReleaseInfo> Function(Uri endpoint);
typedef ReleaseUriOpener = Future<bool> Function(String uri);

final class AppUpdateService extends ChangeNotifier {
  AppUpdateService({
    String endpointUrl = defaultLatestReleaseUrl,
    this.currentVersion = currentAppVersion,
    ReleaseManifestFetcher? fetcher,
    ReleaseUriOpener? openUri,
    String? platformKey,
  }) : _endpoint = Uri.parse(endpointUrl),
       _fetcher = fetcher ?? _defaultFetchRelease,
       _openUri = openUri ?? ExternalLink.open,
       _platformKey = platformKey;

  final Uri _endpoint;
  final String currentVersion;
  final ReleaseManifestFetcher _fetcher;
  final ReleaseUriOpener _openUri;
  final String? _platformKey;

  AppUpdateStatus _status = AppUpdateStatus.idle;
  AppReleaseInfo? _availableRelease;
  DateTime? _lastCheckedAt;
  String? _errorMessage;
  Future<void>? _inflight;
  bool _disposed = false;

  AppUpdateStatus get status => _status;
  bool get checking => _status == AppUpdateStatus.checking;
  AppReleaseInfo? get availableRelease => _availableRelease;
  DateTime? get lastCheckedAt => _lastCheckedAt;
  String? get errorMessage => _errorMessage;
  AppReleaseAsset? get recommendedAsset =>
      _availableRelease?.assetForPlatform(_platformKey);
  String? get downloadUrl =>
      _availableRelease?.resolveDownloadUrl(_platformKey);

  static Future<AppReleaseInfo> _defaultFetchRelease(Uri endpoint) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client
          .getUrl(endpoint)
          .timeout(const Duration(seconds: 12));
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(
        const Duration(seconds: 12),
      );
      final body = await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 12));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'HTTP ${response.statusCode}',
          uri: endpoint,
        );
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const FormatException('Invalid release manifest');
      }
      return AppReleaseInfo.fromJson(decoded.cast<String, Object?>());
    } finally {
      client.close(force: true);
    }
  }

  Future<void> checkForUpdates({bool silent = false}) {
    final active = _inflight;
    if (active != null) return active;
    final task = _runCheck(silent: silent);
    _inflight = task;
    return task.whenComplete(() {
      if (identical(_inflight, task)) _inflight = null;
    });
  }

  Future<void> _runCheck({required bool silent}) async {
    if (_disposed) return;
    if (!silent) {
      _status = AppUpdateStatus.checking;
      _errorMessage = null;
      _notify();
    }
    try {
      final latest = await _fetcher(_endpoint);
      if (_disposed) return;
      _lastCheckedAt = DateTime.now().toUtc();
      _errorMessage = null;
      if (compareReleaseVersions(latest.version, currentVersion) > 0) {
        _availableRelease = latest;
        _status = AppUpdateStatus.available;
      } else {
        _availableRelease = null;
        _status = AppUpdateStatus.upToDate;
      }
    } catch (error) {
      if (_disposed) return;
      if (!silent || _status != AppUpdateStatus.available) {
        _status = silent ? AppUpdateStatus.idle : AppUpdateStatus.error;
        _errorMessage = silent ? null : error.toString();
      }
    }
    _notify();
  }

  Future<bool> openDownload() {
    final url = downloadUrl ?? 'https://still.numolen.com/download/';
    return _openUri(url);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
