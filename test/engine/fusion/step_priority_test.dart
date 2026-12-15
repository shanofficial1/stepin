import 'package:flutter_test/flutter_test.dart';
import 'package:way/domain/path_segment.dart';
import 'package:way/engine/fusion/sensor_fusion_service.dart';

const _ms = 1000000;
const _policy = (
  validationNanos: 2400 * _ms,
  disagreementMetres: 1.5,
  agreementMetres: .6,
);

SensorFusionService _fusion() =>
    SensorFusionService(
        StraightCorridor(
          id: 'corridor',
          start: (x: 0, y: 0),
          end: (x: 19.2, y: 0),
        ),
        settings: const FusionSettings(
          validateOrigin: true,
          recoveryDurationNanos: 1000 * _ms,
          recoveryCooldownNanos: 4000 * _ms,
          maximumSpeedMetersPerSecond: .6,
        ),
      )
      ..configureStepPriority(_policy)
      ..start(0);

FusionDecision _radio(
  SensorFusionService fusion,
  double metres,
  int time, {
  int? oldest,
  int beacons = 2,
  double quality = .8,
  bool raw = true,
}) => fusion.observe(
  (
    metres: metres,
    variance: .2,
    reliability: quality,
    oldestNanos: (oldest ?? time - 30) * _ms,
    newestNanos: time * _ms,
  ),
  nowNanos: time * _ms,
  motion: FusionMotion.stationary,
  unfilteredRadio: raw,
  correctionContributors: beacons,
);

void _localize(SensorFusionService fusion, double metres, {int offset = 0}) {
  expect(_radio(fusion, metres, offset + 150), FusionDecision.recoveryPending);
  expect(_radio(fusion, metres, offset + 700), FusionDecision.recoveryPending);
  expect(_radio(fusion, metres, offset + 1200), FusionDecision.initialized);
}

bool _step(SensorFusionService fusion, int time, int? sign, {int? evidence}) =>
    fusion.predict((
      timestampNanos: time * _ms,
      onsetNanos: (time - 280) * _ms,
      lengthMeters: .83,
      lengthVariance: .03,
      stepConfidence: .82,
      directionConfidence: .85,
      sign: sign,
      directionEvidenceNanos: evidence == null ? null : evidence * _ms,
      gyroAvailable: true,
      orientationReliable: true,
    ));

void main() {
  test(
    'needs a fresh BLE origin, then uses fixed signed steps with BLE direction',
    () {
      final fusion = _fusion();
      expect(_step(fusion, 310, 1, evidence: 200), isFalse);
      expect(fusion.lastStepStatus, StepPredictionStatus.awaitingBleOrigin);
      _localize(fusion, 6);
      expect(_step(fusion, 1550, 1), isTrue);
      expect(fusion.displayedMetres, 6);
      expect(fusion.lastStepStatus, StepPredictionStatus.directionUncertain);
      expect(_step(fusion, 1750, 1, evidence: 1700), isTrue);
      expect(fusion.lastStepDelta, .5);
      expect(_step(fusion, 1950, -1, evidence: 1900), isTrue);
      expect(fusion.lastStepDelta, -.5);
      expect(fusion.displayedMetres, 6);
      expect(_step(fusion, 1950, -1, evidence: 1900), isFalse);
      expect(_step(fusion, 5600, 1, evidence: 1900), isTrue);
      expect(fusion.displayedMetres, 6);
      expect(fusion.lastStepStatus, StepPredictionStatus.directionUncertain);
    },
  );

  test(
    'rejects transient jumps, dependent rounds and weak beacon combinations',
    () {
      final fusion = _fusion();
      _localize(fusion, 6);
      expect(_radio(fusion, 9, 1800), FusionDecision.recoveryPending);
      expect(fusion.pendingCorrectionMetres, 9);
      expect(
        _radio(fusion, 9, 2350, oldest: 1790),
        FusionDecision.dependentRound,
      );
      expect(fusion.stepPriorityValidationRounds, 1);
      expect(_radio(fusion, 6.4, 2850), FusionDecision.stationaryHold);
      expect(fusion.stationaryPositionHeld, isTrue);
      expect(fusion.displayedMetres, 6);
      expect(fusion.pendingCorrectionMetres, isNull);
      expect(_radio(fusion, 10, 3350, beacons: 1), FusionDecision.weakRadio);
      expect(
        fusion.stepPriorityCorrectionReason,
        StepPriorityCorrectionReason.insufficientBeacons,
      );
      expect(_radio(fusion, 10, 3850, quality: .30), FusionDecision.weakRadio);
      expect(fusion.stepPriorityValidationRounds, 0);
      expect(fusion.displayedMetres, 6);
    },
  );

  test(
    'validates a consistent offset while steps continue and corrects once',
    () {
      final fusion = _fusion();
      _localize(fusion, 6);
      expect(
        _radio(fusion, 8, 1800, raw: false),
        FusionDecision.recoveryPending,
      );
      expect(_step(fusion, 2050, 1, evidence: 1800), isTrue);
      expect(fusion.displayedMetres, 6.5);
      expect(
        _radio(fusion, 8.5, 2500, raw: false),
        FusionDecision.recoveryPending,
      );
      expect(
        _radio(fusion, 8.5, 3100, raw: false),
        FusionDecision.recoveryPending,
      );
      expect(fusion.stepPriorityValidationRounds, 3);
      fusion.tick(4000 * _ms);
      expect(fusion.displayedMetres, 6.5);
      expect(_radio(fusion, 8.5, 4250, raw: false), FusionDecision.recovered);
      expect(fusion.displayedMetres, 8.5);
      expect(fusion.stepPriorityAppliedCorrection, 2);
      expect(fusion.stepPriorityValidationRounds, 4);
      expect(fusion.stepPriorityValidationNanos, 2450 * _ms);
      expect(_radio(fusion, 12, 4850), FusionDecision.recoveryPending);
      expect(
        fusion.stepPriorityCorrectionReason,
        StepPriorityCorrectionReason.cooldown,
      );
      expect(fusion.displayedMetres, 8.5);
    },
  );

  test('a changed or expired disagreement cannot relocate and missed steps can be recovered', () {
    final fusion = _fusion();
    _localize(fusion, 6);
    _radio(fusion, 10, 1700);
    _radio(fusion, 11, 2300);
    expect(
      fusion.stepPriorityCorrectionReason,
      StepPriorityCorrectionReason.changedDisagreement,
    );
    expect(fusion.stepPriorityValidationRounds, 1);
    fusion.tick(5000 * _ms);
    expect(fusion.pendingCorrectionMetres, isNull);
    expect(fusion.displayedMetres, 6);
    for (final t in [5150, 6350]) {
      expect(_radio(fusion, 10, t), FusionDecision.recoveryPending);
    }
    expect(_radio(fusion, 10, 7600), FusionDecision.recovered);
    expect(fusion.displayedMetres, 10);
  });

  test('corridor bounds, fresh resume and Normal mode restoration', () {
    final fusion = _fusion();
    _localize(fusion, 19);
    expect(_step(fusion, 1550, 1, evidence: 1400), isTrue);
    expect(fusion.displayedMetres, 19.2);
    fusion.pause();
    fusion.start(3000 * _ms);
    expect(fusion.held, isTrue);
    expect(_radio(fusion, 6, 1700), FusionDecision.oldEvent);
    expect(_step(fusion, 3400, 1, evidence: 3200), isFalse);
    _localize(fusion, 6, offset: 3000);
    expect(fusion.displayedMetres, 6);
    expect(fusion.held, isFalse);
    fusion.configureStepPriority(null);
    expect(_radio(fusion, 9, 4750), FusionDecision.corrected);
    expect(fusion.displayedMetres, 9);
  });
}
