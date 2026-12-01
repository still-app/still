import '../models/asset_identity.dart';
import 'core_bridge.dart';

/// Persists hidden/banned wallpaper state in Rust SQLite (schema v11) as the
/// single source of truth so both the Flutter gallery and Rust background
/// automation planner exclude hidden assets consistently.
class CoreHiddenAssets {
  CoreHiddenAssets(this.bridge);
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
    final rows = await bridge.request('import_hidden_assets', {
      'asset_ids': previous.where(isCoreAssetId).toList(),
    });
    if (rows is! List) throw const FormatException('Invalid core hidden list');
    final result = <String>{
      ...previous.where((id) => !isCoreAssetId(id)),
      for (final value in rows)
        if (value is String) value,
    };
    ready = true;
    return result;
  }
}
