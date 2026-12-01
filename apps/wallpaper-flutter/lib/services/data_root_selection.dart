import 'dart:io';

import '../platform/portable_paths.dart';
import '../platform/private_storage.dart';
import 'core_bridge.dart';

/// Root choice changes markers in several profiles. Acquire all physical roots
/// in a stable order before touching any marker, including an inactive profile.
Future<void> rememberCoordinatedDataRoot(
  String selectedRoot,
  Iterable<String> alternatives, {
  RootLeaseBridge Function(PortablePaths paths)? leaseFor,
}) async {
  await ensurePrivateDirectory(selectedRoot, restrictExisting: false);
  final roots = <String, String>{};
  for (final path in [selectedRoot, ...alternatives]) {
    final directory = Directory(path);
    if (!await directory.exists()) continue;
    final resolved = await directory.resolveSymbolicLinks();
    roots[Platform.isWindows ? resolved.toLowerCase() : resolved] = resolved;
  }
  final keys = roots.keys.toList()..sort();
  Future<void> acquire(int index) async {
    if (index == keys.length) {
      await rememberDataRoot(selectedRoot, roots.values);
      return;
    }
    final paths = PortablePaths.discover(root: roots[keys[index]]!);
    final bridge =
        leaseFor?.call(paths) ?? NativeCoreBridge.discover(paths: paths);
    await bridge.withExclusiveRootLease(() => acquire(index + 1));
  }

  await acquire(0);
}
