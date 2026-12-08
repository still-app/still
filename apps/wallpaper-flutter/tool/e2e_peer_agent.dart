import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/cloud_transport.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_auth.dart'
    show sha256Hex;
import 'package:still_desktop/features/wallpaper_sync/lan_identity.dart';
import 'package:still_desktop/features/wallpaper_sync/media_io.dart';
import 'package:still_desktop/features/wallpaper_sync/models.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/sync/models.dart';

class _LiveCloudAuth
    implements
        AbortableWallpaperSyncCloudAuth,
        WallpaperSyncAccountScope,
        WallpaperSyncCloudCapabilities {
  _LiveCloudAuth({
    required this.cloudBaseUrl,
    required this.deviceId,
    required this.accountId,
    required this.accessToken,
  });

  @override
  final Uri cloudBaseUrl;

  @override
  final String deviceId;

  final String accountId;
  String accessToken;

  @override
  bool signedIn = true;

  @override
  List<SyncDevice> devices = const [];

  @override
  bool get cloudBlobRelaySupported => true;

  @override
  String get cloudBlobRelayMode => 'direct';

  @override
  int? get cloudBlobTtlHours => 72;

  @override
  bool get cloudSyncEntitled => true;

  @override
  String get wallpaperSyncAccountScope => sha256Hex(
    utf8.encode('${cloudBaseUrl.normalizePath()}|$accountId|$deviceId'),
  );

  HttpClient? _client;

  HttpClient _ensureClient() => _client ??= HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 45)
    ..maxConnectionsPerHost = 4;

  @override
  void abortAll() {
    _client?.close(force: true);
    _client = null;
  }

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
  }) => executeAuthorizedCloudHttp(
    clientFactory: HttpClient.new,
    persistentClient: _ensureClient(),
    baseUrl: cloudBaseUrl,
    bearerToken: accessToken,
    method: method,
    path: path,
    query: query,
    headers: <String, String>{'x-still-device-id': deviceId, ...?headers},
    bodyBytes: bodyBytes,
    jsonBody: jsonBody,
    bodyStream: bodyStream,
    bodyStreamFactory: bodyStreamFactory,
    contentLength: contentLength,
    responseSink: responseSink,
    maxResponseBytes: maxResponseBytes,
    onProgress: onProgress,
    cancelToken: cancelToken,
  );
}

Uint8List _buildDeterministicBmp(int targetBytes, int seed) {
  final size = targetBytes < 64 ? 64 : targetBytes;
  final data = Uint8List(size);
  data[0] = 0x42; // 'B'
  data[1] = 0x4D; // 'M'
  final header = ByteData.sublistView(data);
  header.setUint32(2, size, Endian.little);
  header.setUint32(10, 54, Endian.little);
  header.setUint32(14, 40, Endian.little);
  header.setInt32(18, 16, Endian.little);
  header.setInt32(22, 16, Endian.little);
  header.setUint16(26, 1, Endian.little);
  header.setUint16(28, 24, Endian.little);
  header.setUint32(34, size - 54, Endian.little);
  for (var i = 54; i < size; i++) {
    data[i] = (i * 31 + seed) & 0xFF;
  }
  return data;
}

Future<void> _setXfceWallpaper(String filePath) async {
  final display = Platform.environment['DISPLAY'];
  if (display == null || display.isEmpty) return;
  try {
    await Process.run('xfconf-query', [
      '-c',
      'xfce4-desktop',
      '-p',
      '/backdrop/screen0/monitor0/workspace0/last-image',
      '-n',
      '-t',
      'string',
      '-s',
      filePath,
    ]);
  } on Object {
    // Ignore if xfconf-query is unavailable.
  }
}

Future<LanTlsIdentity> _loadFixtureIdentity(
  PortablePaths paths,
  String keySlot,
) async {
  final keyDest = File('${paths.permissions}/public-test-$keySlot.key');
  await keyDest.parent.create(recursive: true);
  await File('test/fixtures/lan-tls/$keySlot.key').copy(keyDest.path);
  final pemDest = File(
    '${paths.permissions}/wallpaper-sync-identity-v2/certificate.pem',
  );
  await pemDest.parent.create(recursive: true);
  await File('test/fixtures/lan-tls/$keySlot.pem').copy(pemDest.path);
  return LanTlsIdentity(
    certificatePem: await File('test/fixtures/lan-tls/$keySlot.pem')
        .readAsString(),
    privateKeyPath: keyDest.path,
  );
}

Map<String, Object?> _transferToJson(SyncTransferRecord r) => {
  'id': r.id,
  'eventId': r.eventId,
  'targetDeviceId': r.targetDeviceId,
  'targetLabel': r.targetLabel,
  'transport': r.transport.name,
  'intent': r.intent.wireName,
  'incoming': r.incoming,
  'itemCount': r.itemCount,
  'bytesTransferred': r.bytesTransferred,
  'totalBytes': r.totalBytes,
  'transferPhase': r.transferPhase.wireName,
  'applyPhase': r.applyPhase.wireName,
  if (r.reason != null) 'reason': r.reason,
  'updatedAtUtc': r.updatedAtUtc.toUtc().toIso8601String(),
};

Future<Map<String, Object?>> _readJsonBody(HttpRequest req) async {
  final raw = await utf8.decoder.bind(req).join();
  if (raw.trim().isEmpty) return const <String, Object?>{};
  final decoded = jsonDecode(raw);
  return decoded is Map
      ? decoded.cast<String, Object?>()
      : const <String, Object?>{};
}

void _sendJson(HttpResponse resp, int status, Map<String, Object?> payload) {
  resp.statusCode = status;
  resp.headers.contentType = ContentType.json;
  resp.write(jsonEncode(payload));
}

void main() {
  if (Platform.environment['E2E_PEER_AGENT'] != '1') {
    test('e2e_peer_agent idle when E2E_PEER_AGENT != 1', () {});
    return;
  }

  testWidgets(
    'e2e dual-node peer daemon',
    (tester) async {
      await tester.runAsync(() async {
        HttpOverrides.global = null;
        final env = Platform.environment;
        final nodeId = env['E2E_NODE_ID'] ?? 'e2e-node';
        final nodeName = env['E2E_NODE_NAME'] ?? nodeId;
        final keySlot = env['E2E_TLS_SLOT'] ?? 'a';
        final dataRoot = env['E2E_DATA_ROOT'] ?? '/work/node-agent-data';
        final controlPort =
            int.tryParse(env['E2E_CONTROL_PORT'] ?? '18900') ?? 18900;
        final cloudBaseUrl = Uri.parse(
          env['E2E_CLOUD_BASE_URL'] ?? 'http://cloud.local:8080',
        );
        final accountId = env['E2E_ACCOUNT_ID'] ?? '';
        final accessToken = env['E2E_ACCESS_TOKEN'] ?? '';

        final paths = PortablePaths.discover(root: dataRoot);
        await paths.ensureLayout();
        final cloudAuth = _LiveCloudAuth(
          cloudBaseUrl: cloudBaseUrl,
          deviceId: nodeId,
          accountId: accountId,
          accessToken: accessToken,
        );

        final assets = <WallpaperAsset>[];
        WallpaperAsset? activeDesktop;
        final appliedLog = <Map<String, Object?>>[];
        var idSeq = 0;

        late final WallpaperSyncController controller;
        controller = WallpaperSyncController(
          paths: paths,
          deviceId: nodeId,
          deviceName: nodeName,
          assets: () => List.unmodifiable(assets),
          currentDesktopAsset: () => activeDesktop,
          importFile: ({
            required filePath,
            required sha256,
            required metadata,
            required favorite,
          }) async {
            final src = File(filePath);
            final dest = File('${paths.libraryItems}/$sha256.bmp');
            await dest.parent.create(recursive: true);
            await src.copy(dest.path);
            final len = await dest.length();
            final created = WallpaperAsset(
              id: 'imp-${++idSeq}',
              title: metadata.title,
              assetPath: dest.path,
              sourceUri: metadata.sourceUri ?? dest.uri.toString(),
              downloadUrl: metadata.downloadUrl,
              source: metadata.sourcePluginId == null
                  ? WallpaperSource.local
                  : WallpaperSource(
                      metadata.sourcePluginId!,
                      metadata.sourceLabel,
                    ),
              sourcePluginId: metadata.sourcePluginId,
              contentHash: sha256,
              sourceDetail: metadata.sourceLabel,
              width: 16,
              height: 16,
              fileSize: '$len B',
              author: metadata.author,
              license: metadata.license,
              description: metadata.description,
              attributionText: metadata.attributionText,
              palette: const <Color>[],
              favorite: favorite,
            );
            assets.removeWhere((a) => a.contentHash == sha256);
            assets.add(created);
            return created;
          },
          applySyncedDesktop: (
            asset, {
            required eventId,
            required sentAtUtc,
            required checkAdmission,
          }) async {
            checkAdmission();
            activeDesktop = asset;
            await _setXfceWallpaper(asset.assetPath);
            appliedLog.add({
              'assetId': asset.id,
              'title': asset.title,
              'sha256': asset.contentHash,
              'eventId': eventId,
              'sentAtUtc': sentAtUtc.toUtc().toIso8601String(),
              'appliedAtUtc': DateTime.now().toUtc().toIso8601String(),
            });
          },
          setFavorite: (asset, favorite) async {
            final idx = assets.indexWhere((a) => a.id == asset.id);
            if (idx != -1) {
              assets[idx] = assets[idx].copyWith(favorite: favorite);
            }
          },
          cloudAuth: cloudAuth,
          identityProvider: () => _loadFixtureIdentity(paths, keySlot),
          lanBindHost: '0.0.0.0',
          lanBindPort: 0,
          enableLanDiscovery: true,
          cloudPollInterval: const Duration(seconds: 20),
          cloudLongPollWait: const Duration(seconds: 20),
          startCloudPollImmediately: true,
        );

        await controller.initialize();
        final shutdownCompleter = Completer<void>();
        final server = await HttpServer.bind(
          InternetAddress.anyIPv4,
          controlPort,
        );

        Map<String, Object?> snapshot() => {
          'nodeId': nodeId,
          'pid': pid,
          'lanEnabled': controller.lanEnabled,
          'lanPort': controller.lanPort,
          'cloudEnabled': controller.cloudEnabled,
          'receiveEnabled': controller.receiveEnabled,
          'syncing': controller.syncing,
          'hasPendingOutbox': controller.hasPendingOutbox,
          'lastError': controller.lastError,
          'activeDesktop': activeDesktop == null
              ? null
              : {
                  'id': activeDesktop!.id,
                  'title': activeDesktop!.title,
                  'sha256': activeDesktop!.contentHash,
                  'sourceUri': activeDesktop!.sourceUri,
                  'downloadUrl': activeDesktop!.downloadUrl,
                },
          'appliedLog': appliedLog,
          'transfers': controller.transfers.map(_transferToJson).toList(),
          'lanPeers': controller.lanPeers
              .map(
                (p) => {
                  'deviceId': p.deviceId,
                  'name': p.name,
                  'host': p.host,
                  'httpPort': p.httpPort,
                  'paired': p.paired,
                  'online': p.online,
                },
              )
              .toList(),
        };

        unawaited(() async {
          await for (final req in server) {
            try {
              final path = req.uri.path;
              if (req.method == 'GET' && path == '/health') {
                _sendJson(req.response, HttpStatus.ok, snapshot());
              } else if (req.method == 'POST' && path == '/config') {
                final body = await _readJsonBody(req);
                if (body['accessToken'] is String) {
                  cloudAuth.accessToken = body['accessToken'] as String;
                }
                if (body['devices'] is List) {
                  cloudAuth.devices = (body['devices'] as List)
                      .whereType<Map>()
                      .map((raw) {
                        final m = raw.cast<String, Object?>();
                        return SyncDevice(
                          id: m['id']! as String,
                          name: (m['name'] as String?) ?? 'Peer',
                          platform: (m['platform'] as String?) ?? 'linux',
                          clientVersion: '0.1.4',
                          lastSeenAt: DateTime.now().toUtc(),
                          revoked: m['revoked'] == true,
                        );
                      })
                      .toList();
                }
                if (body['cloudEnabled'] is bool) {
                  await controller.setCloudEnabled(
                    body['cloudEnabled'] as bool,
                  );
                }
                if (body['lanEnabled'] is bool) {
                  await controller.setLanEnabled(body['lanEnabled'] as bool);
                }
                if (body['receiveEnabled'] is bool) {
                  await controller.setReceiveEnabled(
                    body['receiveEnabled'] as bool,
                  );
                }
                if (body['autoApplyLive'] is bool) {
                  await controller.setAutoApplyLive(
                    body['autoApplyLive'] as bool,
                  );
                }
                _sendJson(req.response, HttpStatus.ok, snapshot());
              } else if (req.method == 'POST' && path == '/send-online') {
                final body = await _readJsonBody(req);
                final title = (body['title'] as String?) ?? 'Online Photo';
                final sourceUri =
                    (body['sourceUri'] as String?) ??
                    'https://unsplash.com/photos/test-photo';
                final downloadUrl =
                    (body['downloadUrl'] as String?) ??
                    'https://images.unsplash.com/photo-123456?w=1920&fm=jpg';
                final seed = (body['seed'] as num?)?.toInt() ?? 7;
                final byteLen = (body['bytes'] as num?)?.toInt() ?? 4096;
                final pluginId =
                    (body['sourcePluginId'] as String?) ??
                    'org.wallpaper.source.unsplash';
                final file = File(
                  '${paths.libraryItems}/online-${++idSeq}.bmp',
                );
                await file.parent.create(recursive: true);
                await file.writeAsBytes(
                  _buildDeterministicBmp(byteLen, seed),
                  flush: true,
                );
                final hash = await computeFileSha256(file);
                final asset = WallpaperAsset(
                  id: 'online-$idSeq',
                  title: title,
                  assetPath: file.path,
                  sourceUri: sourceUri,
                  downloadUrl: downloadUrl,
                  source: WallpaperSource(pluginId, 'Online Source'),
                  sourcePluginId: pluginId,
                  contentHash: hash,
                  sourceDetail: 'Online Source',
                  width: 16,
                  height: 16,
                  fileSize: '$byteLen B',
                  author: 'Tester',
                  license: 'CC0',
                  palette: const <Color>[],
                );
                assets.add(asset);
                activeDesktop = asset;
                final recs = await controller.sendCurrentWallpaper(
                  asset: asset,
                );
                _sendJson(req.response, HttpStatus.ok, {
                  'sent': recs.map(_transferToJson).toList(),
                  'state': snapshot(),
                });
              } else if (req.method == 'POST' && path == '/send-local') {
                final body = await _readJsonBody(req);
                final title = (body['title'] as String?) ?? 'Local Photo';
                final seed = (body['seed'] as num?)?.toInt() ?? ++idSeq;
                final byteLen = (body['bytes'] as num?)?.toInt() ?? 716800;
                final file = File(
                  '${paths.libraryItems}/local-${++idSeq}.bmp',
                );
                await file.parent.create(recursive: true);
                await file.writeAsBytes(
                  _buildDeterministicBmp(byteLen, seed),
                  flush: true,
                );
                final hash = await computeFileSha256(file);
                final asset = WallpaperAsset(
                  id: 'local-$idSeq',
                  title: title,
                  assetPath: file.path,
                  sourceUri: file.uri.toString(),
                  source: WallpaperSource.local,
                  contentHash: hash,
                  sourceDetail: 'localLibrary',
                  width: 16,
                  height: 16,
                  fileSize: '$byteLen B',
                  author: 'Local',
                  license: '',
                  palette: const <Color>[],
                );
                assets.add(asset);
                activeDesktop = asset;
                final recs = await controller.sendCurrentWallpaper(
                  asset: asset,
                );
                _sendJson(req.response, HttpStatus.ok, {
                  'sha256': hash,
                  'sent': recs.map(_transferToJson).toList(),
                  'state': snapshot(),
                });
              } else if (req.method == 'POST' && path == '/poll-now') {
                await controller.pollCloudNow(waitSeconds: 0);
                _sendJson(req.response, HttpStatus.ok, snapshot());
              } else if (req.method == 'POST' && path == '/pair/create') {
                final request = await controller.createLanPairingRequest();
                _sendJson(req.response, HttpStatus.ok, {'request': request});
              } else if (req.method == 'POST' && path == '/pair/accept') {
                final body = await _readJsonBody(req);
                final conf = await controller.acceptLanPairingRequest(
                  body['request']! as String,
                );
                _sendJson(req.response, HttpStatus.ok, {'confirmation': conf});
              } else if (req.method == 'POST' && path == '/pair/complete') {
                final body = await _readJsonBody(req);
                final peer = await controller.completeLanPairing(
                  body['confirmation']! as String,
                );
                _sendJson(req.response, HttpStatus.ok, {
                  'peerDeviceId': peer.deviceId,
                  'host': peer.host,
                  'port': peer.httpPort,
                });
              } else if (req.method == 'POST' && path == '/shutdown') {
                _sendJson(req.response, HttpStatus.ok, {'stopping': true});
                await req.response.close();
                if (!shutdownCompleter.isCompleted) {
                  shutdownCompleter.complete();
                }
                continue;
              } else {
                _sendJson(req.response, HttpStatus.notFound, {
                  'error': 'not_found',
                });
              }
            } catch (error) {
              _sendJson(req.response, HttpStatus.internalServerError, {
                'error': error.toString(),
              });
            }
            await req.response.close();
          }
        }());

        stdout.writeln(
          'E2E_PEER_READY node=$nodeId port=$controlPort lanPort=${controller.lanPort}',
        );
        await shutdownCompleter.future.timeout(const Duration(minutes: 15));
        await server.close(force: true);
        controller.dispose();
        cloudAuth.abortAll();
      });
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
