import 'package:flutter/foundation.dart';

import '../../services/cloud_billing.dart';
import '../../services/sync_service.dart';
import 'session.dart';

/// Account administration uses the same admitted session as replication.
final class AccountCloudTools extends ChangeNotifier {
  AccountCloudTools({required this.session, this.onNotice});
  final AccountSession session;
  final void Function(String, Map<String, Object?>)? onNotice;
  List<SyncDevice> allDevices = const [];
  List<SyncDevice> devices = const [];
  String? devicesError, accountError, accountNotice, billingError;
  CloudBillingStatus? billing;
  String? _operation, _revoking;
  bool _disposed = false;
  bool get accountBusy => _operation == 'account' || _operation == 'billing';
  bool get devicesBusy => _operation == 'devices';
  bool revoking(String id) => _revoking == id;
  String? get currentDeviceId => switch (session.service) {
    final SyncDataService transport => transport.deviceId,
    _ => null,
  };

  void _setDevices(List<SyncDevice> value) {
    allDevices = List.unmodifiable(value);
    devices = List.unmodifiable(
      value.where((device) => !device.revoked).toList()
        ..sort((a, b) => b.lastSeenAt.compareTo(a.lastSeenAt)),
    );
  }

  void changed() {
    if (!_disposed) notifyListeners();
  }

  Future<bool> _run(
    String scope,
    String event,
    Future<void> Function() action,
  ) async {
    if (!session.accepting || session.busy || !session.signedIn) return false;
    _operation = scope;
    switch (scope) {
      case 'devices':
        devicesError = null;
      case 'billing':
        billingError = null;
      default:
        accountError = null;
        accountNotice = null;
    }
    changed();
    try {
      await session.run(action);
      return true;
    } catch (failure) {
      final code = failure is SyncServiceException ? failure.code : event;
      switch (scope) {
        case 'devices':
          devicesError = code;
        case 'billing':
          billingError = code;
        default:
          accountError = code;
      }
      session.reauthorize(failure);
      session.onError(event, failure);
      return false;
    } finally {
      _operation = null;
      session.changed();
      changed();
    }
  }

  Future<void> initialize() async {
    if (!session.signedIn || !session.accepting || session.busy) return;
    await session.run(() async {
      final service = session.service;
      if (service is SyncDataService) {
        try {
          _setDevices(
            service is PortableOidcSyncService
                ? await service.reconcileDevices()
                : await service.listDevices(),
          );
          devicesError = null;
        } catch (failure) {
          devicesError = failure is SyncServiceException
              ? failure.code
              : 'device_list_failed';
          session.reauthorize(failure);
        }
      }
      if (session.signedIn && service is CloudBilling) {
        try {
          billing = await (service as CloudBilling).billingStatus();
          billingError = null;
        } catch (_) {
          /* Optional billing discovery never blocks local use. */
        }
      }
    });
    changed();
  }

  Future<void> refreshDevices() async {
    final service = session.service;
    if (service is! SyncDataService) return;
    await _run('devices', 'device_list_failed', () async {
      _setDevices(
        service is PortableOidcSyncService
            ? await service.reconcileDevices()
            : await service.listDevices(),
      );
    });
  }

  Future<bool> revoke(String id) async {
    final service = session.service;
    if (service is! SyncDataService ||
        id == service.deviceId ||
        !devices.any((device) => device.id == id) ||
        _revoking != null)
      return false;
    _revoking = id;
    try {
      return await _run('devices', 'device_revoke_failed', () async {
        await service.revokeDevice(id);
        final updated = [
          for (final d in allDevices)
            if (d.id == id)
              SyncDevice(
                id: d.id,
                name: d.name,
                platform: d.platform,
                clientVersion: d.clientVersion,
                lastSeenAt: d.lastSeenAt,
                revoked: true,
                p2pMetadata: d.p2pMetadata,
              )
            else
              d,
        ];
        _setDevices(updated);
      });
    } finally {
      _revoking = null;
      changed();
    }
  }

  Future<void> export() async {
    final service = session.service;
    if (service is! AccountDataSyncService) return;
    await _run('account', 'account_export_failed', () async {
      final result = await service.exportAccountData();
      accountNotice = result.path;
      onNotice?.call('account_export_created', {
        'bytes': result.bytes,
        'changes': result.changeCount,
      });
    });
  }

  Future<bool> delete() async {
    final service = session.service;
    if (service is! AccountDataSyncService) return false;
    return _run('account', 'account_delete_failed', () async {
      await service.deleteCloudAccount();
      try {
        await session.coordinator?.resetAccountState();
      } catch (failure) {
        session.onError('account_journal_reset_failed', failure);
      }
      session.account = null;
      clear();
      accountNotice = 'deleted';
    });
  }

  Future<bool> billingOperation({
    bool refresh = false,
    bool manage = false,
    bool silent = false,
  }) async {
    final service = session.service;
    if (service is! CloudBilling) return false;
    if (silent) {
      if (!session.accepting || session.busy || !session.signedIn) return false;
      final expectedAccountId = session.account?.accountId;
      try {
        final provider = service as CloudBilling;
        await provider.refreshAccount();
        if (_disposed ||
            !session.accepting ||
            !session.signedIn ||
            session.account?.accountId != expectedAccountId) {
          return false;
        }
        final restored = await service.restoreSession();
        if (_disposed ||
            !session.accepting ||
            !session.signedIn ||
            restored?.accountId != expectedAccountId) {
          return false;
        }
        final nextBilling = await provider.billingStatus();
        if (_disposed ||
            !session.accepting ||
            !session.signedIn ||
            session.account?.accountId != expectedAccountId) {
          return false;
        }
        session.account = restored;
        billing = nextBilling;
        billingError = null;
        session.changed();
        changed();
        return true;
      } on Object {
        return false;
      }
    }
    return _run('billing', 'billing_unavailable', () async {
      final provider = service as CloudBilling;
      if (refresh) {
        await provider.refreshAccount();
        session.account = await service.restoreSession();
        billing = session.signedIn ? await provider.billingStatus() : null;
      } else if (manage) {
        await provider.openBillingPortal();
      } else {
        await provider.openCheckout();
      }
    });
  }

  void clear() {
    allDevices = const [];
    devices = const [];
    devicesError = null;
    _revoking = null;
    billing = null;
    billingError = null;
    accountError = null;
    accountNotice = null;
    changed();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
