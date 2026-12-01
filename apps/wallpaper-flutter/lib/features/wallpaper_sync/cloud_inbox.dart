import 'models.dart';

const maxCloudInboxEntries = 200;

/// A fetched event is durable before its server cursor advances. A terminal
/// receipt is durable before ACK, so retrying an ACK never repeats native work.
class CloudInboxEntry {
  const CloudInboxEntry({this.event, this.receipt})
    : assert(event != null || receipt != null);

  final WallpaperSyncEvent? event;
  final SyncEventReceipt? receipt;
  String get eventId => event?.eventId ?? receipt!.eventId;

  CloudInboxEntry completed(SyncEventReceipt value) =>
      CloudInboxEntry(event: event, receipt: value);

  factory CloudInboxEntry.fromJson(
    Map<String, Object?> json,
  ) => CloudInboxEntry(
    event: json['event'] == null
        ? null
        : WallpaperSyncEvent.fromJson(requireSyncMap(json['event'], 'event')),
    receipt: json['receipt'] == null
        ? null
        : SyncEventReceipt.fromJson(requireSyncMap(json['receipt'], 'receipt')),
  );

  Map<String, Object?> toJson() => {
    if (event != null) 'event': event!.toJson(),
    if (receipt != null) 'receipt': receipt!.toJson(),
  };
}

bool isTerminalSyncReceipt(SyncEventReceipt receipt) =>
    receipt.transferState != SyncTransferPhase.failed &&
    !(receipt.transferState == SyncTransferPhase.cancelled &&
        receipt.applyState != SyncApplyPhase.skippedSuperseded);
