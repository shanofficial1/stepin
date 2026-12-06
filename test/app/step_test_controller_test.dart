import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/step_test_controller.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';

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
