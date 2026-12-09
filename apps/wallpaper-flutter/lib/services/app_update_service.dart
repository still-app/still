import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'external_link.dart';
import 'window_control.dart';

const String currentAppVersion = '0.1.5';
const String defaultLatestReleaseUrl =
    'https://still.numolen.com/v1/public/releases/latest';
const String defaultTranslationsGuideUrl =
    'https://still.numolen.com/docs/reference/translations/';

enum AppUpdateStatus {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  installing,
  error,
}

@immutable
final class AppInstallInspection {
  const AppInstallInspection({
    required this.installKind,
    required this.executablePath,
    required this.installDir,
    required this.writable,
    required this.canSelfUpdate,
    this.packageManagerHint,
  });

  factory AppInstallInspection.fromJson(Map<String, Object?> json) =>
      AppInstallInspection(
        installKind: json['installKind'] as String? ?? 'manual',
        executablePath: json['executablePath'] as String? ?? '',
        installDir: json['installDir'] as String? ?? '',
        writable: json['writable'] == true,
        canSelfUpdate: json['canSelfUpdate'] == true,
        packageManagerHint: json['packageManagerHint'] as String?,
      );

  final String installKind;
  final String executablePath;
  final String installDir;
  final bool writable;
  final bool canSelfUpdate;
  final String? packageManagerHint;
}

@immutable
final class AppReleaseAsset {
  const AppReleaseAsset({
    required this.url,
    this.fallbackUrls = const [],
    this.sha256,
    this.packageType,
  });

  factory AppReleaseAsset.fromJson(Map<String, Object?> json) {
    final url = (json['url'] as String? ?? '').trim();
    final rawFallbacks = json['fallbackUrls'];
    final fallbacks = <String>[];
    if (rawFallbacks is List) {
      for (final item in rawFallbacks) {
        if (item is String) {
          final candidate = item.trim();
          final parsed = Uri.tryParse(candidate);
          if (candidate.isNotEmpty &&
              candidate != url &&
              parsed != null &&
              parsed.scheme == 'https' &&
              parsed.host.isNotEmpty &&
              !fallbacks.contains(candidate)) {
            fallbacks.add(candidate);
          }
        }
      }
    }
    return AppReleaseAsset(
      url: url,
      fallbackUrls: List.unmodifiable(fallbacks),
      sha256: json['sha256'] as String?,
      packageType: json['packageType'] as String?,
    );
  }

  final String url;
  final List<String> fallbackUrls;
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

  AppReleaseAsset? assetForInstallKind(
    String? installKind, {
    String? explicitPlatformKey,
  }) {
    if (explicitPlatformKey != null) {
      return platforms[explicitPlatformKey];
    }
    final candidates = switch (installKind) {
      'windows_installer' => const ['windows-installer', 'windows'],
      'windows_portable' => const ['windows-portable', 'windows'],
      'macos_app' => const ['macos-tarball', 'macos-dmg', 'macos'],
      'linux_appimage' => const ['linux-appimage', 'linux'],
      'linux_portable' => const ['linux-portable', 'linux'],
      'linux_package_manager' => const ['linux-deb', 'linux-appimage', 'linux'],
      _ => [?currentReleasePlatformKey()],
    };
    for (final candidate in candidates) {
      final asset = platforms[candidate];
      if (asset != null) return asset;
    }
    return assetForPlatform();
  }

  String? resolveDownloadUrl([String? platformKey, String? installKind]) {
    final candidate =
        assetForInstallKind(
          installKind,
          explicitPlatformKey: platformKey,
        )?.url ??
        releaseUrl ??
        notesUrl;
    if (candidate == null || candidate.isEmpty) return null;
    final uri = Uri.tryParse(candidate);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return null;
    }
    return uri.toString();
  }

  List<String> resolveFallbackUrls(AppReleaseAsset asset) {
    final resolved = <String>[];
    for (final raw in asset.fallbackUrls) {
      final candidate = raw.trim();
      final uri = Uri.tryParse(candidate);
      if (candidate.isNotEmpty &&
          candidate != asset.url &&
          uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          !resolved.contains(candidate)) {
        resolved.add(candidate);
      }
    }
    if (resolved.isNotEmpty) {
      return List.unmodifiable(resolved);
    }

    final assetUri = Uri.tryParse(asset.url);
    final notes = notesUrl == null ? null : Uri.tryParse(notesUrl!);
    if (assetUri != null &&
        assetUri.host.toLowerCase() == 'releases.still.numolen.com' &&
        assetUri.pathSegments.isNotEmpty &&
        notes != null &&
        notes.scheme == 'https' &&
        notes.host.toLowerCase() == 'github.com' &&
        notes.pathSegments.length >= 5 &&
        notes.pathSegments[2] == 'releases' &&
        notes.pathSegments[3] == 'tag') {
      final owner = notes.pathSegments[0];
      final repo = notes.pathSegments[1];
      final tagName = notes.pathSegments[4];
      final fileName = assetUri.pathSegments.last;
      if (owner.isNotEmpty &&
          repo.isNotEmpty &&
          tagName.isNotEmpty &&
          fileName.isNotEmpty) {
        final ghMirror =
            'https://github.com/$owner/$repo/releases/download/$tagName/$fileName';
        if (ghMirror != asset.url) {
          resolved.add(ghMirror);
        }
      }
    }
    return List.unmodifiable(resolved);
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
typedef ReleaseTextFetcher = Future<String> Function(Uri endpoint);

final class AppUpdateService extends ChangeNotifier {
  AppUpdateService({
    String endpointUrl = defaultLatestReleaseUrl,
    this.currentVersion = currentAppVersion,
    ReleaseManifestFetcher? fetcher,
    ReleaseUriOpener? openUri,
    ReleaseTextFetcher? textFetcher,
    CoreBridge? coreBridge,
    String? rootPath,
    Future<void> Function()? quitApp,
    String? platformKey,
  }) : _endpoint = Uri.parse(endpointUrl),
       _fetcher = fetcher ?? _defaultFetchRelease,
       _openUri = openUri ?? ExternalLink.open,
       _textFetcher = textFetcher ?? _defaultFetchText,
       _coreBridge = coreBridge,
       _rootPath = rootPath,
       _quitApp = quitApp ?? WindowControl.quit,
       _platformKey = platformKey;

  final Uri _endpoint;
  final String currentVersion;
  final ReleaseManifestFetcher _fetcher;
  final ReleaseUriOpener _openUri;
  final ReleaseTextFetcher _textFetcher;
  final CoreBridge? _coreBridge;
  final String? _rootPath;
  final Future<void> Function() _quitApp;
  final String? _platformKey;

  AppUpdateStatus _status = AppUpdateStatus.idle;
  AppReleaseInfo? _availableRelease;
  AppInstallInspection? _installInspection;
  DateTime? _lastCheckedAt;
  String? _errorMessage;
  double? _downloadFraction;
  int _receivedBytes = 0;
  int? _totalBytes;
  String? _stagedUpdateId;
  Future<void>? _inflight;
  Timer? _progressTimer;
  bool _pollingDownloadStatus = false;
  bool _cancelRequested = false;
  bool _disposed = false;

  AppUpdateStatus get status => _status;
  bool get checking => _status == AppUpdateStatus.checking;
  bool get downloading =>
      _status == AppUpdateStatus.downloading ||
      _status == AppUpdateStatus.verifying;
  AppReleaseInfo? get availableRelease => _availableRelease;
  AppInstallInspection? get installInspection => _installInspection;
  bool get canSelfUpdate =>
      (_coreBridge?.available ?? false) &&
      _rootPath != null &&
      (_installInspection?.canSelfUpdate ?? false);
  DateTime? get lastCheckedAt => _lastCheckedAt;
  String? get errorMessage => _errorMessage;
  double? get downloadFraction => _downloadFraction;
  int get receivedBytes => _receivedBytes;
  int? get totalBytes => _totalBytes;
  String? get stagedUpdateId => _stagedUpdateId;
  AppReleaseAsset? get recommendedAsset =>
      _availableRelease?.assetForInstallKind(
        _installInspection?.installKind,
        explicitPlatformKey: _platformKey,
      );
  String? get downloadUrl => _availableRelease?.resolveDownloadUrl(
    _platformKey,
    _installInspection?.installKind,
  );

  static Future<String> _defaultFetchText(Uri endpoint) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client
          .getUrl(endpoint)
          .timeout(const Duration(seconds: 12));
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/json, text/plain',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 12),
      );
      final body = await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 12));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${response.statusCode}', uri: endpoint);
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }

  static Future<AppReleaseInfo> _defaultFetchRelease(Uri endpoint) async {
    final body = await _defaultFetchText(endpoint);
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Invalid release manifest');
    }
    return AppReleaseInfo.fromJson(decoded.cast<String, Object?>());
  }

  Future<AppInstallInspection?> inspectInstall() async {
    final bridge = _coreBridge;
    final root = _rootPath;
    if (bridge == null || !bridge.available || root == null) {
      return _installInspection;
    }
    try {
      final json = await bridge.inspectAppInstall(root);
      if (json.isNotEmpty && !_disposed) {
        _installInspection = AppInstallInspection.fromJson(json);
        _notify();
      }
    } on Object {
      // Leave inspection unset so browser download remains available.
    }
    return _installInspection;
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
    await inspectInstall();
    if (_disposed) return;
    try {
      final latest = await _fetcher(_endpoint);
      if (_disposed) return;
      _lastCheckedAt = DateTime.now().toUtc();
      _errorMessage = null;
      if (compareReleaseVersions(latest.version, currentVersion) > 0) {
        _availableRelease = latest;
        _stagedUpdateId = null;
        _status = AppUpdateStatus.available;
      } else {
        _availableRelease = null;
        _stagedUpdateId = null;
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

  Future<String?> _resolveExpectedSha256(AppReleaseAsset asset) async {
    final direct = asset.sha256?.trim();
    if (direct != null &&
        direct.length == 64 &&
        RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(direct)) {
      return direct.toLowerCase();
    }
    final assetUri = Uri.tryParse(asset.url);
    if (assetUri == null ||
        assetUri.scheme != 'https' ||
        assetUri.pathSegments.isEmpty) {
      return null;
    }
    final fileName = assetUri.pathSegments.last;
    final sumsUri = assetUri.resolve('SHA256SUMS.txt');
    try {
      final sumsText = await _textFetcher(sumsUri);
      for (final rawLine in sumsText.split(RegExp(r'\r?\n'))) {
        final match = RegExp(r'^([0-9a-fA-F]{64})\s+[\*\s]?(.+?)\s*$')
            .firstMatch(rawLine.trim());
        if (match == null) continue;
        final listedName = match.group(2)!.split('/').last;
        if (listedName == fileName) {
          return match.group(1)!.toLowerCase();
        }
      }
    } on Object {
      return null;
    }
    return null;
  }

  Future<void> downloadAndStageUpdate() async {
    if (_disposed || downloading || _status == AppUpdateStatus.installing) {
      return;
    }
    final release = _availableRelease;
    final bridge = _coreBridge;
    final root = _rootPath;
    if (release == null ||
        bridge == null ||
        !bridge.available ||
        root == null) {
      return;
    }
    await inspectInstall();
    if (_disposed) return;
    if (!canSelfUpdate) {
      unawaited(openDownload());
      return;
    }
    final asset = recommendedAsset;
    if (asset == null || asset.url.isEmpty || asset.packageType == null) {
      _errorMessage = 'No matching installer asset for this installation.';
      _status = AppUpdateStatus.error;
      _notify();
      return;
    }

    _cancelRequested = false;
    _errorMessage = null;
    _downloadFraction = 0.0;
    _receivedBytes = 0;
    _totalBytes = null;
    _stagedUpdateId = null;
    _status = AppUpdateStatus.downloading;
    _notify();

    final sha256 = await _resolveExpectedSha256(asset);
    if (_disposed || _cancelRequested) {
      _status = _availableRelease != null
          ? AppUpdateStatus.available
          : AppUpdateStatus.idle;
      _notify();
      return;
    }
    if (sha256 == null) {
      _errorMessage = 'Missing verified SHA-256 checksum; use manual download.';
      _status = AppUpdateStatus.error;
      _notify();
      return;
    }

    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => unawaited(_pollDownloadStatus(bridge, root)),
    );

    try {
      final result = await bridge.downloadAndStageAppUpdate(
        rootPath: root,
        url: asset.url,
        fallbackUrls: release.resolveFallbackUrls(asset),
        sha256: sha256,
        packageType: asset.packageType!,
        version: release.version,
      );
      _progressTimer?.cancel();
      _progressTimer = null;
      if (_disposed) return;
      final stageId = result['stageId'] as String?;
      if (stageId == null || stageId.isEmpty) {
        throw StateError('Missing staged update session id');
      }
      _stagedUpdateId = stageId;
      _downloadFraction = 1.0;
      _errorMessage = null;
      _status = AppUpdateStatus.readyToInstall;
      _notify();
    } catch (error) {
      _progressTimer?.cancel();
      _progressTimer = null;
      if (_disposed) return;
      if (_cancelRequested) {
        _errorMessage = null;
        _downloadFraction = null;
        _status = AppUpdateStatus.available;
      } else {
        _errorMessage = error.toString();
        _status = AppUpdateStatus.error;
      }
      _notify();
    }
  }

  Future<void> _pollDownloadStatus(CoreBridge bridge, String root) async {
    if (_disposed || !downloading || _pollingDownloadStatus) return;
    _pollingDownloadStatus = true;
    try {
      final state = await bridge.appUpdateStatus(root);
      if (_disposed || !downloading) return;
      final stage = state['stage'] as String?;
      final fraction = (state['fraction'] as num?)?.toDouble();
      final received = (state['receivedBytes'] as num?)?.toInt();
      final total = (state['totalBytes'] as num?)?.toInt();
      var changed = false;
      if (stage == 'staging' && _status != AppUpdateStatus.verifying) {
        _status = AppUpdateStatus.verifying;
        changed = true;
      }
      if (fraction != _downloadFraction) {
        _downloadFraction = fraction;
        changed = true;
      }
      if (received != null && received != _receivedBytes) {
        _receivedBytes = received;
        changed = true;
      }
      if (total != _totalBytes) {
        _totalBytes = total;
        changed = true;
      }
      if (changed) _notify();
    } on Object {
      // Transient polling errors do not fail an active download.
    } finally {
      _pollingDownloadStatus = false;
    }
  }

  Future<void> cancelDownload() async {
    if (!downloading) return;
    _cancelRequested = true;
    final bridge = _coreBridge;
    final root = _rootPath;
    if (bridge != null && bridge.available && root != null) {
      try {
        await bridge.cancelAppUpdate(root);
      } on Object {
        // Best-effort cancellation.
      }
    }
  }

  Future<void> installAndRestart({List<String> relaunchArgs = const []}) async {
    final bridge = _coreBridge;
    final root = _rootPath;
    final stageId = _stagedUpdateId;
    if (bridge == null ||
        !bridge.available ||
        root == null ||
        stageId == null) {
      return;
    }
    _status = AppUpdateStatus.installing;
    _errorMessage = null;
    _notify();
    try {
      await bridge.launchAppUpdateInstaller(
        rootPath: root,
        stageId: stageId,
        relaunchArgs: relaunchArgs,
      );
      await _quitApp();
    } catch (error) {
      if (_disposed) return;
      _errorMessage = error.toString();
      _status = AppUpdateStatus.error;
      _notify();
    }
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
    _progressTimer?.cancel();
    _progressTimer = null;
    super.dispose();
  }
}
