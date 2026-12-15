import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/step_comparison_export.dart';
import 'package:way/app/step_test_controller.dart';
import 'package:way/app/step_trial_analysis.dart';
import 'package:way/engine/motion/experimental_step_cycles.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';
import 'package:way/infrastructure/motion/native_step_source.dart';

import '../fixtures/step_detection_replay.dart';

void main() {
  testWidgets(
    'live counts, pauses and saves raw samples and decisions for replay',
    (tester) async {
      final streams = <StreamController<MotionEvent>>[];
      final store = _Store();
      final test = StepTestController(() {
        final events = StreamController<MotionEvent>(sync: true);
        streams.add(events);
        return events.stream;
      }, store);
      addTearDown(() async {
        test.dispose();
        for (final stream in streams) {
          await stream.close();
        }
      });

      expect(streams, isEmpty);
      test.start();
      streams.single.add(_active(1, 0));
      await tester.pump();
      final readingUpdates = test.updates.value;
      final fixture = walking('two steps', [580, 600]);
      for (final frame in fixture.frames) {
        streams.single.add(
          MotionBatch(frame.time, 1, [
            MotionSample(MotionSensor.accelerometer, frame.time, [
              frame.horizontal!,
              0,
              MotionProcessor.gravityMetersPerSecondSquared + frame.vertical!,
            ]),
            MotionSample(MotionSensor.gyroscope, frame.time, [
              0,
              math.sqrt(frame.gyroSquared!),
              0,
            ]),
            MotionSample(MotionSensor.rotationVector, frame.time, const [
              0,
              0,
              0,
              1,
            ]),
          ]),
        );
      }
      expect(test.detector?.acceptedCount, 2);
      expect(test.updates.value, readingUpdates);
      await tester.pump(const Duration(milliseconds: 100));
      expect(test.updates.value, readingUpdates + 1);
      final end = fixture.frames.last.time;
      streams.single.add(MotionState(end, sensors: const {}, device: const {}));
      await tester.pump(const Duration(milliseconds: 100));
      expect(test.running, isFalse);
      expect(streams.single.hasListener, isFalse);
      expect(test.busy, isFalse);
      final trial = store.trials.values.single;
      expect(trial.end, TrialEnd.interrupted);
      expect(trial.samples.length, fixture.frames.length * 3);
      expect(trial.stepAnalysis?['acceptedSteps'], 2);

      test.reset();
      expect(test.detector, isNull);
      await test.replay(test.saved.single);
      expect(test.detector?.acceptedCount, 2);
      expect(test.replayLabel, trial.label);
      expect(streams, hasLength(1));

      test.start();
      streams.last.add(_active(2, end + 1));
      expect(test.detector?.acceptedCount, 0);
      streams.last.add(MotionBatch(end + 2, 1, const []));
      expect(test.sampleCount, 0);
      test.stop();
      await tester.pump(const Duration(milliseconds: 100));
      expect(streams.last.hasListener, isFalse);
    },
  );

  testWidgets('reports missing rotation and stops acquisition', (tester) async {
    final events = StreamController<MotionEvent>(sync: true);
    final store = _Store();
    final test = StepTestController(() => events.stream, store);
    addTearDown(() async {
      test.dispose();
      await events.close();
    });
    test.start();
    events.add(
      const MotionState(
        0,
        session: 1,
        startNanos: 0,
        sensors: {
          MotionSensor.linearAcceleration: SensorAvailability.streaming,
        },
        device: {},
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(test.status, 'Rotation vector unavailable');
    expect(test.running, isFalse);
    expect(events.hasListener, isFalse);
    expect(store.trials, isEmpty);
  });

  testWidgets(
    'comparison shares one IMU input and replays saved native events without subscribing',
    (tester) async {
      final imu = StreamController<MotionEvent>(sync: true);
      final native = StreamController<NativeStepEvent>(sync: true);
      final store = _Store();
      var imuSubscriptions = 0;
      var nativeSubscriptions = 0;
      final test =
          StepTestController(
              () {
                imuSubscriptions++;
                return imu.stream;
              },
              store,
              nativeEvents: () {
                nativeSubscriptions++;
                return native.stream;
              },
            )
            ..comparisonEnabled = true
            ..cycleForest = StepCycleForest.fromJson(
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
      addTearDown(() async {
        test.dispose();
        await imu.close();
        await native.close();
      });
      const epoch = 5000000000;
      test.start(countdown: 3);
      imu.add(_active(1, epoch));
      native.add(
        const NativeStepState(epoch, {
          NativeStepSensor.detector: NativeStepAvailability.streaming,
          NativeStepSensor.counter: NativeStepAvailability.streaming,
        }),
      );
      native.add(
        const NativeStepReading(
          NativeStepSensor.counter,
          epoch - 1,
          epoch,
          100,
        ),
      );
      expect(test.countdownSeconds, 3);
      expect(test.analysis, isNull);
      await tester.pump(const Duration(seconds: 3));
      final start = test.trialStartNanos!;
      expect(imuSubscriptions, 1);
      expect(nativeSubscriptions, 1);
      expect(test.analysis!.runs, hasLength(4));
      imu.add(
        MotionBatch(start + 100000000, 1, [
          MotionSample(MotionSensor.accelerometer, start + 20000000, const [
            0,
            0,
            9.80665,
          ], accuracy: 2),
          MotionSample(MotionSensor.rotationVector, start, const [
            0,
            0,
            0,
            1,
          ], accuracy: 3),
        ], bridgeBatchId: 71),
      );
      native.add(
        NativeStepReading(
          NativeStepSensor.detector,
          start + 40000000,
          start + 80000000,
          1,
        ),
      );
      native.add(
        NativeStepReading(
          NativeStepSensor.counter,
          start + 40000000,
          start + 90000000,
          101,
        ),
      );
      test.stop();
      await tester.pump();
      expect(imu.hasListener, isFalse);
      expect(native.hasListener, isFalse);
      final recorded = store.trials.values.single;
      expect(recorded.actualSteps, isNull);
      expect(recorded.samples, hasLength(2));
      final cycleInput = recorded.stepAnalysis!['stepCycleInput'] as Map;
      expect(
        (cycleInput['batches'] as List).single,
        containsPair('bridgeBatchId', 71),
      );
      expect((cycleInput['batches'] as List).single['rows'], [
        [1, 2],
        [0, 3],
      ]);
      expect(
        test.nativeTrial?.counterDelta(recorded.startNanos, recorded.endNanos),
        1,
      );
      expect(
        test.nativeTrial?.detectorCount(recorded.startNanos, recorded.endNanos),
        1,
      );
      await test.replay(test.saved.single);
      expect(test.stepCycles, isNotNull);
      await test.saveGroundTruth(recorded, parseStepCount('0'), const []);
      expect(test.saved.single.actualSteps, 0);
      expect(test.actualSteps, 0);
      expect(test.footfalls, isEmpty);
      await test.saveGroundTruth(
        store.trials.values.single,
        1,
        parseFootfallOffsets('40'),
      );
      expect(test.footfalls, [start + 40000000]);
      final annotated = store.trials.values.single;
      expect(annotated.samples, same(recorded.samples));
      expect(annotated.stepAnalysis!['groundTruthSource'], 'manual');
      final csv = await buildStepComparisonCsv(
        annotated,
        includeRevision4: true,
        cycleForest: test.cycleForest,
      );
      expect(
        csv!.rows.any((row) => row.contains('ground_truth_footfall')),
        isTrue,
      );
      expect(
        csv.rows.any((row) => row.contains(StepTrialAlgorithm.revision4.title)),
        isTrue,
      );
      expect(
        csv.rows.any((row) => row.contains('experimental_cycle_replay')),
        isTrue,
      );
      expect(
        test.nativeTrial?.detectorCount(recorded.startNanos, recorded.endNanos),
        1,
      );
      expect(test.detector?.acceptedCount, 0);
      expect(imuSubscriptions, 1);
      expect(nativeSubscriptions, 1);
    },
  );

  test('invalid and duplicate ground truth is actionable', () {
    expect(parseStepCount(''), isNull);
    expect(parseStepCount('0'), 0);
    expect(() => parseStepCount('-1'), throwsFormatException);
    expect(() => parseStepCount('two'), throwsFormatException);
    expect(parseFootfallOffsets('900, 200'), [200, 900]);
    expect(() => parseFootfallOffsets('200, 200'), throwsFormatException);
    expect(() => parseFootfallOffsets('70000'), throwsFormatException);
  });
}

MotionState _active(int session, int time) => MotionState(
  time,
  session: session,
  startNanos: time,
  sensors: {
    for (final sensor in MotionSensor.values)
      sensor: SensorAvailability.streaming,
  },
  device: const {},
);

class _Store extends MotionTrialStore {
  final trials = <String, MotionTrial>{};

  @override
  Future<List<SavedMotionTrial>> list() async => [
    for (final trial in trials.values)
      (
        id: trial.id,
        label: trial.label,
        actualSteps: trial.actualSteps,
        sampleCount: trial.samples.length,
      ),
  ];

  @override
  Future<void> save(MotionTrial trial) async {
    trials[trial.id] = trial;
  }

  @override
  Future<MotionTrial> read(String id) async => trials[id]!;
}
