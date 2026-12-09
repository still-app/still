import 'models.dart';

const maxCloudInboxEntries = 200;
const maxCloudInboxFailureAttempts = 5;

/// A fetched event is durable before its server cursor advances. A terminal
/// receipt is durable before ACK, so retrying an ACK never repeats native work.
class CloudInboxEntry {
  const CloudInboxEntry({this.event, this.receipt, this.failureAttempts = 0})
    : assert(event != null || receipt != null);

  final WallpaperSyncEvent? event;
  final SyncEventReceipt? receipt;
  final int failureAttempts;
  String get eventId => event?.eventId ?? receipt!.eventId;

  CloudInboxEntry completed(SyncEventReceipt value) =>
      CloudInboxEntry(event: event, receipt: value);

  CloudInboxEntry withFailureAttempt() => CloudInboxEntry(
    event: event,
    receipt: receipt,
    failureAttempts: failureAttempts + 1,
  );

  factory CloudInboxEntry.fromJson(
    Map<String, Object?> json,
  ) => CloudInboxEntry(
    event: json['event'] == null
        ? null
        : WallpaperSyncEvent.fromJson(requireSyncMap(json['event'], 'event')),
    receipt: json['receipt'] == null
        ? null
        : SyncEventReceipt.fromJson(requireSyncMap(json['receipt'], 'receipt')),
    failureAttempts: optionalSyncInt(json['failureAttempts']) ?? 0,
  );

  Map<String, Object?> toJson() => {
    if (event != null) 'event': event!.toJson(),
    if (receipt != null) 'receipt': receipt!.toJson(),
    if (failureAttempts > 0) 'failureAttempts': failureAttempts,
  };
}

bool isTerminalSyncReceipt(SyncEventReceipt receipt) =>
    receipt.transferState != SyncTransferPhase.failed &&
    !(receipt.transferState == SyncTransferPhase.cancelled &&
        receipt.applyState != SyncApplyPhase.skippedSuperseded);
