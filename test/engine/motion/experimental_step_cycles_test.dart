import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/step_cycle_replay.dart';
import 'package:way/engine/motion/experimental_imu_aligner.dart';
import 'package:way/engine/motion/experimental_step_cycles.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';

const _epoch = 1000000000;
const _ms = 1000000;

MotionSample _sample(MotionSensor sensor, int ms, List<double> values) =>
    MotionSample(sensor, _epoch + ms * _ms, values, accuracy: 3);

StepCycleForest _testForest() => StepCycleForest.fromJson(
  jsonEncode({
    'format': 'way.experimental.cycle_forest.v1',
    'features': cycleFeatureNames,
    'threshold': .5,
    'trees': [
      [
        [-1, -2, -1, -1, 1],
      ],
    ],
  }),
);

ExperimentalStepCycles _experiment() => ExperimentalStepCycles(
  startNanos: _epoch,
  bufferMs: 40,
  accelerationSensor: MotionSensor.linearAcceleration,
  forest: _testForest(),
);

List<MotionSample> _row(int ms, double vertical) => [
  _sample(MotionSensor.linearAcceleration, ms, [.10, 0, vertical]),
  _sample(MotionSensor.gyroscope, ms, [0, 0, 0]),
  _sample(MotionSensor.rotationVector, ms, [0, 0, 0, 1]),
];

double _step(int ms) {
  if (ms < 0 || ms >= 400) return 0;
  return .83 * math.sin(ms * 2 * math.pi / 400);
}

void main() {
  test(
    'aligns a quaternion bracket by timestamp and accounts for lookahead',
    () {
      final results = <(AlignedImuFrame, int)>[];
      final aligner = ExperimentalImuAligner(
        startNanos: _epoch,
        bufferMs: 40,
        accelerationSensor: MotionSensor.linearAcceleration,
        onFrame: (frame, delivery) => results.add((frame, delivery)),
        onGap: (_) {},
      );
      void add(MotionSample sample) =>
          aligner.add(sample, sample.timestampNanos + 2 * _ms);
      add(_sample(MotionSensor.rotationVector, 10, [0, 0, 0, 1]));
      add(_sample(MotionSensor.linearAcceleration, 20, [1, 0, 0]));
      add(_sample(MotionSensor.gyroscope, 20, [0, 0, 0]));
      final half = math.sqrt(.5);
      add(_sample(MotionSensor.rotationVector, 30, [0, -half, 0, -half]));
      expect(results, isEmpty);
      add(_sample(MotionSensor.linearAcceleration, 81, [1, 0, 0]));
      final (frame, delivered) = results.single;
      expect(frame.timestampNanos, _epoch + 20 * _ms);
      expect(frame.worldLinear.z, closeTo(-half, 1e-10));
      expect(delivered, _epoch + 83 * _ms);
      expect(aligner.interpolatedOrientation, 1);
    },
  );

  test('drops duplicate, late and future inputs and distinguishes missing orientation', () {
    final gaps = <ImuAlignmentIssue>[];
    final aligner = ExperimentalImuAligner(
      startNanos: _epoch,
      bufferMs: 20,
      accelerationSensor: MotionSensor.linearAcceleration,
      onFrame: (_, _) =>
          fail('A future-only quaternion cannot align these frames'),
      onGap: gaps.add,
    );
    final row = _sample(MotionSensor.linearAcceleration, 0, [0, 0, 1]);
    aligner.add(row, _epoch);
    aligner.add(row, _epoch);
    aligner.add(
      _sample(MotionSensor.rotationVector, 100, [0, 0, 0, 1]),
      _epoch,
    );
    aligner.add(
      _sample(MotionSensor.rotationVector, 80, [0, 0, 0, 1]),
      _epoch + 80 * _ms,
    );
    aligner.add(
      _sample(MotionSensor.gyroscope, 30, [0, 0, 0]),
      _epoch + 82 * _ms,
    );
    expect(aligner.duplicateInputs, 1);
    expect(aligner.invalidInputs, 1);
    expect(aligner.lateInputs, 1);
    expect(gaps, contains(ImuAlignmentIssue.missingOrientation));
  });

  test('one closed cycle can emit on its own, separated cycles both emit', () {
    for (final doubleStep in [false, true]) {
      final cycles = _experiment();
      for (var ms = 0; ms <= 1500; ms += 20) {
        final vertical = _step(ms - 220) + (doubleStep ? _step(ms - 820) : 0);
        for (final sample in _row(ms, vertical)) {
          cycles.add(sample, _epoch + (ms + 10) * _ms);
        }
      }
      cycles.finish(_epoch + 1510 * _ms);
      expect(cycles.accepted, doubleStep ? 2 : 1);
      expect(
        cycles.decisions.every(
          (d) =>
              d.onsetNanos <= d.peakNanos &&
              d.peakNanos < d.oppositePeakNanos &&
              d.oppositePeakNanos <= d.endNanos &&
              d.deliveryNanos >= d.endNanos,
        ),
        isTrue,
      );
    }
  });

  test(
    'a sensor gap breaks an open cycle and an unfinished lobe cannot emit',
    () {
      final cycles = _experiment();
      for (var ms = 0; ms < 700; ms += 20) {
        if (ms >= 260 && ms < 480) continue;
        final vertical = ms >= 160 && ms < 260 ? 1.2 : 0.0;
        for (final sample in _row(ms, vertical)) {
          cycles.add(sample, _epoch + ms * _ms);
        }
      }
      cycles.finish(_epoch + 700 * _ms);
      expect(cycles.accepted, 0);
      expect(cycles.interrupted, greaterThan(0));
    },
  );

  test(
    'saved bridge batches reproduce accepted cycles and callback ordering',
    () async {
      final captured = _experiment();
      final log = StepCycleBatchLog();
      final recorded = <MotionSample>[];
      for (var ms = 0; ms <= 1000; ms += 40) {
        // The arrival order contains a 20 ms inversion within the buffer.
        final rows = [
          ..._row(ms + 20, _step(ms - 200)),
          ..._row(ms, _step(ms - 220)),
        ];
        final clock = _epoch + (ms + 35) * _ms;
        final batch = MotionBatch(clock, 1, rows, bridgeBatchId: ms ~/ 40 + 1);
        final indices = <MotionSample, int>{};
        for (final sample in batch.inTimestampOrder()) {
          indices[sample] = recorded.length;
          recorded.add(sample);
        }
        log.add(batch, indices, captured);
      }
      const end = _epoch + 1060 * _ms;
      captured.finish(end);
      final trial = MotionTrial(
        label: 'synthetic',
        actualSteps: null,
        startedAtUtc: DateTime.utc(2026),
        startNanos: _epoch,
        endNanos: end,
        end: TrialEnd.stopped,
        state: const MotionState(_epoch, sensors: {}, device: {}),
        samples: recorded,
        rejectedSamples: 0,
        stepAnalysis: {'stepCycleInput': jsonDecode(jsonEncode(log.toJson()))},
      );
      final replay = _experiment();
      await replayStepCycles(trial, replay);
      expect(captured.accepted, 1);
      expect(replay.alignment.toJson(), captured.alignment.toJson());
      expect(
        replay.decisions.map(ExperimentalStepCycles.decisionJson),
        captured.decisions.map(ExperimentalStepCycles.decisionJson),
      );
      final separate = _experiment();
      for (final sample in recorded) {
        separate.add(sample, sample.timestampNanos);
      }
      separate.finish(end);
      expect(
        separate.decisions.map((d) => d.features),
        captured.decisions.map((d) => d.features),
      );
    },
  );
}
