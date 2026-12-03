import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';

import '../features/account_workspace/controller.dart';
import '../features/library_workspace/controller.dart';
import '../features/wallpaper_session/controller.dart';
import '../features/wallpaper_sync/cloud_http.dart';
import '../features/wallpaper_sync/controller.dart';
import '../features/wallpaper_sync/lan_auth.dart' show sha256Hex;
import '../features/wallpaper_sync/lan_identity.dart';
import '../features/wallpaper_sync/media_io.dart';
import '../features/wallpaper_sync/models.dart';
import '../models/library_metadata.dart';
import '../models/wallpaper_asset.dart';
import '../platform/portable_paths.dart';
import '../services/download_policy.dart';
import '../services/plugin_ui_service.dart';
import '../services/sync_service.dart';
import 'bootstrap.dart';

const wallpaperSyncPluginId = 'org.wallpaper.utility.wallpaper-sync';

WallpaperAsset? resolveCurrentDesktopAsset(
  WallpaperSession session,
  LibraryWorkspaceController library,
) {
  final primaryId = session.displays.view.displays
      .where((display) => display.isPrimary)
      .firstOrNull
      ?.id;
  final assetId =
      (primaryId == null
          ? null
          : session.displays.data.stableBindings[primaryId]) ??
      session.displays.data.stableBindings.values.firstOrNull;
  return assetId == null ? null : library.asset(assetId);
}

WallpaperSyncController buildWallpaperSyncController({
  required PortablePaths paths,
  required SyncService syncService,
  required AccountWorkspaceController account,
  required LibraryWorkspaceController library,
  required WallpaperSession wallpaperSession,
  required DateTime? Function() lastManualApplyUtc,
  DownloadPolicy? downloadPolicy,
}) {
  final fallbackDeviceId = 'local-${newAppUuid().substring(0, 8)}';
  final cloudAuth = AccountWallpaperSyncCloudAuth(
    account: account,
    service: syncService,
    fallbackDeviceId: fallbackDeviceId,
  );
  return WallpaperSyncController(
    paths: paths,
    identityProvider: () => LanTlsIdentity.load(library.core),
    deviceIdProvider: () => cloudAuth.deviceId,
    assets: () => library.assets,
    currentDesktopAsset: () =>
        resolveCurrentDesktopAsset(wallpaperSession, library),
    importFile:
        ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) => importSyncedWallpaper(
          library: library,
          temporaryDirectory: paths.temporary,
          filePath: filePath,
          sha256: sha256,
          metadata: metadata,
          favorite: favorite,
        ),
    applySyncedDesktop:
        (
          asset, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) => wallpaperSession.applySyncedDesktop(
          asset,
          checkAdmission: checkAdmission,
        ),
    setFavorite: (asset, favorite) async {
      await library.setFavorite(asset.id, favorite);
    },
    cloudAuth: cloudAuth,
    downloadPolicy: downloadPolicy,
    lastManualApplyUtc: lastManualApplyUtc,
    startCloudPollImmediately: true,
    pluginEnabled: false,
  );
}

/// The production receive adapter: image identity and text persistence must both
/// succeed before the receiver can acknowledge an item. A received source label
/// is display information, not permission to impersonate a local source plugin.
Future<WallpaperAsset> importSyncedWallpaper({
  required LibraryWorkspaceController library,
  required String temporaryDirectory,
  required String filePath,
  required String sha256,
  required SyncWallpaperMetadata metadata,
  required bool favorite,
}) async {
  final hash = sha256.toLowerCase();
  final source = File(filePath);
  final length = await source.length();
  if (length <= 0 || length > maxSyncedWallpaperBytes) {
    throw const FormatException('Synced wallpaper exceeds size limit');
  }
  if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
      await computeFileSha256(source) != hash) {
    throw const FormatException('Synced wallpaper SHA-256 mismatch');
  }
  WallpaperAsset? resolve() => library.assets
      .where((asset) => asset.contentHash?.toLowerCase() == hash)
      .firstOrNull;
  var matched = resolve();
  final isNew = matched == null;
  if (isNew) {
    // The receiver supplies a verified .part file. The normal local importer
    // requires an image suffix; derive it from bytes, never remote filenames.
    final extension = switch (detectImageMimeType(
      await readHeaderBytes(source),
    )) {
      'image/png' => '.png',
      'image/jpeg' => '.jpg',
      'image/webp' => '.webp',
      'image/bmp' => '.bmp',
      'image/gif' => '.gif',
      'image/avif' => '.avif',
      _ => throw const FormatException('Unsupported local wallpaper format'),
    };
    await Directory(temporaryDirectory).create(recursive: true);
    final staging = await Directory(temporaryDirectory)
        .createTemp('sync-import-');
    try {
      final image = await source.copy('${staging.path}/$hash$extension');
      await library.importFiles([image.path]);
      matched = resolve();
    } finally {
      await staging.delete(recursive: true);
    }
  }
  if (matched == null) {
    throw StateError(
      'Imported synced wallpaper could not be resolved by SHA-256',
    );
  }
  if (await computeFileSha256(File(matched.assetPath)) != hash) {
    throw const FormatException('Imported synced wallpaper SHA-256 mismatch');
  }

  final document = await library.metadata.read(matched);
  final incoming = <LibraryMetadataField, String?>{
    LibraryMetadataField.title: metadata.title,
    LibraryMetadataField.description: metadata.description,
    LibraryMetadataField.author: metadata.author,
    LibraryMetadataField.license: metadata.license,
    LibraryMetadataField.sourceUri: SyncWallpaperMetadata.sanitizeHttpUri(
      metadata.sourceUri,
    ),
    LibraryMetadataField.attributionText: metadata.attributionText,
  };
  final patch = <LibraryMetadataField, String?>{};
  for (final entry in incoming.entries) {
    // Explicit edits, including an intentionally empty field, always win.
    if (document.overrides.containsKey(entry.key) ||
        entry.value == null ||
        entry.value!.trim().isEmpty) {
      continue;
    }
    final original = document.original[entry.key];
    final missing = original == null || original.trim().isEmpty;
    final generatedTitle =
        entry.key == LibraryMetadataField.title && (isNew || original == hash);
    final localFileUri =
        entry.key == LibraryMetadataField.sourceUri &&
        Uri.tryParse(original ?? '')?.scheme == 'file';
    if (missing || generatedTitle || localFileUri)
      patch[entry.key] = entry.value;
  }
  if (patch.isNotEmpty) {
    await library.metadata.save(
      matched,
      expectedRevision: document.revision,
      patch: patch,
    );
  }
  if (favorite &&
      !matched.favorite &&
      !await library.setFavorite(matched.id, true)) {
    throw StateError('Synced wallpaper favorite could not be persisted');
  }
  return library.metadata.project(library.asset(matched.id) ?? matched);
}

void triggerAutoWallpaperSync({
  required PluginUiService pluginUi,
  required WallpaperSyncController wallpaperSync,
  WallpaperAsset? asset,
  bool fromAutomaticRotation = false,
  required void Function(String component, String event, Object error) onError,
}) {
  final entry = pluginUi.entry(wallpaperSyncPluginId);
  if (!wallpaperSync.pluginEnabled ||
      entry?.config['auto_send_desktop'] == false) {
    return;
  }
  final targetAsset = asset ?? wallpaperSync.currentDesktop;
  if (targetAsset == null) return;
  wallpaperSync.scheduleAutoLiveDesktopSync(
    targetAsset,
    fromAutomaticRotation: fromAutomaticRotation,
    onError: (error) => onError('wallpaper_sync', 'auto_send_failed', error),
  );
}

/// Bridges [AccountWorkspaceController] and [PluginUiService] updates to
/// [WallpaperSyncController] without bloating [StillAppState].
final class WallpaperSyncStateBridge {
  WallpaperSyncStateBridge({
    required this.account,
    required this.pluginUi,
    required this.wallpaperSync,
    SyncService? syncService,
  }) : _syncService = syncService;

  final AccountWorkspaceController account;
  final PluginUiService pluginUi;
  final WallpaperSyncController wallpaperSync;
  final SyncService? _syncService;
  bool? _lastSignedIn;
  bool? _lastSyncEnabled;
  Map<String, Object?>? _lastAppliedPluginConfig;
  String? _lastPublishedP2pSignature;

  void reconcilePluginEnabled() {
    final enabled = pluginUi.entry(wallpaperSyncPluginId)?.enabled == true;
    if (wallpaperSync.pluginEnabled == enabled) return;
    if (enabled) {
      unawaited(initializeAndSyncAccount());
    } else {
      unawaited(wallpaperSync.setPluginEnabled(false));
    }
  }

  Future<void> applyCommittedPluginConfig(String id) async {
    if (id != wallpaperSyncPluginId) return;
    await pluginUi.load();
    final config = pluginUi.entry(id)?.config;
    if (config == null) return;
    if (const DeepCollectionEquality().equals(
      _lastAppliedPluginConfig,
      config,
    )) {
      return;
    }
    _lastAppliedPluginConfig = Map<String, Object?>.of(config);
    await wallpaperSync.applyPluginConfiguration(config);
    unawaited(_syncCloudP2pPresence());
  }

  Future<void> initializeAndSyncAccount() async {
    final enabled = pluginUi.entry(wallpaperSyncPluginId)?.enabled == true;
    if (!enabled) {
      if (wallpaperSync.pluginEnabled) {
        await wallpaperSync.setPluginEnabled(false);
      }
      return;
    }
    if (!wallpaperSync.pluginEnabled) {
      await wallpaperSync.setPluginEnabled(true);
    } else {
      await wallpaperSync.initialize();
    }
    _lastSignedIn = account.signedIn;
    _lastSyncEnabled = account.syncEnabled;
    await wallpaperSync.syncAccountState(
      signedIn: account.signedIn,
      accountSyncEnabled: account.syncEnabled,
    );
    await wallpaperSync.ingestCloudDevices(account.syncDevices);
    await _syncCloudP2pPresence();
  }

  void reconcileAccount() {
    final signedIn = account.signedIn;
    final syncEnabled = account.syncEnabled;
    unawaited(wallpaperSync.ingestCloudDevices(account.syncDevices));
    if (signedIn == _lastSignedIn && syncEnabled == _lastSyncEnabled) {
      if (signedIn) unawaited(_syncCloudP2pPresence());
      return;
    }
    _lastSignedIn = signedIn;
    _lastSyncEnabled = syncEnabled;
    unawaited(() async {
      await wallpaperSync.syncAccountState(
        signedIn: signedIn,
        accountSyncEnabled: syncEnabled,
      );
      await wallpaperSync.ingestCloudDevices(account.syncDevices);
      await _syncCloudP2pPresence();
    }());
  }

  Future<void> _syncCloudP2pPresence() async {
    if (!account.signedIn ||
        !wallpaperSync.pluginEnabled ||
        !wallpaperSync.lanEnabled) {
      return;
    }
    final service = _syncService;
    if (service is! PortableOidcSyncService) return;
    final meta = wallpaperSync.buildLocalP2pMetadata();
    if (meta == null) return;
    final sig = jsonEncode(meta);
    if (sig == _lastPublishedP2pSignature) return;
    try {
      await service.publishDeviceP2pMetadata(meta);
      _lastPublishedP2pSignature = sig;
    } on Object {
      // Best-effort cloud P2P endpoint advertisement.
    }
  }
}

/// Adapts [PortableOidcSyncService] and [AccountWorkspaceController] to
/// [WallpaperSyncCloudAuth] without duplicating OIDC tokens or device IDs.
final class AccountWallpaperSyncCloudAuth
    implements
        WallpaperSyncCloudAuth,
        WallpaperSyncAccountScope,
        WallpaperSyncCloudCapabilities {
  AccountWallpaperSyncCloudAuth({
    required AccountWorkspaceController account,
    required SyncService service,
    String fallbackDeviceId = 'local-device',
    HttpClient Function()? httpClientFactory,
  }) : _account = account,
       _service = service,
       _fallbackDeviceIdValue = fallbackDeviceId,
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final AccountWorkspaceController _account;
  final SyncService _service;
  final String _fallbackDeviceIdValue;
  final HttpClient Function() _httpClientFactory;
  HttpClient? _sharedClient;

  HttpClient? _persistentClient() {
    if (!identical(_httpClientFactory, HttpClient.new)) return null;
    return _sharedClient ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 45)
      ..maxConnectionsPerHost = 4;
  }

  void close({bool force = false}) {
    _sharedClient?.close(force: force);
    _sharedClient = null;
  }

  @override
  bool get signedIn => _account.signedIn;

  @override
  bool get cloudBlobRelaySupported {
    final mode = _account.serverInfo?.blobRelayMode;
    if (mode != null) return mode != 'disabled';
    final quota = _account.serverInfo?.maxUserBlobQuotaBytes;
    if (quota != null) return quota > 0;
    return _account.isSelfHostedMode;
  }

  @override
  String get cloudBlobRelayMode {
    final mode = _account.serverInfo?.blobRelayMode;
    if (mode != null) return mode;
    return cloudBlobRelaySupported ? 'direct' : 'disabled';
  }

  @override
  int? get cloudBlobTtlHours => _account.serverInfo?.blobTtlHours;

  @override
  bool get cloudSyncEntitled => _account.hasSyncEntitlement;

  @override
  String get wallpaperSyncAccountScope => sha256Hex(
    utf8.encode(
      '${cloudBaseUrl?.normalizePath()}|${_account.syncAccountId}|$deviceId',
    ),
  );

  @override
  Uri? get cloudBaseUrl => switch (_service) {
    final PortableOidcSyncService oidc => oidc.cachedCloudBaseUrl,
    _ => null,
  };

  @override
  String get deviceId => _account.currentSyncDeviceId ?? _fallbackDeviceId();

  String _fallbackDeviceId() => switch (_service) {
    final SyncDataService data => data.deviceId,
    _ => _fallbackDeviceIdValue,
  };

  @override
  List<SyncDevice> get devices => _account.syncDevices;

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
  }) async {
    final service = _service;
    if (service is! PortableOidcSyncService || !_account.signedIn) {
      throw const CloudTransportException('cloud_sync_unavailable');
    }
    final mergedHeaders = <String, String>{
      'x-still-device-id': deviceId,
      ...?headers,
    };
    var auth = await service.resolveAuthorizedEndpoint();
    final persistentClient = _persistentClient();
    var response = await executeAuthorizedCloudHttp(
      clientFactory: _httpClientFactory,
      persistentClient: persistentClient,
      baseUrl: auth.baseUrl,
      bearerToken: auth.accessToken,
      method: method,
      path: path,
      query: query,
      headers: mergedHeaders,
      bodyBytes: bodyBytes,
      jsonBody: jsonBody,
      bodyStream: bodyStreamFactory != null ? bodyStreamFactory() : bodyStream,
      contentLength: contentLength,
      responseSink: responseSink,
      maxResponseBytes: maxResponseBytes,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    final canRetryStream = bodyStream == null || bodyStreamFactory != null;
    // On HTTP 401, executeAuthorizedCloudHttp never writes to responseSink,
    // so both streamed PUTs (via bodyStreamFactory) and streamed GETs retry cleanly.
    if (response.statusCode == HttpStatus.unauthorized && canRetryStream) {
      auth = await service.resolveAuthorizedEndpoint(forceRefresh: true);
      response = await executeAuthorizedCloudHttp(
        clientFactory: _httpClientFactory,
        persistentClient: persistentClient,
        baseUrl: auth.baseUrl,
        bearerToken: auth.accessToken,
        method: method,
        path: path,
        query: query,
        headers: mergedHeaders,
        bodyBytes: bodyBytes,
        jsonBody: jsonBody,
        bodyStream: bodyStreamFactory?.call(),
        contentLength: contentLength,
        responseSink: responseSink,
        maxResponseBytes: maxResponseBytes,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }
    return response;
  }
}
