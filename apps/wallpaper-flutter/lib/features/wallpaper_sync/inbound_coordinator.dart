import 'dart:io';

import '../../models/sync_uri_sanitizer.dart';
import '../../services/download_policy.dart';
import 'byos_storage.dart';
import 'cloud_inbox.dart';
import 'cloud_transport.dart';
import 'e2ee.dart';
import 'models.dart';
import 'peer_store.dart';
import 'receiver.dart';
import 'task_scope.dart';

const maxPollPagesPerCycle = 10;

typedef PersistCloudInbox = Future<void> Function({
  required String scope,
  required int cursor,
  required List<CloudInboxEntry> entries,
});

enum CloudPollDisposition { completed, skipped, failed }

class CloudPollOutcome {
  const CloudPollOutcome({
    required this.receivedEvents,
    required this.pausedForWifi,
    required this.elapsed,
    this.disposition = CloudPollDisposition.completed,
  });

  const CloudPollOutcome.skipped(this.elapsed)
    : receivedEvents = false,
      pausedForWifi = false,
      disposition = CloudPollDisposition.skipped;

  const CloudPollOutcome.failed(this.elapsed)
    : receivedEvents = false,
      pausedForWifi = false,
      disposition = CloudPollDisposition.failed;

  final bool receivedEvents;
  final bool pausedForWifi;
  final Duration elapsed;
  final CloudPollDisposition disposition;
}

/// One serialized owner for LAN/cloud ingress. Cloud cursor handoff and pending
/// payloads share one atomic state write; failures stay here until a later poll
/// succeeds, expires, or is superseded. ACK retry uses a saved terminal receipt.
class WallpaperSyncInboundCoordinator {
  WallpaperSyncInboundCoordinator({
    required this.tasks,
    required this.receiver,
    required this.cloud,
    required this.state,
    required this.persistInbox,
    required this.canReceive,
    required this.registerToken,
    required this.unregisterToken,
    this.checkCloudDownloadPolicy,
    this.onWifiPaused,
    this.markEventProcessed,
    this.byosConfigProvider,
    this.tryDownloadFromPeers,
    this.downloadPublicSourceUri,
    this.resolveSourceLabel,
    this.onError,
    this.tempDirectory,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final SyncTaskScope tasks;
  final WallpaperSyncReceiver receiver;
  final WallpaperSyncCloudTransport? cloud;
  final WallpaperSyncPersistedState Function() state;
  final PersistCloudInbox persistInbox;
  final bool Function() canReceive;
  final void Function(String, SyncCancelToken) registerToken;
  final void Function(String) unregisterToken;
  final Future<void> Function()? checkCloudDownloadPolicy;
  final void Function(bool paused)? onWifiPaused;
  final Future<void> Function(String eventId)? markEventProcessed;
  final ByosStorageConfig Function()? byosConfigProvider;

  /// Optional Torrent-style P2P blob fetcher tried BEFORE hitting public CDNs,
  /// BYOS, or the official Still Cloud relay. Must return `true` only when
  /// verified bytes were written to `sink`, and `false` (leaving `sink` clean)
  /// when no online peer has the blob.
  final Future<bool> Function(
    SyncWallpaperItem item,
    IOSink sink,
    void Function(int receivedBytes, int totalBytes) onProgress,
    SyncCancelToken cancelToken,
  )?
  tryDownloadFromPeers;

  /// Optional override for fetching public direct image URLs in tests;
  /// defaults to SSRF-validated HTTPS download via [_downloadFromPublicSourceUri].
  final Future<void> Function({
    required String uriRaw,
    required IOSink sink,
    required void Function(int received, int total) onProgress,
    required SyncCancelToken cancelToken,
  })?
  downloadPublicSourceUri;
  final String Function(String deviceId)? resolveSourceLabel;
  final void Function(String? error)? onError;
  final String? tempDirectory;
  final DateTime Function() _clock;
  final Map<String, Set<SyncCancelToken>> _peerTokens = {};
  bool _pollingCloud = false;

  void cancelPeer(String peerId) {
    for (final token in _peerTokens[peerId]?.toList() ?? <SyncCancelToken>[]) {
      token.cancel();
    }
  }

  Future<SyncEventReceipt> receiveLan({
    required WallpaperSyncEvent event,
    required String sourceLabel,
    required SyncBlobDownloader downloadBlob,
  }) => tasks.run((token) async {
    final id = 'in-${event.eventId}';
    registerToken(id, token);
    (_peerTokens[event.originDeviceId] ??= {}).add(token);
    try {
      return await receiver.handleEvent(
        event: event,
        transport: SyncTransportKind.lan,
        sourceLabel: sourceLabel,
        cancelToken: token,
        downloadBlob: downloadBlob,
      );
    } finally {
      unregisterToken(id);
      _peerTokens[event.originDeviceId]?.remove(token);
    }
  }, serial: true);

  Future<CloudPollOutcome> pollCloud({int waitSeconds = 0}) {
    final stopwatch = Stopwatch()..start();
    final transport = cloud;
    if (transport == null ||
        !transport.available ||
        !canReceive() ||
        _pollingCloud) {
      return Future.value(CloudPollOutcome.skipped(stopwatch.elapsed));
    }
    _pollingCloud = true;
    final scope = transport.accountScope;
    return tasks
        .run((pollToken) async {
          void checkOuter() {
            pollToken.throwIfCancelled();
            if (!canReceive() ||
                !transport.available ||
                transport.accountScope != scope) {
              throw const SyncCancelledException('sync_admission_changed');
            }
          }

          registerToken('cloud-poll', pollToken);
          var receivedAny = false;
          var pausedForWifi = false;
          try {
            final attempted = <String>{};
            // Step 1 (serial): process existing durable inbox & inspect capacity.
            final prep = await tasks.run((serialToken) async {
              void checkpoint() {
                pollToken.throwIfCancelled();
                serialToken.throwIfCancelled();
                if (!canReceive() ||
                    !transport.available ||
                    transport.accountScope != scope) {
                  throw const SyncCancelledException('sync_admission_changed');
                }
              }

              checkpoint();
              if (state().cloudInboxScope != scope) {
                await persistInbox(scope: scope, cursor: 0, entries: const []);
                checkpoint();
              }
              await _coalescePendingLiveDesktop(transport, scope, checkpoint);
              if (await _processPending(
                transport,
                scope,
                serialToken,
                checkpoint,
                attempted,
              )) {
                pausedForWifi = true;
              }
              checkpoint();
              final snapshot = state();
              final capacity =
                  maxCloudInboxEntries - snapshot.cloudInbox.length;
              return (
                cursor: snapshot.cloudEventCursor,
                capacity: capacity,
                pageWait: snapshot.cloudInbox.isEmpty ? waitSeconds : 0,
              );
            }, serial: true);

            // Step 2 (non-serial): execute long-poll HTTP wait outside the serial
            // lock so incoming LAN sync requests are never stalled for 20s.
            CloudEventPollResult? initialPage;
            if (prep.capacity > 0) {
              checkOuter();
              initialPage = await transport.pollEvents(
                cursor: prep.cursor,
                limit: prep.capacity,
                waitSeconds: prep.pageWait,
                cancelToken: pollToken,
              );
              checkOuter();
            }

            // Step 3 (serial): atomically persist fetched events and process inbox.
            await tasks.run((serialToken) async {
              void checkpoint() {
                pollToken.throwIfCancelled();
                serialToken.throwIfCancelled();
                if (!canReceive() ||
                    !transport.available ||
                    transport.accountScope != scope) {
                  throw const SyncCancelledException('sync_admission_changed');
                }
              }

              checkpoint();
              if (state().cloudInboxScope != scope) {
                await persistInbox(scope: scope, cursor: 0, entries: const []);
                checkpoint();
              }

              Future<bool> absorbPage(CloudEventPollResult result) async {
                if (result.events.isNotEmpty ||
                    result.rejectedReceipts.isNotEmpty) {
                  receivedAny = true;
                }
                final snapshot = state();
                final pending = [...snapshot.cloudInbox];
                final ids = pending.map((entry) => entry.eventId).toSet();
                for (final event in result.events) {
                  if (ids.add(event.eventId)) {
                    pending.add(CloudInboxEntry(event: event));
                  }
                }
                for (final receipt in result.rejectedReceipts) {
                  if (ids.add(receipt.eventId)) {
                    pending.add(CloudInboxEntry(receipt: receipt));
                  }
                }
                if (pending.length > maxCloudInboxEntries) {
                  throw const FormatException('Cloud inbox exceeds capacity');
                }
                final nextCursor = result.cursor > snapshot.cloudEventCursor
                    ? result.cursor
                    : snapshot.cloudEventCursor;
                final changed =
                    nextCursor != snapshot.cloudEventCursor ||
                    pending.length != snapshot.cloudInbox.length ||
                    snapshot.cloudInboxScope != scope;
                if (changed) {
                  await persistInbox(
                    scope: scope,
                    cursor: nextCursor,
                    entries: List.unmodifiable(pending),
                  );
                  checkpoint();
                }
                return result.hasMore;
              }

              var hasMore = false;
              if (initialPage != null) {
                hasMore = await absorbPage(initialPage);
              }
              for (
                var page = 1;
                hasMore && page < maxPollPagesPerCycle;
                page++
              ) {
                final snapshot = state();
                final capacity =
                    maxCloudInboxEntries - snapshot.cloudInbox.length;
                if (capacity <= 0) break;
                final result = await transport.pollEvents(
                  cursor: snapshot.cloudEventCursor,
                  limit: capacity,
                  waitSeconds: 0,
                  cancelToken: serialToken,
                );
                checkpoint();
                hasMore = await absorbPage(result);
              }

              await _coalescePendingLiveDesktop(transport, scope, checkpoint);
              if (await _processPending(
                transport,
                scope,
                serialToken,
                checkpoint,
                attempted,
              )) {
                pausedForWifi = true;
              }
            }, serial: true);

            return CloudPollOutcome(
              receivedEvents: receivedAny,
              pausedForWifi: pausedForWifi,
              elapsed: stopwatch.elapsed,
            );
          } finally {
            unregisterToken('cloud-poll');
          }
        }, serial: false)
        .whenComplete(() {
          _pollingCloud = false;
        });
  }

  /// Coalesces multiple pending liveDesktop events in the durable inbox so only
  /// the single newest liveDesktop event downloads blobs and touches the OS
  /// desktop. Older superseded liveDesktop events get an immediate terminal
  /// skippedSuperseded receipt and ACK without downloading blobs.
  Future<void> _coalescePendingLiveDesktop(
    WallpaperSyncCloudTransport transport,
    String scope,
    void Function() checkpoint,
  ) async {
    final snapshot = state();
    final inbox = snapshot.cloudInbox;
    final liveIndices = <int>[];
    for (var i = 0; i < inbox.length; i++) {
      final entry = inbox[i];
      if (entry.receipt == null &&
          entry.event != null &&
          entry.event!.intent == WallpaperSyncIntent.liveDesktop) {
        liveIndices.add(i);
      }
    }
    if (liveIndices.length < 2) return;

    var winnerIdx = liveIndices.first;
    for (final idx in liveIndices.skip(1)) {
      final candidate = inbox[idx].event!;
      final currentWinner = inbox[winnerIdx].event!;
      if (!candidate.sentAtUtc.isBefore(currentWinner.sentAtUtc)) {
        winnerIdx = idx;
      }
    }

    final updated = List<CloudInboxEntry>.of(inbox);
    final supersededIds = <String>[];
    final now = _clock().toUtc();
    for (final idx in liveIndices) {
      if (idx == winnerIdx) continue;
      final event = inbox[idx].event!;
      supersededIds.add(event.eventId);
      updated[idx] = inbox[idx].completed(
        SyncEventReceipt(
          eventId: event.eventId,
          deviceId: transport.auth.deviceId,
          transferState: SyncTransferPhase.reusedLocal,
          reusedLocalAsset: true,
          applyState: SyncApplyPhase.skippedSuperseded,
          reason: 'coalesced_superseded',
          updatedAtUtc: now,
        ),
      );
    }
    checkpoint();
    await persistInbox(
      scope: scope,
      cursor: snapshot.cloudEventCursor,
      entries: List.unmodifiable(updated),
    );
    for (final id in supersededIds) {
      checkpoint();
      await markEventProcessed?.call(id);
    }
  }

  /// Processes pending inbox entries. Returns `true` if any blob download was
  /// quietly paused by the Wi-Fi-only policy.
  Future<bool> _processPending(
    WallpaperSyncCloudTransport transport,
    String scope,
    SyncCancelToken token,
    void Function() checkpoint,
    Set<String> attempted,
  ) async {
    var pausedForWifi = false;
    for (final original in state().cloudInbox.toList()) {
      checkpoint();
      if (!attempted.add(original.eventId)) continue;
      var entry = original;
      final id = 'in-${entry.eventId}';
      registerToken(id, token);
      Object? downloadError;
      try {
        if (entry.receipt == null) {
          final originId = entry.event!.originDeviceId;
          final receipt = await receiver.handleEvent(
            event: entry.event!,
            transport: SyncTransportKind.cloud,
            sourceLabel:
                resolveSourceLabel?.call(originId) ?? 'Cloud ($originId)',
            cancelToken: token,
            checkAdmission: checkpoint,
            downloadBlob: (item, sink, progress, ct) async {
              try {
                // Tier 1 (Torrent-style): try online P2P peers before touching
                // external CDNs, BYOS, or official Still Cloud relay.
                if (tryDownloadFromPeers != null) {
                  final fetchedFromPeer = await tryDownloadFromPeers!(
                    item,
                    sink,
                    progress,
                    ct,
                  );
                  if (fetchedFromPeer) return;
                }
                await checkCloudDownloadPolicy?.call();
                onWifiPaused?.call(false);
                final fetcher =
                    downloadPublicSourceUri ?? _downloadFromPublicSourceUri;
                final directUri =
                    item.metadata.effectiveDirectDownloadUri ??
                    item.metadata.sourceUri;
                if (!item.blobUploaded) {
                  if (directUri == null || directUri.isEmpty) {
                    throw const CloudTransportException(
                      'remote_source_unavailable',
                      statusCode: 404,
                      message: 'Synced wallpaper record has no remote source URL to re-fetch locally.',
                    );
                  }
                  await fetcher(
                    uriRaw: directUri,
                    sink: sink,
                    onProgress: progress,
                    cancelToken: ct,
                  );
                  return;
                }
                final byos =
                    byosConfigProvider?.call() ?? const ByosStorageConfig();
                if (item.blobStorage == 'byos' && item.e2ee != null) {
                  if (!byos.enabled) {
                    throw const ByosStorageException(
                      'byos_storage_not_configured',
                      message: 'Sender stored this local wallpaper in custom WebDAV/S3 storage. Configure the same storage in Settings to download it.',
                    );
                  }
                  final byosClient = ByosBlobStorageClient(config: byos);
                  try {
                    await _downloadAndDecryptBlob(
                      item: item,
                      sink: sink,
                      passphrase: byos.e2eePassphrase,
                      tempDirectory: tempDirectory,
                      fetchCiphertext: (encSink) => byosClient.downloadBlob(
                        sha256: item.e2ee!.cipherSha256,
                        sink: encSink,
                        onProgress: progress,
                        cancelToken: ct,
                      ),
                    );
                  } finally {
                    byosClient.close(force: false);
                  }
                  return;
                }
                if (item.blobStorage == 'r2_relay' && item.e2ee != null) {
                  await _downloadAndDecryptBlob(
                    item: item,
                    sink: sink,
                    passphrase: byos.e2eePassphrase,
                    tempDirectory: tempDirectory,
                    fetchCiphertext: (encSink) =>
                        transport.downloadPresignedBlob(
                          sha256: item.e2ee!.cipherSha256,
                          sink: encSink,
                          onProgress: progress,
                          cancelToken: ct,
                        ),
                  );
                  return;
                }
                if ((!item.blobUploaded || !transport.blobRelaySupported) &&
                    directUri != null &&
                    directUri.isNotEmpty) {
                  await fetcher(
                    uriRaw: directUri,
                    sink: sink,
                    onProgress: progress,
                    cancelToken: ct,
                  );
                  return;
                }
                await transport.downloadBlob(
                  sha256: item.sha256,
                  sink: sink,
                  onProgress: progress,
                  cancelToken: ct,
                );
              } on Object catch (error) {
                downloadError = error;
                rethrow;
              }
            },
          );
          checkpoint();
          if (!isTerminalSyncReceipt(receipt)) {
            onError?.call(receipt.reason);
            final failure = downloadError;
            final isPermanent =
                failure is FormatException ||
                (failure is CloudTransportException &&
                    (failure.statusCode == HttpStatus.notFound ||
                        failure.statusCode == HttpStatus.gone)) ||
                (failure is SyncE2eeException &&
                    failure.code != 'e2ee_passphrase_required' &&
                    failure.code != 'e2ee_passphrase_invalid') ||
                entry.failureAttempts + 1 >= maxCloudInboxFailureAttempts;
            if (!isPermanent) {
              await _replace(scope, entry.withFailureAttempt());
              checkpoint();
              continue;
            }
            final terminal = SyncEventReceipt(
              eventId: entry.eventId,
              deviceId: transport.auth.deviceId,
              transferState: SyncTransferPhase.cancelled,
              reusedLocalAsset: false,
              applyState: SyncApplyPhase.skippedSuperseded,
              reason: receipt.reason ?? 'delivery_failed',
              updatedAtUtc: _clock().toUtc(),
            );
            entry = entry.completed(terminal);
          } else {
            entry = entry.completed(receipt);
          }
          await _replace(scope, entry);
          checkpoint();
        }
        await transport.ackEvent(entry.receipt!, cancelToken: token);
        checkpoint();
        await _remove(scope, entry.eventId);
      } on WifiRequired {
        pausedForWifi = true;
        onWifiPaused?.call(true);
        // Leave entry durably in cloudInbox to auto-resume on Wi-Fi.
      } on SyncCancelledException {
        rethrow;
      } on Object catch (error) {
        onError?.call(error.toString());
        // Failed ACK remains durable so later polls retry without re-applying.
        checkpoint();
      } finally {
        unregisterToken(id);
      }
    }
    return pausedForWifi;
  }

  Future<void> _replace(String scope, CloudInboxEntry entry) {
    final snapshot = state();
    return persistInbox(
      scope: snapshot.cloudInboxScope ?? scope,
      cursor: snapshot.cloudEventCursor,
      entries: List.unmodifiable(
        snapshot.cloudInbox.map(
          (old) => old.eventId == entry.eventId ? entry : old,
        ),
      ),
    );
  }

  Future<void> _remove(String scope, String eventId) {
    final snapshot = state();
    return persistInbox(
      scope: snapshot.cloudInboxScope ?? scope,
      cursor: snapshot.cloudEventCursor,
      entries: List.unmodifiable(
        snapshot.cloudInbox.where((entry) => entry.eventId != eventId),
      ),
    );
  }
}

Future<void> _downloadAndDecryptBlob({
  required SyncWallpaperItem item,
  required IOSink sink,
  required String? passphrase,
  required String? tempDirectory,
  required Future<void> Function(IOSink encSink) fetchCiphertext,
}) async {
  final envelope = item.e2ee!;
  final baseDir = tempDirectory != null
      ? Directory(tempDirectory)
      : Directory.systemTemp;
  await baseDir.create(recursive: true);
  final encFile = File(
    '${baseDir.path}${Platform.pathSeparator}'
    'sync-dec-${envelope.cipherSha256.substring(0, 12)}-${DateTime.now().microsecondsSinceEpoch}.enc',
  );
  final encSink = encFile.openWrite();
  var closed = false;
  try {
    await fetchCiphertext(encSink);
    await encSink.flush();
    await encSink.close();
    closed = true;
    final encryptedBytes = await encFile.readAsBytes();
    final plaintext = await decryptBytesFromRelayAsync(
      encryptedBytes: encryptedBytes,
      plaintextSha256: item.sha256,
      envelope: envelope,
      passphrase: passphrase,
    );
    sink.add(plaintext);
  } finally {
    if (!closed) {
      try {
        await encSink.close();
      } on Object {
        // Ignore close error on abort.
      }
    }
    if (await encFile.exists()) {
      try {
        await encFile.delete();
      } on Object {
        // Ignore cleanup failure.
      }
    }
  }
}

bool _isBlockedPrivateAddress(InternetAddress address) =>
    isBlockedPrivateIpAddress(address);

Future<Uri> _validatePublicHttpsUri(Uri uri) async {
  if (uri.scheme.toLowerCase() != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw const FormatException('Only public HTTPS source URLs may be fetched');
  }
  final lowerHost = uri.host.toLowerCase();
  if (lowerHost == 'localhost' || lowerHost.endsWith('.local')) {
    throw const FormatException('Private network source URLs are not allowed');
  }
  final parsedIp = InternetAddress.tryParse(uri.host);
  if (parsedIp != null) {
    if (_isBlockedPrivateAddress(parsedIp)) {
      throw const FormatException('Private IP source URLs are not allowed');
    }
    return uri;
  }
  final addresses = await InternetAddress.lookup(uri.host);
  if (addresses.isEmpty || addresses.any(_isBlockedPrivateAddress)) {
    throw const FormatException(
      'Source URL resolved to a private or unreachable address',
    );
  }
  return uri;
}

Future<void> _downloadFromPublicSourceUri({
  required String uriRaw,
  required IOSink sink,
  required void Function(int received, int total) onProgress,
  required SyncCancelToken cancelToken,
}) async {
  var current = await _validatePublicHttpsUri(Uri.parse(uriRaw));
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 30);
  final removeCancelListener = cancelToken.onCancel(
    () => client.close(force: true),
  );
  try {
    for (var redirects = 0; redirects < 5; redirects++) {
      cancelToken.throwIfCancelled();
      final request = await client.getUrl(current);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, 'Still-WallpaperSync/1');
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode >= 300 &&
          response.statusCode < 400 &&
          response.headers.value(HttpHeaders.locationHeader) != null) {
        await response.drain<void>();
        final next = current.resolve(
          response.headers.value(HttpHeaders.locationHeader)!,
        );
        current = await _validatePublicHttpsUri(next);
        continue;
      }
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw CloudTransportException(
          'source_refetch_failed',
          statusCode: response.statusCode,
        );
      }
      final total = response.contentLength > 0 ? response.contentLength : 0;
      if (total > maxSyncedWallpaperBytes) {
        await response.drain<void>();
        throw const FormatException('Remote wallpaper exceeds 25 MiB limit');
      }
      var received = 0;
      await for (final chunk in response.timeout(const Duration(seconds: 30))) {
        cancelToken.throwIfCancelled();
        received += chunk.length;
        if (received > maxSyncedWallpaperBytes) {
          throw const FormatException('Remote wallpaper exceeds 25 MiB limit');
        }
        sink.add(chunk);
        onProgress(received, total);
      }
      return;
    }
    throw const FormatException('Too many redirects while fetching source URL');
  } finally {
    removeCancelListener();
    client.close(force: false);
  }
}
