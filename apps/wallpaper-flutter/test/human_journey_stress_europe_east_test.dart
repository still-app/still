import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/human_journey_stress_runner.dart';

void main() {
  testWidgets(
    'human journey stress test (ru/pt/it): navigation pages render cleanly without RenderFlex overflow',
    (tester) async {
      await runHumanJourneyScenarios(tester, const [
        ('ru', Size(960, 680), 1.0, Brightness.dark),
        ('pt', Size(1280, 720), 1.0, Brightness.dark),
        ('it', Size(1280, 720), 1.0, Brightness.light),
      ]);
    },
  );
}
