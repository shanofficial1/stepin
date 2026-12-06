import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/domain/path_segment.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/engine/motion/step_detector.dart';
import 'package:way/engine/motion/step_motion_session.dart';
import 'package:way/engine/pdr/movement_direction_estimator.dart';
import 'package:way/engine/pdr/pdr_service.dart';
import 'package:way/engine/pdr/step_length_estimator.dart';

import '../../fixtures/pdr_motion_replay.dart';
import '../../fixtures/step_detection_replay.dart';

const ms = 1000000;

void main() {
  test('an after-fix overlapping the next candidate waits for a complete step group', () {
    final pdr = predictor()..start(0, synchronizeWithMotion: true);
    fix(pdr, 5, 0);
    pdr.addStep(step(100));
    pdr.confirmMotionThrough(520 * ms);
    fix(pdr, 5.5, 650);
    expect(pdr.positionMeters, 5);
    pdr.addStep(step(540));
    pdr.confirmMotionThrough(975 * ms);
    expect(pdr.positionMeters, 5);
    fix(pdr, 6.0, 1050);
    expect(pdr.positionMeters, 5);
    expect(pdr.confirmMotionThrough(1100 * ms), isTrue);
    expect(pdr.positionMeters, 6);
  });
  test('Weinberg clamps lengths, rejects unvalidated steps and learns from a reference', () {
    final estimator = StepLengthEstimator(
      settings: const StepLengthSettings(
        initialCoefficient: 0.40,
        minimumMeters: 0.25,
        maximumMeters: 0.85,
        adaptationRate: 0.5,
      ),
    );
    expect(
      estimator.estimate(step(100, amplitude: 16))?.meters,
      closeTo(0.8, 1e-9),
    );
    expect(estimator.estimate(step(100, amplitude: 0.0001))?.meters, 0.25);
    expect(estimator.estimate(step(100, amplitude: 10000))?.meters, 0.85);
    expect(estimator.estimate(step(100, accepted: false)), isNull);
    expect(estimator.estimate(step(100, amplitude: double.nan)), isNull);
    expect(
      estimator.adaptFromReliableDisplacement(
        stepCount: 1,
        sumWeinbergFactors: 1,
        displacementMeters: 0.5,
      ),
      isFalse,
    );
    expect(
      estimator.adaptFromReliableDisplacement(
        stepCount: 4,
        sumWeinbergFactors: 4,
        displacementMeters: 2,
      ),
      isTrue,
    );
    expect(estimator.coefficient, closeTo(0.45, 1e-9));
  });

  test('one step toward the end waits for a clean bracket and uses its model length', () {
    final pdr = predictor();
    fix(pdr, 5, 0);
    final one = step(150);
    expect(pdr.addStep(one), isTrue);
    expect(pdr.addStep(one), isFalse);
    expect(pdr.positionMeters, 5);
    expect(pdr.directionAt(600 * ms).direction, MovementDirection.unknown);
    expect(fix(pdr, 5.6, 600), isTrue);
    expect(pdr.positionMeters, 5.5);
    expect(pdr.sitePoint!.x, closeTo(3.3, 1e-9));
    expect(pdr.sitePoint!.y, closeTo(4.4, 1e-9));
    expect(pdr.directionAt(600 * ms).direction, MovementDirection.towardEnd);
    expect(pdr.totalWalkingMeters, 0.5);
    expect(pdr.averageLengthMeters, 0.5);
    expect(pdr.latestLengthMeters, 0.5);
    fix(pdr, 5.9, 700);
    expect(
      pdr.positionMeters,
      5.5,
      reason: 'A radio-only update cannot move an anchored predictor',
    );
  });

  test(
    'multiple steps toward the start use the sum of the validated lengths',
    () {
      final pdr = predictor();
      fix(pdr, 7, 0);
      pdr.addStep(step(150));
      pdr.addStep(step(650));
      fix(pdr, 6.1, 1150);
      expect(pdr.positionMeters, 6);
      expect(
        pdr.directionAt(1150 * ms).direction,
        MovementDirection.towardStart,
      );
      expect(pdr.acceptedSteps, 2);
      expect(pdr.totalWalkingMeters, 1);
    },
  );

  test('step count and estimated walking distance may grow with no corridor displacement', () {
    final pdr = predictor();
    fix(pdr, 5, 0);
    pdr.addStep(step(150));
    fix(pdr, 5, 600);
    expect(pdr.directionAt(600 * ms).direction, MovementDirection.unknown);
    pdr.addStep(step(650));
    fix(pdr, 5.02, 1140);
    expect(
      pdr.directionAt(1140 * ms).direction,
      MovementDirection.noAlongCorridorMovement,
    );
    expect(pdr.totalWalkingMeters, 1);
    expect(pdr.positionMeters, 5);
    expect(pdr.coefficient, 0.5);
  });

  test('BLE rounds cannot be reused and weakly separated alternatives hold position', () {
    final pdr = predictor();
    fix(pdr, 5, 100, oldest: 60);
    pdr.addStep(step(200));
    expect(fix(pdr, 5.5, 640, oldest: 100), isFalse);
    expect(pdr.positionMeters, 5);
    fix(pdr, 5.25, 670);
    expect(pdr.positionMeters, 5);
    expect(
      pdr.directionAt(670 * ms).reason,
      DirectionReason.competingHypotheses,
    );
    expect(pdr.uncertaintyAt(670 * ms), greaterThan(1));
  });

  test('missing or obstructed BLE grows uncertainty and cannot seed or shift position', () {
    final pdr = predictor();
    expect(fix(pdr, 5, 0, contributors: 1), isFalse);
    pdr.addStep(step(100));
    expect(pdr.positionMeters, isNull);
    expect(pdr.uncertaintyAt(500 * ms), isNull);
    fix(pdr, 5, 550);
    final initialError = pdr.uncertaintyAt(550 * ms)!;
    pdr.addStep(step(650, accepted: false));
    pdr.addStep(step(650));
    expect(fix(pdr, 5.5, 1150, residual: 4), isFalse);
    expect(pdr.positionMeters, 5);
    final lostError = pdr.uncertaintyAt(4000 * ms)!;
    expect(lostError, greaterThan(initialError));
    expect(pdr.uncertaintyAt(6000 * ms), greaterThan(lostError));
    fix(pdr, 8, 6100);
    expect(pdr.positionMeters, 5);
    expect(pdr.coefficient, 0.5);
  });

  test('stale, future and invalid BLE cannot anchor a session', () {
    final pdr = predictor();
    expect(fix(pdr, double.nan, 0), isFalse);
    expect(fix(pdr, -1, 0), isFalse);
    expect(fix(pdr, 3, 100, oldest: 200), isFalse);
    expect(fix(pdr, 3, 100, now: 90), isFalse);
    expect(fix(pdr, 3, 100, now: 4000), isFalse);
    expect(pdr.positionMeters, isNull);
  });

  test('signed predictions are constrained by both corridor endpoints', () {
    for (final (origin, boundary) in [(0.4, 0.0), (9.6, 10.0)]) {
      final pdr = predictor();
      fix(pdr, origin, 0);
      pdr.addStep(step(100));
      fix(pdr, boundary, 560);
      expect(pdr.positionMeters, boundary);
      expect(pdr.totalWalkingMeters, 0.5);
    }
  });

  test('learns only from several clean, consistent validated intervals', () {
    for (final (highGyro, obstruction, canTrain) in [
      (false, false, true),
      (true, false, false),
      (false, true, false),
    ]) {
      final pdr = predictor();
      fix(pdr, 3, 0);
      for (var i = 1; i <= 4; i++) {
        pdr.addStep(step(i * 620 - 520, gyro: highGyro ? 9 : 0.2));
        expect(
          pdr.coefficient,
          0.5,
          reason: 'Length training requires multiple completed intervals',
        );
        fix(pdr, 3 + i * 0.6, i * 620, residual: obstruction && i == 3 ? 5 : 1);
      }
      expect(pdr.coefficient, closeTo(canTrain ? 0.55 : 0.5, 1e-9));
    }
  });

  test('opposite signed brackets do not share a length calibration run', () {
    final pdr = predictor();
    fix(pdr, 5, 0);
    for (var i = 1; i <= 4; i++) {
      pdr.addStep(step(i * 620 - 520));
      fix(pdr, i.isEven ? 5 : 5.6, i * 620);
    }
    expect(pdr.positionMeters, 5);
    expect(pdr.coefficient, 0.5);
  });

  test('pause retires pending steps and start requires new radio evidence', () {
    final pdr = predictor();
    fix(pdr, 5, 0);
    pdr.addStep(step(150));
    pdr.pause();
    expect(pdr.addStep(step(400)), isFalse);
    expect(fix(pdr, 5.5, 600), isFalse);
    expect(pdr.positionMeters, 5);
    pdr.start(2000 * ms);
    expect(pdr.addStep(step(150)), isFalse);
    expect(fix(pdr, 5, 1900), isFalse);
    expect(pdr.positionMeters, isNull);
    expect(pdr.acceptedSteps, 0);
    expect(fix(pdr, 8, 2100), isTrue);
    expect(pdr.positionMeters, 8);
  });

  for (final (label, tilt, translation, sign) in [
    ('upright backward', math.pi / 2, -1.2, MovementDirection.towardStart),
    ('flat sideways along corridor', 0.0, 1.2, MovementDirection.towardEnd),
    (
      'tilted sideways across corridor',
      0.67,
      0.0,
      MovementDirection.noAlongCorridorMovement,
    ),
  ]) {
    test('Phase 5/6 replay supports $label', () {
      final fixture = walking(label, [580, 600], horizontal: 1.4);
      final motion = StepMotionSession(
        accelerationSensor: MotionSensor.accelerometer,
      );
      final pdr = predictor();
      fix(pdr, 5, 0);
      int? lastDecision;
      for (final frame in fixture.frames) {
        for (final sample in rawMotion(frame, tilt: tilt)) {
          if (motion.add(sample) case final event? when pdr.addStep(event)) {
            lastDecision = event.decisionNanos;
          }
        }
      }
      final lastMillis = lastDecision! ~/ ms;
      expect(pdr.acceptedSteps, 2);
      fix(pdr, 5 + translation, lastMillis + 100);
      expect(pdr.directionAt((lastMillis + 100) * ms).direction, sign);
      expect(
        pdr.positionMeters!,
        closeTo(5 + translation.sign * pdr.totalWalkingMeters, 1e-9),
      );
      expect(
        motion.phoneTiltRadiansAt(
          fixture.frames.last.time,
          maxAgeNanos: 100 * ms,
        ),
        closeTo(tilt, 1e-9),
      );
    });
  }

  test(
    'rotation while standing and radio jitter cannot move the predictor',
    () {
      final pdr = predictor();
      fix(pdr, 4, 0);
      final motion = StepMotionSession(
        accelerationSensor: MotionSensor.accelerometer,
      );
      for (var i = 1; i < 80; i++) {
        final time = i * 20;
        final frame = (
          time: time * ms,
          vertical: 0.0,
          horizontal: 0.0,
          gyroSquared: 9.0,
        );
        for (final sample in rawMotion(frame, tilt: math.sin(i / 8))) {
          if (motion.add(sample) case final event?) pdr.addStep(event);
        }
        if (i % 15 == 0) fix(pdr, 4 + math.sin(i) * 0.3, time);
      }
      expect(pdr.acceptedSteps, 0);
      expect(pdr.positionMeters, 4);
      expect(pdr.coefficient, 0.5);
    },
  );
}

PdrService predictor() => PdrService(
  StraightCorridor(id: 'test', start: (x: 0, y: 0), end: (x: 6, y: 8)),
  lengthEstimator: StepLengthEstimator(
    settings: const StepLengthSettings(
      initialCoefficient: 0.5,
      adaptationRate: 0.5,
    ),
  ),
)..start(0);

bool fix(
  PdrService pdr,
  double position,
  int time, {
  int? oldest,
  int? now,
  int contributors = 2,
  double residual = 1,
}) => pdr.addBle((
  positionMeters: position,
  oldestNanos: (oldest ?? time) * ms,
  newestNanos: time * ms,
  contributors: contributors,
  residualSigma: residual,
), nowNanos: (now ?? time) * ms);

StepDecision step(
  int start, {
  double amplitude = 1,
  double gyro = 0.2,
  bool accepted = true,
}) => StepDecision(
  outcome: accepted ? StepOutcome.accepted : StepOutcome.rejected,
  reason: accepted ? StepReason.validatedCycle : StepReason.handlingMotion,
  timestampNanos: (start + 250) * ms,
  decisionNanos: (start + 400) * ms,
  amplitude: amplitude,
  durationNanos: 400 * ms,
  confidence: 0.92,
  verticalRms: 0.9,
  horizontalRms: 0.65,
  gyroscopeEnergy: gyro,
  threshold: 0.8,
);
