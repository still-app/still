import '../models/asset_identity.dart';
import 'core_bridge.dart';

/// Persists hidden/banned wallpaper state in Rust SQLite (schema v11) as the
/// single source of truth so both the Flutter gallery and Rust background
/// automation planner exclude hidden assets consistently.
class CoreHiddenAssets {
  CoreHiddenAssets(this.bridge);
  static const _legacyMigrationSettingKey = 'migration.legacy_state_hidden_v1';

  final CoreBridge bridge;
  Future<void> _tail = Future<void>.value();
  bool ready = false;

  Future<void> get pending => _tail;

  Future<void> set(String id, bool hidden) {
    final write = _tail.then(
      (_) => bridge.request('set_asset_hidden', {
        'asset_id': id,
        'hidden': hidden,
      }),
    );
    _tail = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write.then<void>((_) {});
  }

  Future<void> clear() {
    final write = _tail.then((_) => bridge.request('clear_hidden_assets'));
    _tail = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write.then<void>((_) {});
  }

  Future<Set<String>> restore(Set<String> previous) async {
    await pending;
    var migrated = ready;
    if (!migrated) {
      try {
        migrated =
            await bridge.request('get_setting', const {
              'key': _legacyMigrationSettingKey,
            }) ==
            'done';
      } catch (_) {
        // Minimal test bridges without settings RPC migrate on first restore only.
      }
    }
    final importIds = migrated
        ? const <String>[]
        : previous.where(isCoreAssetId).toList(growable: false);
    final rows = await bridge.request('import_hidden_assets', {
      'asset_ids': importIds,
    });
    if (rows is! List) throw const FormatException('Invalid core hidden list');
    if (!migrated) {
      try {
        await bridge.request('set_setting', const {
          'key': _legacyMigrationSettingKey,
          'value': 'done',
        });
      } catch (_) {
        // Minimal test bridges without settings RPC still mark ready below.
      }
    }
    final result = <String>{
      ...previous.where((id) => !isCoreAssetId(id)),
      for (final value in rows)
        if (value is String) value,
    };
    ready = true;
    return result;
  }
}
