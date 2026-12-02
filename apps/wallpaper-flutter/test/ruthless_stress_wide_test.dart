import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ruthless_stress_runner.dart';

void main() {
  testWidgets(
    'zero layout crashes or overflows at 900x640 @ 1.4x across DE/RU/AR/EN/ZH',
    (tester) async {
      await runRuthlessLayoutSweep(tester, const [Size(900, 640)]);
    },
  );
}
