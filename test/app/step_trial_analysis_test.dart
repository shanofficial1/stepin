import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/step_comparison_export.dart';
import 'package:way/app/step_trial_analysis.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/engine/motion/step_detector.dart';
import 'package:way/engine/motion/step_motion_session.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';
import 'package:way/infrastructure/motion/native_step_source.dart';

import '../fixtures/step_detection_replay.dart';

const _ms = 1000000;

void main() {
  test('accounts for missing, stale, invalid, duplicate and gapped input separately', () {
    final trial = StepTrialAnalysis(
      MotionSensor.accelerometer,
      comparison: true,
    );
    void acceleration(int ms, [double z = 0]) => trial.add(
      MotionSample(MotionSensor.accelerometer, ms * _ms, [0, 0, 9.80665 + z]),
    );
    void rotation(int ms) => trial.add(
      MotionSample(MotionSensor.rotationVector, ms * _ms, const [0, 0, 0, 1]),
    );
    acceleration(0);
    rotation(20);
    acceleration(20);
    acceleration(40);
    acceleration(40);
    trial.add(const MotionSample(MotionSensor.accelerometer, 50 * _ms, [0, 1]));
    acceleration(60, 150);
    acceleration(160);
    rotation(400);
    acceleration(400);
    rotation(600);
    acceleration(600);
    trial.finish(620 * _ms);

    final baseline = trial.baseline;
    expect(trial.accelerometerSamples, 9);
    expect(trial.discardedAccelerometerSamples, 1);
    expect(trial.maximumSensorGapNanos, 380 * _ms);
    expect(baseline.missingOrientation, 1);
    expect(baseline.staleOrientation, 1);
    expect(baseline.alignedAcceleration, 5);
    expect(baseline.invalidAlignedAcceleration, 1);
    expect(baseline.discardedAcceleration, 1);
    expect(baseline.missingOrStaleGyro, 7);
    expect(baseline.stages[StepInputStage.gap], 1);
    expect(baseline.detector.detectedCount, 0);
  });

  test('coincident failures retain the production rejection reason', () {
    final original = StepDetector();
    final inspected = StepDetector(collectDiagnostics: true);
    const values = [
      0.0,
      0.0,
      0.0,
      1.2,
      2.3,
      1.8,
      0.1,
      0.0,
      0.0,
      0.0,
      -2.2,
      0.0,
      0.0,
    ];
    for (var index = 0; index < values.length; index++) {
      final time = index * 20 * _ms;
      final a = original.add(time, vertical: values[index], horizontal: 6);
      final b = inspected.add(time, vertical: values[index], horizontal: 6);
      expect(a?.reason, b?.reason);
      expect(a?.outcome, b?.outcome);
    }
    final result = inspected.latest!;
    expect(result.reason, StepReason.duration);
    expect(result.diagnostics!.closure, StepClosure.peakReturn);
    expect(
      result.diagnostics!.failures,
      containsAll([
        StepValidationFailure.minimumDuration,
        StepValidationFailure.lobeBalance,
        StepValidationFailure.insufficientVerticalEnergyShare,
      ]),
    );
    expect(result.diagnostics!.valleyNanos, isNull);
    expect(result.diagnostics!.peakNanos, isNotNull);
    expect(result.confidence, 0);
    expect(result.diagnostics!.confidence, greaterThan(0));
  });

  test(
    'runs custom profiles on the same raw samples with production parity for B',
    () {
      final fixture = walking('isolated steps with timestamps', [580, 600]);
      final trial = StepTrialAnalysis(
        MotionSensor.accelerometer,
        comparison: true,
        ablation: StepAblation.sensorAge,
      );
      final production = StepMotionSession(
        accelerationSensor: MotionSensor.accelerometer,
      );
      final productionDecisions = <StepDecision>[];
      for (final frame in fixture.frames) {
        for (final sample in [
          MotionSample(MotionSensor.rotationVector, frame.time, const [
            0,
            0,
            0,
            1,
          ]),
          MotionSample(MotionSensor.gyroscope, frame.time, [
            0,
            0,
            math.sqrt(frame.gyroSquared!),
          ]),
          MotionSample(MotionSensor.accelerometer, frame.time, [
            frame.horizontal!,
            0,
            9.80665 + frame.vertical!,
          ]),
        ]) {
          trial.add(sample);
          if (production.add(sample) case final step?) {
            productionDecisions.add(step);
          }
        }
      }
      final end = fixture.frames.last.time + 20 * _ms;
      trial.finish(end);
      if (production.detector.finish(end) case final step?) {
        productionDecisions.add(step);
      }
      expect(trial.runs.map((run) => run.profile.id), [
        'A',
        'B',
        'C',
        'D',
        'G',
      ]);
      expect(trial.runs.map((run) => run.processedCalls).toSet(), hasLength(1));
      expect(trial.baseline.detector.acceptedCount, 2);
      expect(
        trial.baseline.decisions.map(
          (s) => (s.reason, s.timestampNanos, s.confidence),
        ),
        productionDecisions.map(
          (s) => (s.reason, s.timestampNanos, s.confidence),
        ),
      );
      expect(trial.baseline.latency(fixture.contacts)?.matches, 2);
    },
  );

  test('custom diagnostic ablation does not bypass invalid input or duplicate prevention', () {
    final detector = StepDetector(
      collectDiagnostics: true,
      ablation: StepAblation.confidenceThreshold,
    );
    final fixture = walking('duplicate', [340], duplicate: true);
    for (final frame in fixture.frames) {
      detector.add(
        frame.time,
        vertical: frame.vertical,
        horizontal: frame.horizontal,
        angularSpeedSquared: frame.gyroSquared,
      );
    }
    expect(detector.acceptedCount, 1);
    expect(detector.latest?.reason, StepReason.duplicateImpact);
    expect(
      detector.add(fixture.frames.last.time, vertical: 100, horizontal: 0),
      isNull,
    );
    expect(detector.inputStage, StepInputStage.discarded);
    detector.add(fixture.frames.last.time + _ms, vertical: 200, horizontal: 0);
    expect(detector.inputStage, StepInputStage.invalid);
  });

  test('keeps native detector timestamps apart from cumulative readings and requires a counter baseline', () {
    final native = NativeStepTrial();
    native.add(
      const NativeStepState(0, {
        NativeStepSensor.detector: NativeStepAvailability.streaming,
        NativeStepSensor.counter: NativeStepAvailability.streaming,
      }),
    );
    const start = 1000 * _ms, end = 2000 * _ms;
    native.add(
      const NativeStepReading(
        NativeStepSensor.counter,
        1250 * _ms,
        1300 * _ms,
        106,
      ),
    );
    expect(native.counterDelta(start, end), isNull);
    native.readings.clear();
    native.add(
      const NativeStepReading(
        NativeStepSensor.counter,
        720 * _ms,
        920 * _ms,
        104,
      ),
    );
    native.add(
      const NativeStepReading(
        NativeStepSensor.detector,
        1200 * _ms,
        1270 * _ms,
        1,
      ),
    );
    native.add(
      const NativeStepReading(
        NativeStepSensor.counter,
        1250 * _ms,
        1300 * _ms,
        106,
      ),
    );
    native.add(
      const NativeStepReading(
        NativeStepSensor.detector,
        1970 * _ms,
        2090 * _ms,
        1,
      ),
    );
    final restored = NativeStepTrial.fromJson(native.toJson())!;
    expect(restored.detectorCount(start, end), 1);
    expect(restored.counterDelta(start, end), 2);
    expect(restored.latency(start, end, [1200 * _ms])?.medianMs, 70);
    expect(restored.latency(start, end, const []), isNull);
    restored.add(
      const NativeStepReading(
        NativeStepSensor.counter,
        1900 * _ms,
        1950 * _ms,
        2,
      ),
    );
    expect(restored.counterDelta(start, end), isNull);
  });

  test('comparison CSV preserves original native readings and records zero-candidate periods', () async {
    const start = 1000 * _ms, end = 2000 * _ms;
    final trial = MotionTrial(
      label: 'Stationary test fixture',
      actualSteps: 0,
      startedAtUtc: DateTime.utc(2026),
      startNanos: start,
      endNanos: end,
      end: TrialEnd.stopped,
      rejectedSamples: 0,
      state: const MotionState(
        start,
        device: {},
        sensors: {
          MotionSensor.accelerometer: SensorAvailability.streaming,
          MotionSensor.rotationVector: SensorAvailability.streaming,
        },
      ),
      samples: const [
        MotionSample(
          MotionSensor.rotationVector,
          start,
          [0, 0, 0, 1],
          arrivalNanos: start + _ms,
          batchNanos: start + 40 * _ms,
        ),
        MotionSample(
          MotionSensor.accelerometer,
          start,
          [0, 0, 9.80665],
          arrivalNanos: start + _ms,
          batchNanos: start + 40 * _ms,
        ),
      ],
      stepAnalysis: {
        'nativeReferences':
            (NativeStepTrial()
                  ..add(
                    const NativeStepState(0, {
                      NativeStepSensor.detector: NativeStepAvailability.missing,
                      NativeStepSensor.counter:
                          NativeStepAvailability.streaming,
                    }),
                  )
                  ..add(
                    const NativeStepReading(
                      NativeStepSensor.counter,
                      start - _ms,
                      start - _ms,
                      45,
                    ),
                  ))
                .toJson(),
      },
    );
    final csv = (await buildStepComparisonCsv(trial))!;
    final algorithm = csv.header.indexOf('algorithm');
    final accepted = csv.header.indexOf('acceptedSteps');
    final summary = csv.rows.where((row) => row[1] == 'algorithm_summary');
    expect(summary.map((row) => row[algorithm]), [
      'A',
      'B',
      'C',
      'D',
      'E',
      'F',
    ]);
    expect(
      summary.firstWhere((row) => row[algorithm] == 'E')[accepted],
      isNull,
    );
    expect(summary.firstWhere((row) => row[algorithm] == 'F')[accepted], 0);
    expect(
      csv.rows.map((row) => row[1]),
      containsAll(['imu_raw', 'imu_processed', 'native_step_reference']),
    );
    expect(csv.rows.map((row) => row[1]), isNot(contains('step_decision')));
  });
}
