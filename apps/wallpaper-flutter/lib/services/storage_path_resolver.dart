import '../platform/portable_paths.dart';
import 'core_bridge.dart';

/// Platform defaults and profile identity are resolved by the shared Rust core.
Future<PortablePaths> resolveStoragePaths({String? root, String? mode}) async {
  final value = await NativeCoreBridge.resolveStoragePaths(
    root: root,
    mode: mode,
  );
  final layout = value['layout'];
  if (layout is! Map) throw const FormatException('Missing storage layout');
  return PortablePaths.fromStorageLayout(Map<String, Object?>.from(layout));
}
