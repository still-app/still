import 'package:flutter/foundation.dart';

import '../../models/wallpaper_asset.dart';
import 'e2ee.dart';
import 'sync_primitives.dart';

export 'e2ee.dart' show SyncBlobE2eeEnvelope, SyncE2eeException;
export 'peer_models.dart';
export 'sync_primitives.dart';

const wallpaperSyncSchemaVersion = 1;
const maxSyncedWallpaperBytes = 25 * 1024 * 1024;
const defaultLanMulticastAddress = '239.255.77.77';
const defaultLanDiscoveryPort = 47777;

enum WallpaperSyncIntent {
  liveDesktop('live_desktop'),
  collectionCopy('collection_copy');

  const WallpaperSyncIntent(this.wireName);
  final String wireName;

  static WallpaperSyncIntent fromWire(String value) => switch (value) {
    'live_desktop' || 'liveDesktop' => WallpaperSyncIntent.liveDesktop,
    'collection_copy' || 'collectionCopy' => WallpaperSyncIntent.collectionCopy,
    _ => throw FormatException('Unknown sync intent: $value'),
  };
}

enum WallpaperSyncTargetMode {
  allAuthorized('all_authorized'),
  selectedDevices('selected_devices'),
  deviceGroups('device_groups');

  const WallpaperSyncTargetMode(this.wireName);
  final String wireName;

  static WallpaperSyncTargetMode fromWire(String value) => switch (value) {
    'all_authorized' ||
    'allAuthorized' => WallpaperSyncTargetMode.allAuthorized,
    'selected_devices' ||
    'selectedDevices' => WallpaperSyncTargetMode.selectedDevices,
    'device_groups' || 'deviceGroups' => WallpaperSyncTargetMode.deviceGroups,
    _ => throw FormatException('Unknown target mode: $value'),
  };
}

enum SyncTransferPhase {
  pending('pending'),
  uploading('uploading'),
  downloading('downloading'),
  receivedVerified('received_verified'),
  reusedLocal('reused_local'),
  failed('failed'),
  cancelled('cancelled');

  const SyncTransferPhase(this.wireName);
  final String wireName;

  static SyncTransferPhase fromWire(String value) => switch (value) {
    'pending' => SyncTransferPhase.pending,
    'uploading' => SyncTransferPhase.uploading,
    'downloading' => SyncTransferPhase.downloading,
    'received_verified' ||
    'receivedVerified' => SyncTransferPhase.receivedVerified,
    'reused_local' || 'reusedLocal' => SyncTransferPhase.reusedLocal,
    'failed' => SyncTransferPhase.failed,
    'cancelled' => SyncTransferPhase.cancelled,
    _ => throw FormatException('Unknown transfer phase: $value'),
  };
}

enum SyncApplyPhase {
  notApplicable('not_applicable'),
  pending('pending'),
  applied('applied'),
  skippedSuperseded('skipped_superseded'),
  skippedManualOverride('skipped_manual_override'),
  rejectedDisabled('rejected_disabled'),
  failed('failed');

  const SyncApplyPhase(this.wireName);
  final String wireName;

  static SyncApplyPhase fromWire(String value) => switch (value) {
    'not_applicable' || 'notApplicable' => SyncApplyPhase.notApplicable,
    'pending' => SyncApplyPhase.pending,
    'applied' => SyncApplyPhase.applied,
    'skipped_superseded' ||
    'skippedSuperseded' => SyncApplyPhase.skippedSuperseded,
    'skipped_manual_override' ||
    'skippedManualOverride' => SyncApplyPhase.skippedManualOverride,
    'rejected_disabled' ||
    'rejectedDisabled' => SyncApplyPhase.rejectedDisabled,
    'failed' => SyncApplyPhase.failed,
    _ => throw FormatException('Unknown apply phase: $value'),
  };
}

enum SyncTransportKind { lan, cloud }

@immutable
class SyncWallpaperMetadata {
  const SyncWallpaperMetadata({
    required this.title,
    this.description,
    required this.author,
    required this.license,
    this.attributionText,
    this.sourceUri,
    this.downloadUrl,
    this.sourcePluginId,
    this.sourceItemId,
    required this.sourceLabel,
  });

  factory SyncWallpaperMetadata.fromAsset(WallpaperAsset asset) =>
      SyncWallpaperMetadata(
        title: asset.title,
        description: trimOrNull(asset.description),
        author: asset.author,
        license: asset.license,
        attributionText: trimOrNull(asset.attributionText),
        sourceUri: sanitizeHttpUri(asset.sourceUri),
        downloadUrl: sanitizeHttpUri(asset.downloadUrl),
        sourcePluginId: trimOrNull(asset.sourcePluginId),
        sourceItemId: asset.source == WallpaperSource.local ? null : asset.id,
        sourceLabel: asset.source.label,
      );

  factory SyncWallpaperMetadata.fromJson(Map<String, Object?> json) =>
      SyncWallpaperMetadata(
        title: optionalSyncString(json['title']) ?? 'Synced Wallpaper',
        description: trimOrNull(optionalSyncString(json['description'])),
        author: optionalSyncString(json['author']) ?? '',
        license: optionalSyncString(json['license']) ?? '',
        attributionText: trimOrNull(
          optionalSyncString(json['attributionText']),
        ),
        sourceUri: sanitizeHttpUri(optionalSyncString(json['sourceUri'])),
        downloadUrl: sanitizeHttpUri(optionalSyncString(json['downloadUrl'])),
        sourcePluginId: trimOrNull(optionalSyncString(json['sourcePluginId'])),
        sourceItemId: trimOrNull(optionalSyncString(json['sourceItemId'])),
        sourceLabel: optionalSyncString(json['sourceLabel']) ?? 'Synced',
      );

  final String title;
  final String? description;
  final String author;
  final String license;
  final String? attributionText;
  final String? sourceUri;
  final String? downloadUrl;
  final String? sourcePluginId;
  final String? sourceItemId;
  final String sourceLabel;

  static const _sensitiveQueryKeys = <String>{
    'api_key',
    'apikey',
    'token',
    'access_token',
    'auth',
    'authorization',
    'key',
    'secret',
    'password',
    'pass',
    'sig',
    'signature',
    'client_secret',
  };

  static const _directImageExtensions = <String>[
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.avif',
    '.gif',
    '.bmp',
  ];

  static const _directImageCdnHosts = <String>{
    'images.unsplash.com',
    'cdna.artstation.com',
    'cdnb.artstation.com',
    'www.gstatic.com',
    'i.redd.it',
    'w.wallhaven.cc',
    'th.wallhaven.cc',
    'images.pexels.com',
    'live.staticflickr.com',
  };

  /// Returns the direct image download URL carried in metadata (preferring
  /// [downloadUrl], falling back to legacy direct [sourceUri]), or `null`
  /// when the wallpaper only has an HTML/local reference and requires blob sync.
  String? get effectiveDirectDownloadUri {
    final direct = sanitizeHttpUri(downloadUrl);
    if (isDirectDownloadUri(direct)) return direct;
    final legacy = sanitizeHttpUri(sourceUri);
    if (isDirectDownloadUri(legacy)) return legacy;
    return null;
  }

  /// Returns `true` only when [raw] points to a downloadable image asset rather
  /// than an HTML gallery/artwork page.
  static bool isDirectDownloadUri(String? raw) {
    final sanitized = sanitizeHttpUri(raw);
    if (sanitized == null) return false;
    final parsed = Uri.parse(sanitized);
    final host = parsed.host.toLowerCase();
    final path = parsed.path.toLowerCase();
    if (path.endsWith('.html') || path.endsWith('.htm')) return false;
    if (_directImageExtensions.any(path.endsWith)) return true;
    final qp = parsed.queryParameters;
    // Bing serves wallpapers via /th?id=OHR..._UHD.jpg; reject bare /th without
    // an image `id` parameter.
    if ((host == 'bing.com' || host.endsWith('.bing.com')) && path == '/th') {
      final bingId = (qp['id'] ?? '').toLowerCase();
      return _directImageExtensions.any(bingId.endsWith);
    }
    if (qp.containsKey('fm') || qp.containsKey('format')) return true;
    if (_directImageCdnHosts.contains(host)) return true;
    return false;
  }

  /// Only http/https URIs with a host and no embedded credentials are allowed.
  static String? sanitizeHttpUri(String? raw) {
    final trimmed = trimOrNull(raw);
    if (trimmed == null) return null;
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null) return null;
    final scheme = parsed.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    if (!parsed.hasAuthority ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty) {
      return null;
    }
    if (!parsed.hasQuery) return parsed.toString();
    final filtered = <String, List<String>>{};
    for (final entry in parsed.queryParametersAll.entries) {
      if (_sensitiveQueryKeys.contains(entry.key.toLowerCase())) continue;
      filtered[entry.key] = entry.value;
    }
    return Uri(
      scheme: parsed.scheme,
      host: parsed.host,
      port: parsed.hasPort ? parsed.port : null,
      path: parsed.path,
      queryParameters: filtered.isNotEmpty ? filtered : null,
    ).toString();
  }

  Map<String, Object?> toJson() => {
    'title': title,
    if (description != null) 'description': description,
    'author': author,
    'license': license,
    if (attributionText != null) 'attributionText': attributionText,
    if (sourceUri != null) 'sourceUri': sanitizeHttpUri(sourceUri),
    if (downloadUrl != null) 'downloadUrl': sanitizeHttpUri(downloadUrl),
    if (sourcePluginId != null) 'sourcePluginId': sourcePluginId,
    if (sourceItemId != null) 'sourceItemId': sourceItemId,
    'sourceLabel': sourceLabel,
  };
}

@immutable
class SyncWallpaperItem {
  const SyncWallpaperItem({
    required this.sha256,
    required this.bytes,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.favorite,
    required this.metadata,
    this.blobUploaded = true,
    this.blobStorage,
    this.e2ee,
  });

  factory SyncWallpaperItem.fromJson(Map<String, Object?> json) {
    final hash = requireSyncString(json, 'sha256').toLowerCase();
    if (!isValidSha256Hex(hash)) {
      throw const FormatException('Invalid item sha256');
    }
    final size = requireSyncInt(json, 'bytes');
    if (size <= 0 || size > maxSyncedWallpaperBytes) {
      throw const FormatException('Invalid item byte size');
    }
    final rawE2ee = json['e2ee'];
    return SyncWallpaperItem(
      sha256: hash,
      bytes: size,
      mimeType: requireSyncString(json, 'mimeType'),
      width: optionalSyncInt(json['width']) ?? 0,
      height: optionalSyncInt(json['height']) ?? 0,
      favorite: json['favorite'] == true,
      metadata: SyncWallpaperMetadata.fromJson(
        requireSyncMap(json['metadata'], 'metadata'),
      ),
      blobUploaded: json['blobUploaded'] != false,
      blobStorage: optionalSyncString(json['blobStorage']),
      e2ee: rawE2ee is Map
          ? SyncBlobE2eeEnvelope.fromJson(rawE2ee.cast<String, Object?>())
          : null,
    );
  }

  final String sha256;
  final int bytes;
  final String mimeType;
  final int width;
  final int height;
  final bool favorite;
  final SyncWallpaperMetadata metadata;
  final bool blobUploaded;
  final String? blobStorage;
  final SyncBlobE2eeEnvelope? e2ee;

  SyncWallpaperItem copyWith({
    bool? blobUploaded,
    String? blobStorage,
    SyncBlobE2eeEnvelope? e2ee,
  }) => SyncWallpaperItem(
    sha256: sha256,
    bytes: bytes,
    mimeType: mimeType,
    width: width,
    height: height,
    favorite: favorite,
    metadata: metadata,
    blobUploaded: blobUploaded ?? this.blobUploaded,
    blobStorage: blobStorage ?? this.blobStorage,
    e2ee: e2ee ?? this.e2ee,
  );

  Map<String, Object?> toJson() => {
    'sha256': sha256.toLowerCase(),
    'bytes': bytes,
    'mimeType': mimeType,
    'width': width,
    'height': height,
    'favorite': favorite,
    'metadata': metadata.toJson(),
    if (!blobUploaded) 'blobUploaded': false,
    if (blobStorage != null) 'blobStorage': blobStorage,
    if (e2ee != null) 'e2ee': e2ee!.toJson(),
  };
}

@immutable
class WallpaperSyncEvent {
  const WallpaperSyncEvent({
    this.schemaVersion = wallpaperSyncSchemaVersion,
    required this.eventId,
    required this.originDeviceId,
    required this.sentAtUtc,
    this.expiresAtUtc,
    required this.intent,
    required this.targetMode,
    this.targetDeviceIds = const [],
    this.targetGroupIds = const [],
    required this.items,
  });

  factory WallpaperSyncEvent.fromJson(Map<String, Object?> json) {
    final payload = json['payload'] is Map
        ? (json['payload'] as Map).cast<String, Object?>()
        : null;
    final version =
        optionalSyncInt(json['schemaVersion'] ?? payload?['schemaVersion']) ??
        1;
    if (version != wallpaperSyncSchemaVersion) {
      throw FormatException('Unsupported wallpaper sync schema: $version');
    }
    final rawItems = json['items'] ?? payload?['items'];
    if (rawItems is! List || rawItems.isEmpty || rawItems.length > 128) {
      throw const FormatException('WallpaperSyncEvent requires items');
    }
    final sentRaw =
        optionalSyncString(json['sentAtUtc']) ??
        optionalSyncString(json['sentAt']) ??
        (throw const FormatException('Missing required string: sentAtUtc'));
    final expiresRaw =
        optionalSyncString(json['expiresAtUtc']) ??
        optionalSyncString(json['expiresAt']);
    return WallpaperSyncEvent(
      schemaVersion: version,
      eventId: requireSyncString(json, 'eventId'),
      originDeviceId: requireSyncString(json, 'originDeviceId'),
      sentAtUtc: DateTime.parse(sentRaw).toUtc(),
      expiresAtUtc: expiresRaw != null
          ? DateTime.parse(expiresRaw).toUtc()
          : null,
      intent: WallpaperSyncIntent.fromWire(requireSyncString(json, 'intent')),
      targetMode: WallpaperSyncTargetMode.fromWire(
        requireSyncString(json, 'targetMode'),
      ),
      targetDeviceIds: parseSyncStringList(json['targetDeviceIds']),
      targetGroupIds: parseSyncStringList(json['targetGroupIds']),
      items: List.unmodifiable(
        rawItems.map(
          (entry) => SyncWallpaperItem.fromJson(requireSyncMap(entry, 'item')),
        ),
      ),
    );
  }

  final int schemaVersion;
  final String eventId;
  final String originDeviceId;
  final DateTime sentAtUtc;
  final DateTime? expiresAtUtc;
  final WallpaperSyncIntent intent;
  final WallpaperSyncTargetMode targetMode;
  final List<String> targetDeviceIds;
  final List<String> targetGroupIds;
  final List<SyncWallpaperItem> items;

  Map<String, Object?> toJson() => {
    'schemaVersion': schemaVersion,
    'eventId': eventId,
    'originDeviceId': originDeviceId,
    'sentAtUtc': sentAtUtc.toUtc().toIso8601String(),
    if (expiresAtUtc != null)
      'expiresAtUtc': expiresAtUtc!.toUtc().toIso8601String(),
    'intent': intent.wireName,
    'targetMode': targetMode.wireName,
    'targetDeviceIds': targetDeviceIds,
    'targetGroupIds': targetGroupIds,
    'items': items.map((item) => item.toJson()).toList(growable: false),
  };
}

@immutable
class SyncEventReceipt {
  const SyncEventReceipt({
    required this.eventId,
    required this.deviceId,
    required this.transferState,
    required this.reusedLocalAsset,
    required this.applyState,
    this.reason,
    required this.updatedAtUtc,
  });

  factory SyncEventReceipt.fromJson(Map<String, Object?> json) =>
      SyncEventReceipt(
        eventId: requireSyncString(json, 'eventId'),
        deviceId: requireSyncString(json, 'deviceId'),
        transferState: SyncTransferPhase.fromWire(
          requireSyncString(json, 'transferState'),
        ),
        reusedLocalAsset: json['reusedLocalAsset'] == true,
        applyState: SyncApplyPhase.fromWire(
          requireSyncString(json, 'applyState'),
        ),
        reason: optionalSyncString(json['reason']),
        updatedAtUtc: DateTime.parse(requireSyncString(json, 'updatedAtUtc'))
            .toUtc(),
      );

  final String eventId;
  final String deviceId;
  final SyncTransferPhase transferState;
  final bool reusedLocalAsset;
  final SyncApplyPhase applyState;
  final String? reason;
  final DateTime updatedAtUtc;

  Map<String, Object?> toJson() => {
    'eventId': eventId,
    'deviceId': deviceId,
    'transferState': transferState.wireName,
    'reusedLocalAsset': reusedLocalAsset,
    'applyState': applyState.wireName,
    if (reason != null) 'reason': reason,
    'updatedAtUtc': updatedAtUtc.toUtc().toIso8601String(),
  };
}
