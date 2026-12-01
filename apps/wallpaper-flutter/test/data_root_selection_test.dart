import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/data_root_selection.dart';

class Lease implements RootLeaseBridge {
  Lease(this.path, this.held, this.fail);
  final String path;
  final List<String> held;
  final bool fail;
  @override
  Future<T> withExclusiveRootLease<T>(Future<T> Function() action) async {
    if (fail) throw StateError('The profile is in use');
    held.add(path);
    try {
      return await action();
    } finally {
      held.remove(path);
    }
  }
}

void main() {
  test('root selection holds both profiles and aborts without marker writes if either is busy', () async {
    final scratch = await Directory.systemTemp.createTemp(
      'still-root-selection-',
    );
    addTearDown(() => scratch.delete(recursive: true));
    final roots = [
      Directory('${scratch.path}/b'),
      Directory('${scratch.path}/a'),
    ];
    for (final root in roots) {
      await root.create();
    }
    final held = <String>[];
    var busy = true;
    final operations = <String>[];
    Future<void> remember() => rememberCoordinatedDataRoot(
      roots.first.path,
      roots.map((root) => root.path),
      leaseFor: (paths) {
        operations.add(paths.root);
        if (!busy && operations.length == 2) expect(held, hasLength(1));
        return Lease(paths.root, held, busy && paths.root.endsWith('b'));
      },
    );
    await expectLater(remember(), throwsStateError);
    expect(held, isEmpty);
    for (final root in roots) {
      expect(await File('${root.path}/active-root.json').exists(), false);
    }
    busy = false;
    operations.clear();
    await remember();
    expect(operations.first, endsWith('a'));
    expect(held, isEmpty);
    expect(await File('${roots.first.path}/active-root.json').exists(), true);
    expect(await File('${roots.last.path}/active-root.json').exists(), false);
  });
}
