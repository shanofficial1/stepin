import 'package:flutter_test/flutter_test.dart';
import 'package:way/domain/path_segment.dart';
import 'package:way/engine/fusion/sensor_fusion_service.dart';
import 'package:way/engine/pdr/beacon_direction.dart';
import 'package:way/engine/pdr/step_direction.dart';

const _second = 1000000000;
final _corridor = StraightCorridor(
  id: 'main-corridor',
  start: (x: 0, y: 0),
  end: (x: 19.2, y: 0),
);

void main() {
  test('projects either heading, suppresses sideways displacement and prefers current BLE evidence', () {
    StepDirectionEstimate direction(
      double heading, {
      CorridorDirectionEvidence? radio,
    }) => estimateStepDirection(
      radio: radio,
      headingProjection: corridorHeadingProjection(heading, 20, 130),
      minimumConfidence: .52,
    );
    expect(direction(110).sign, 1);
    expect(direction(290).sign, -1);
    expect(direction(200).scale, 0);
    expect(direction(155).scale, closeTo(.707, .001));
    expect(
      direction(
        110,
        radio: (
          direction: CorridorDirection.towardB1,
          confidence: .8,
          timestampNanos: 10,
        ),
      ).sign,
      -1,
    );
    expect(
      direction(
        110,
        radio: (
          direction: CorridorDirection.stationary,
          confidence: .8,
          timestampNanos: 10,
        ),
      ).sign,
      1,
    );
  });

  test('publishes a signed step after an overlapping BLE round and recovers from older ambiguous steps', () {
    final fusion = SensorFusionService(
      _corridor,
      settings: const FusionSettings(minimumRadioIntervalNanos: 100000000),
    );
    fusion.start(0);
    expect(_radio(fusion, 6, _second), FusionDecision.initialized);
    expect(
      fusion.predict(
        _step(1080000000, 1400000000, null),
        immediateKnownDirection: true,
      ),
      isTrue,
    );
    expect(fusion.displayedMetres, 6);
    expect(fusion.lastStepStatus, StepPredictionStatus.directionUncertain);
    expect(
      fusion.predict(
        _step(1350000000, 1850000000, 1),
        immediateKnownDirection: true,
      ),
      isTrue,
    );
    expect(fusion.displayedMetres, 6.5);
    expect(fusion.lastStepDelta, .5);
    expect(
      fusion.predict(
        _step(1350000000, 1850000000, 1),
        immediateKnownDirection: true,
      ),
      isFalse,
    );
    expect(fusion.displayedMetres, 6.5);
    expect(_radio(fusion, 6, 1930000000), FusionDecision.radioLaggingStep);
    expect(fusion.displayedMetres, 6.5);
    expect(
      _radio(fusion, 6.4, 2180000000, motion: FusionMotion.walking),
      FusionDecision.corrected,
    );
    expect(fusion.displayedMetres, allOf(greaterThan(6.4), lessThan(6.5)));
    expect(
      fusion.predict(
        _step(2200000000, 2400000000, -1),
        immediateKnownDirection: true,
      ),
      isTrue,
    );
    expect(fusion.displayedMetres, lessThan(6));
    expect(fusion.lastStepDelta, -.5);
  });

  test('raw BLE positions update directly and accept steps only within corridor bounds', () {
    final fusion = SensorFusionService(
      _corridor,
      settings: const FusionSettings(validateOrigin: true),
    );
    fusion.start(0);
    expect(_radio(fusion, 1, _second, raw: true), FusionDecision.initialized);
    expect(_radio(fusion, 19, 1120000000, raw: true), FusionDecision.corrected);
    expect(fusion.displayedMetres, 19);
    fusion.predict(
      _step(1180000000, 1450000000, 1),
      immediateKnownDirection: true,
    );
    expect(fusion.displayedMetres, 19.2);
    fusion.predict(
      _step(1600000000, 1850000000, 1),
      immediateKnownDirection: true,
    );
    expect(fusion.lastStepStatus, StepPredictionStatus.corridorBoundary);
    expect(fusion.lastStepDelta, 0);
  });
}

FusionDisplacement _step(int onset, int end, int? sign) => (
  timestampNanos: end,
  onsetNanos: onset,
  lengthMeters: .5,
  lengthVariance: .02,
  stepConfidence: .8,
  directionConfidence: sign == null ? 0 : .8,
  sign: sign,
  directionEvidenceNanos: null,
  gyroAvailable: true,
  orientationReliable: true,
);

FusionDecision _radio(
  SensorFusionService fusion,
  double metres,
  int time, {
  bool raw = false,
  FusionMotion motion = FusionMotion.stationary,
}) => fusion.observe(
  (
    metres: metres,
    variance: .12,
    reliability: .8,
    oldestNanos: time - 20000000,
    newestNanos: time,
  ),
  nowNanos: time,
  motion: motion,
  unfilteredRadio: raw,
);
