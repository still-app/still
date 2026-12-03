import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/human_journey_stress_runner.dart';

void main() {
  testWidgets(
    'human journey stress test (de/fr/es): navigation pages render cleanly without RenderFlex overflow',
    (tester) async {
      await runHumanJourneyScenarios(tester, const [
        ('de', Size(960, 680), 1.0, Brightness.light),
        ('fr', Size(1024, 700), 1.0, Brightness.light),
        ('es', Size(1024, 700), 1.0, Brightness.dark),
      ]);
    },
  );
}
