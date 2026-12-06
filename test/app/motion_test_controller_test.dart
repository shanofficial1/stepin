import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/motion_test_controller.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';

void main() {
  const g = MotionProcessor.gravityMetersPerSecondSquared;
  late StreamController<MotionEvent> events;
  late MotionTestController motion;
  late _TrialStore store;
  late int micros;

  void initialize() {
    events = StreamController<MotionEvent>(sync: true);
    store = _TrialStore();
    micros = 0;
    motion = MotionTestController(
      events.stream,
      store,
      clockMicros: () => micros,
    );
  }

  tearDown(() async {
    motion.dispose();
    await events.close();
  });

  testWidgets(
    'throttles notifications, aligns timestamp ties and bounds the trace',
    (tester) async {
      initialize();
      events.add(_active(1, 0, MotionSensor.values));
      await tester.pump();
      var notifications = 0;
      motion.addListener(() => notifications++);
      for (var index = 1; index <= 300; index++) {
        final time = index * 5000000;
        events.add(
          MotionBatch(time, 1, [
            MotionSample(MotionSensor.accelerometer, time, const [0, 0, g + 1]),
            MotionSample(MotionSensor.rotationVector, time, const [0, 0, 0, 1]),
            MotionSample(MotionSensor.gyroscope, time, const [3, 4, 0]),
          ]),
        );
      }
      expect(notifications, 0);
      expect(
        motion.latestAcceleration?.metersPerSecondSquared,
        closeTo(1, 1e-9),
      );
      expect(motion.rotationRate, 5);
      expect(motion.trace.length, MotionTestController.traceCapacity);
      await tester.pump(const Duration(milliseconds: 100));
      expect(notifications, 1);

      micros = 5000000;
      await tester.pump(const Duration(milliseconds: 100));
      expect(motion.rotationRate, isNull);
      expect(motion.trace, isEmpty);
      events.add(_paused(7000000000));
    },
  );

  testWidgets(
    'pause saves zero steps; resume requires new orientation and ignores old samples',
    (tester) async {
      initialize();
      events.add(
        _active(1, 0, [
          MotionSensor.gyroscope,
          MotionSensor.accelerometer,
          MotionSensor.rotationVector,
        ]),
      );
      motion.start('Standing upright', 0);
      events.add(
        const MotionBatch(20, 1, [
          MotionSample(MotionSensor.rotationVector, 10, [0, 0, 0, 1]),
          MotionSample(MotionSensor.accelerometer, 20, [0, 0, g]),
          MotionSample(MotionSensor.gyroscope, 20, [0, 0, double.nan]),
        ]),
      );
      expect(motion.trace, isNotEmpty);
      events.add(_paused(30));
      events.add(_paused(35));
      await tester.pump();
      expect(motion.trace, isEmpty);
      expect(motion.recording, isFalse);
      expect(motion.canStart, isFalse);
      final saved = store.trials.values.single;
      expect(saved.actualSteps, 0);
      expect(saved.end, TrialEnd.interrupted);
      expect(saved.rejectedSamples, 1);
      expect(saved.samples.map((sample) => sample.timestampNanos), [10, 20]);

      events.add(
        _active(2, 40, [
          MotionSensor.accelerometer,
          MotionSensor.rotationVector,
        ]),
      );
      events.add(
        const MotionBatch(50, 1, [
          MotionSample(MotionSensor.rotationVector, 50, [0, 0, 0, 1]),
        ]),
      );
      events.add(_active(1, 45, MotionSensor.values));
      events.add(
        const MotionBatch(55, 2, [
          MotionSample(MotionSensor.accelerometer, 55, [0, 0, g]),
        ]),
      );
      expect(motion.state?.session, 2);
      expect(motion.recording, isFalse);
      expect(motion.latestAcceleration?.orientation, OrientationStatus.missing);
      expect(motion.rotationRate, isNull);
      events.add(_paused(60));
    },
  );

  testWidgets(
    'missing sensors degrade and linear acceleration rotates directly',
    (tester) async {
      initialize();
      events.add(_active(1, 1, []));
      expect(motion.canStart, isFalse);
      expect(motion.accelerationSource, isNull);
      events.add(
        _active(2, 10, [
          MotionSensor.linearAcceleration,
          MotionSensor.rotationVector,
        ]),
      );
      expect(motion.accelerationSource, MotionSensor.linearAcceleration);
      events.add(
        const MotionBatch(20, 2, [
          MotionSample(MotionSensor.rotationVector, 20, [0, 0, 0, 1]),
          MotionSample(MotionSensor.linearAcceleration, 20, [0, 0, 2]),
        ]),
      );
      expect(motion.latestAcceleration?.metersPerSecondSquared, 2);
      expect(motion.rotationRate, isNull);
      events.add(_paused(30));
    },
  );

  testWidgets(
    'a trial stops at the time limit and accepts a step count afterwards',
    (tester) async {
      initialize();
      events.add(_active(1, 0, [MotionSensor.accelerometer]));
      motion.start('Stationary', null);
      events.add(
        const MotionBatch(100, 1, [
          MotionSample(MotionSensor.accelerometer, 100, [0, 0, g]),
        ]),
      );
      micros = 61000000;
      await tester.pump(const Duration(milliseconds: 100));
      expect(motion.recording, isFalse);
      final trial = store.trials.values.single;
      expect(trial.end, TrialEnd.limitReached);
      expect(trial.endNanos, MotionTestController.trialDurationNanos);
      expect(trial.actualSteps, isNull);
      motion.saveSteps(0);
      await tester.pump();
      expect(store.trials[trial.id]?.actualSteps, 0);
      expect(store.trials[trial.id]?.samples.single.timestampNanos, 100);
      events.add(_paused(62000000000));
    },
  );
}

MotionState _active(int session, int time, List<MotionSensor> available) =>
    MotionState(
      time,
      session: session,
      startNanos: time,
      device: const {},
      sensors: {
        for (final sensor in MotionSensor.values)
          sensor: available.contains(sensor)
              ? SensorAvailability.streaming
              : SensorAvailability.missing,
      },
    );

MotionState _paused(int time) =>
    MotionState(time, sensors: const {}, device: const {});

class _TrialStore extends MotionTrialStore {
  final trials = <String, MotionTrial>{};

  @override
  Future<List<SavedMotionTrial>> list() async => [];

  @override
  Future<void> save(MotionTrial trial) async => trials[trial.id] = trial;
}
