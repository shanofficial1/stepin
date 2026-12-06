import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/localization/corridor_fix_gate.dart';
import 'package:way/engine/localization/corridor_localizer.dart';

void main() {
  const window = Duration(seconds: 5);
  late CorridorFixGate gate;

  setUp(() => gate = CorridorFixGate());

  CorridorTrackingState update(double position, int left, int right) =>
      gate.update(
        CorridorEstimate(
          status: CorridorEstimateStatus.reliable,
          positionMeters: position,
          contributors: {'synthetic-left': left, 'synthetic-right': right},
        ),
        nowMicros: left > right ? left : right,
        freshnessWindow: window,
      );

  test(
    'retains the prior fix without refreshing its time on stale evidence',
    () {
      const unavailable = CorridorEstimate(
        status: CorridorEstimateStatus.noFreshEvidence,
      );
      final initial = gate.update(
        unavailable,
        nowMicros: 0,
        freshnessWindow: window,
      );
      expect(initial.fix, isNull);

      update(5, 100, 200);
      final state = gate.update(
        unavailable,
        nowMicros: 6000000,
        freshnessWindow: window,
      );
      expect(state.isHeld, isTrue);
      expect(state.fix, (positionMeters: 5.0, timestampMicros: 200));
    },
  );

  test('rejects an isolated jump and recovers on new coherent rounds', () {
    expect(update(2, 100, 110).decision, CorridorFixDecision.accepted);
    final rejected = update(15, 200, 210);
    expect(rejected.decision, CorridorFixDecision.jumpPending);
    expect(rejected.fix?.positionMeters, 2);
    expect(update(15.1, 300, 210).confirmations, 1);
    expect(update(15.1, 300, 310).confirmations, 2);
    expect(update(15.1, 300, 310).confirmations, 2);
    final recovered = update(14.9, 400, 410);
    expect(recovered.decision, CorridorFixDecision.jumpConfirmed);
    expect(recovered.fix, (positionMeters: 14.9, timestampMicros: 410));
  });

  test('breaks pending confirmation after ambiguity or a different jump', () {
    update(2, 100, 110);
    expect(update(15, 200, 210).confirmations, 1);
    expect(update(15, 300, 310).confirmations, 2);
    expect(update(10, 400, 410).confirmations, 1);
    gate.update(
      const CorridorEstimate(
        status: CorridorEstimateStatus.ambiguous,
        positionMeters: 10,
      ),
      nowMicros: 500,
      freshnessWindow: window,
    );
    expect(update(10, 600, 610).confirmations, 1);
  });
}
