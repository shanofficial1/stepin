import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/motion/step_detector.dart';

import '../../fixtures/step_detection_replay.dart';

void main() {
  for (final periods in [
    [600],
    [540, 540],
    [420, 420],
    [1000, 1060],
  ]) {
    test('counts isolated translation immediately for $periods', () {
      final detector = StepDetector(experimentalRevision4: true);
      final gait = walking('synthetic motion', periods, horizontal: 1.1);
      final decisions = <StepDecision>[];
      for (final frame in gait.frames) {
        if (detector.add(
              frame.time,
              vertical: frame.vertical,
              horizontal: frame.horizontal,
            )
            case final result?) {
          decisions.add(result);
        }
      }
      expect(detector.acceptedCount, periods.length);
      expect(
        decisions
            .where((decision) => decision.outcome == StepOutcome.accepted)
            .every((decision) => decision.latencyNanos <= 220000000),
        isTrue,
      );
    });
  }

  test('a gap rejects an incomplete pulse and retires its state', () {
    final detector = StepDetector(
      experimentalRevision4: true,
      collectDiagnostics: true,
    );
    const start = 1000000000;
    detector.add(start, vertical: 0, horizontal: 0);
    detector.add(start + 20000000, vertical: 0, horizontal: 0);
    detector.add(start + 40000000, vertical: 4, horizontal: 1);
    expect(detector.pendingCount, 1);
    expect(detector.add(start + 40000000, vertical: 9, horizontal: 1), isNull);
    expect(detector.inputStage, StepInputStage.discarded);
    final failure = detector.add(start + 300000000, vertical: 0, horizontal: 0);
    expect(failure?.reason, StepReason.sensorGap);
    expect(detector.pendingCount, 0);
    expect(detector.detectedCount, 1);
    expect(detector.rejectedCount, 1);
    expect(detector.acceptedCount, 0);
  });
}
