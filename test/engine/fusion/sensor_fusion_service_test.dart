import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/domain/path_segment.dart';
import 'package:way/engine/fusion/sensor_fusion_service.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/engine/motion/step_motion_session.dart';

import '../../fixtures/pdr_motion_replay.dart';

const ms = 1000000;

void main() {
  test(
    'radio loss retires recovery confirmations collected before the gap',
    () {
      final fusion = filter();
      radio(fusion, 5, 0);
      radio(fusion, 10, 650);
      expect(radio(fusion, 10, 1300), FusionDecision.recoveryPending);
      fusion.markRadioUnavailable();
      expect(radio(fusion, 10, 1950), FusionDecision.innovationRejected);
      expect(fusion.displayedMetres, 5);
      expect(radio(fusion, 10, 2600), FusionDecision.recoveryPending);
      expect(radio(fusion, 10, 3250), FusionDecision.recovered);
    },
  );

  test(
    'predicts a signed single step and gives a cleaner radio round more gain',
    () {
      final gains = <double>[];
      for (final variance in [0.14, 2.0]) {
        final fusion = filter();
        expect(radio(fusion, 5, 0), FusionDecision.initialized);
        fusion.predict(step(600));
        expect(fusion.predictedMetres, closeTo(5.6, 1e-9));
        expect(
          radio(
            fusion,
            5.8,
            800,
            variance: variance,
            motion: FusionMotion.walking,
          ),
          FusionDecision.corrected,
        );
        expect(fusion.positionMetres, inExclusiveRange(5.6, 5.8));
        expect(fusion.posteriorVariance!, lessThan(fusion.predictionVariance!));
        expect(
          fusion.sitePoint!.x,
          closeTo(fusion.positionMetres! * 0.6, 1e-8),
        );
        gains.add(fusion.gain!);
      }
      expect(gains.first, greaterThan(gains.last));
    },
  );

  test('holds during stationary RSSI fluctuations and sustained evidence can correct', () {
    final fusion = filter();
    radio(fusion, 5, 0);
    for (var i = 1; i <= 8; i++) {
      expect(
        radio(
          fusion,
          5 + 0.24 * math.sin(i),
          i * 650,
          motion: FusionMotion.stationary,
        ),
        FusionDecision.stationaryHold,
      );
      expect(fusion.displayedMetres, 5);
    }
    expect(radio(fusion, 3, 5850), FusionDecision.innovationRejected);
    expect(fusion.displayedMetres, 5);
    expect(radio(fusion, 3.06, 6500), FusionDecision.recoveryPending);
    expect(radio(fusion, 3.02, 7150), FusionDecision.recovered);
    expect(fusion.displayedMetres, closeTo(3.03, 0.02));
  });

  test(
    'rotation-only aligned IMU produces no displacement while BLE jitters',
    () {
      final fusion = filter();
      final motion = StepMotionSession(
        accelerationSensor: MotionSensor.accelerometer,
      );
      radio(fusion, 7, 0);
      for (var i = 1; i <= 160; i++) {
        final timestamp = i * 20 * ms;
        for (final sample in rawMotion((
          time: timestamp,
          vertical: 0.0,
          horizontal: 0.0,
          gyroSquared: 8.0,
        ), tilt: math.sin(i / 6))) {
          expect(motion.add(sample), isNull);
        }
        if (i % 32 == 0) {
          radio(
            fusion,
            7 + 0.19 * math.sin(i),
            i * 20,
            motion: FusionMotion.stationary,
          );
        }
      }
      expect(fusion.displayedMetres, 7);
      expect(fusion.predictedMetres, isNull);
    },
  );

  test('keeps separated hypotheses and uses one correction to select the radio-compatible one', () {
    final fusion = filter();
    radio(fusion, 5, 0);
    fusion.predict(step(600, sign: null));
    expect(fusion.alternatives, [4.4, 5.0, 5.6]);
    expect(fusion.positionMetres, isNull);
    expect(fusion.displayedMetres, 5);
    expect(fusion.held, isTrue);
    expect(
      radio(fusion, 5.3, 800, motion: FusionMotion.walking),
      FusionDecision.ambiguousStep,
    );
    expect(
      radio(fusion, 5.6, 1500, motion: FusionMotion.walking),
      FusionDecision.directionResolved,
    );
    expect(fusion.positionMetres, 5.6);
    expect(fusion.acceptedMeasurements, 2);
    expect(fusion.alternatives, isEmpty);
    final recent = fusion.directionPriorAt(1800 * ms)!;
    expect(recent.sign, 1);
    expect(recent.radioNanos, 1500 * ms);
    fusion.markRadioUnavailable();
    expect(
      fusion.predict(step(2100, evidence: recent.radioNanos ~/ ms)),
      isTrue,
    );
    expect(fusion.displayedMetres, closeTo(6.2, 1e-9));
    expect(fusion.directionPriorAt(4800 * ms), isNull);
  });

  test(
    'recovers accumulated drift from consistent innovations while walking',
    () {
      final fusion = filter();
      radio(fusion, 3, 0);
      for (var i = 1; i <= 3; i++) {
        final time = i * 700;
        fusion.predict(step(time));
        final result = radio(
          fusion,
          7 + 0.6 * i,
          time + 100,
          motion: FusionMotion.walking,
        );
        expect(
          result,
          [
            FusionDecision.innovationRejected,
            FusionDecision.recoveryPending,
            FusionDecision.recovered,
          ][i - 1],
        );
      }
      expect(fusion.positionMetres, closeTo(8.8, 1e-9));
    },
  );

  test('missed/expired radio increases uncertainty, continuing available PDR before holding', () {
    final fusion = filter();
    radio(fusion, 5, 0);
    final initial = fusion.uncertainty!;
    fusion.markRadioUnavailable();
    for (var i = 1; i <= 6; i++) {
      fusion.predict(step(i * 650));
    }
    expect(fusion.positionMetres, closeTo(8.6, 1e-9));
    expect(fusion.displayedMetres, fusion.positionMetres);
    expect(fusion.uncertainty!, greaterThan(initial));
    fusion.tick(6500 * ms);
    expect(fusion.held, isTrue);
    expect(radio(fusion, 9, 6600), FusionDecision.recoveryPending);
    expect(fusion.displayedMetres, closeTo(8.6, 1e-9));
    radio(fusion, 9.05, 7300);
    expect(radio(fusion, 9.03, 8000), FusionDecision.recovered);
    expect(fusion.held, isFalse);
  });

  test(
    'rejects duplicate, correlated and out-of-order measurements and steps',
    () {
      final fusion = filter();
      radio(fusion, 4, 200);
      expect(radio(fusion, 4, 200), FusionDecision.dependentRound);
      expect(radio(fusion, 4.6, 300), FusionDecision.dependentRound);
      final stride = step(950, evidence: 200);
      expect(fusion.predict(stride), isTrue);
      expect(fusion.predict(stride), isFalse);
      expect(fusion.predict(step(900)), isFalse);
      expect(
        radio(fusion, 4.6, 1000, oldest: 200),
        FusionDecision.dependentRound,
      );
      expect(radio(fusion, 4.6, 920), FusionDecision.oldEvent);
      expect(
        radio(fusion, 4.7, 1300, motion: FusionMotion.walking),
        FusionDecision.corrected,
      );
      expect(fusion.acceptedMeasurements, 2);
      expect(
        fusion.measurementVariance!,
        greaterThan(0.25),
        reason: 'EMA correlation inflates R',
      );
    },
  );

  test('provenance referring to future BLE becomes ambiguous and path boundaries clamp', () {
    final fusion = filter();
    radio(fusion, 19.8, 0);
    fusion.predict(step(700));
    expect(fusion.positionMetres, 20);
    fusion.predict(step(1300, evidence: 1250));
    expect(fusion.alternatives, [19.4, 20.0, 20.0]);
    expect(fusion.displayedMetres, 20);
  });

  test('pause discards hypotheses and resumes from fresh evidence only', () {
    final fusion = filter();
    radio(fusion, 4, 0);
    fusion.predict(step(700, sign: null));
    fusion.pause();
    expect(fusion.held, isTrue);
    expect(fusion.predict(step(1400)), isFalse);
    fusion.start(2000 * ms);
    expect(fusion.positionMetres, isNull);
    expect(fusion.displayedMetres, 4);
    expect(radio(fusion, 7, 2100, oldest: 1990), FusionDecision.oldEvent);
    expect(radio(fusion, 7, 2200), FusionDecision.initialized);
    expect(fusion.displayedMetres, 7);
  });
}

SensorFusionService filter() => SensorFusionService(
  StraightCorridor(id: 'replay', start: (x: 0, y: 0), end: (x: 12, y: 16)),
)..start(0);

FusionDisplacement step(
  int time, {
  int? sign = 1,
  int? evidence,
  double length = 0.6,
}) => (
  timestampNanos: time * ms,
  onsetNanos: (time - 300) * ms,
  lengthMeters: length,
  lengthVariance: 0.018,
  stepConfidence: 0.92,
  directionConfidence: 0.85,
  sign: sign,
  directionEvidenceNanos: evidence == null ? null : evidence * ms,
  gyroAvailable: true,
  orientationReliable: true,
);

FusionDecision radio(
  SensorFusionService service,
  double metres,
  int time, {
  double variance = 0.25,
  double confidence = 0.85,
  int? oldest,
  FusionMotion motion = FusionMotion.unknown,
}) => service.observe(
  (
    metres: metres,
    variance: variance,
    reliability: confidence,
    oldestNanos: (oldest ?? time) * ms,
    newestNanos: time * ms,
  ),
  nowNanos: time * ms,
  motion: motion,
);
