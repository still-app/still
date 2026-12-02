import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/human_journey_stress_runner.dart';

void main() {
  testWidgets(
    'human journey stress test (ar/ja/ko/zh_Hant): RTL and CJK navigation pages render cleanly without RenderFlex overflow',
    (tester) async {
      await runHumanJourneyScenarios(tester, const [
        ('ar', Size(1280, 720), 1.0, Brightness.light),
        ('ar', Size(800, 600), 1.0, Brightness.dark),
        ('ja', Size(1280, 720), 2.0, Brightness.light),
        ('ko', Size(1280, 720), 1.0, Brightness.light),
        ('zh_Hant', Size(1280, 720), 1.0, Brightness.dark),
      ]);
    },
  );
}
