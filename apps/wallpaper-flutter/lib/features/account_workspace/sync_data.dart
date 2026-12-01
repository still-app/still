import '../../services/sync_coordinator.dart';
import '../../services/sync_service.dart';

/// Domain projections own metadata and durable application commits. The account
/// owns the replication lifecycle, protocol and selected categories.
abstract interface class AccountSyncData {
  Future<List<SyncEntity>> readSnapshot();
  Future<void> applyRemote(RemoteSyncChange change);
  Future<void> persistRemote();
}
