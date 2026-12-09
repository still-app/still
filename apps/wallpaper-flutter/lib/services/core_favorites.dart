import '../models/asset_identity.dart';
import 'core_bridge.dart';

class CoreFavorites {
  CoreFavorites(this.bridge);
  static const _legacyMigrationSettingKey =
      'migration.legacy_state_favorites_v1';

  final CoreBridge bridge;
  Future<void> _tail = Future<void>.value();
  bool ready = false;

  Future<void> get pending => _tail;

  Future<void> set(String id, bool favorite) {
    final write = _tail.then(
      (_) => bridge.request('set_favorite', {
        'asset_id': id,
        'favorite': favorite,
      }),
    );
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
    final rows = await bridge.request('import_favorites', {
      'asset_ids': importIds,
    });
    if (rows is! List) throw const FormatException('Invalid core favorites');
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
        if ((value as Map)['deleted_at'] == null) value['asset_id']! as String,
    };
    ready = true;
    return result;
  }
}
