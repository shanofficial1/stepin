import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';

void main() {
  test(
    'archives replay rows, saves zero steps, and retains the newest trials',
    () async {
      final folder = await Directory.systemTemp.createTemp('way-motion-test-');
      addTearDown(() => folder.delete(recursive: true));
      final store = MotionTrialStore(
        directory: () async => folder,
        retention: 2,
      );
      final first = _trial('First', 10);
      final second = _trial('45° stationary', 20);
      final third = _trial('Third', 30);
      await Future.wait([
        store.save(first),
        store.save(second),
        store.save(third),
      ]);
      await store.save(second.withSteps(0));
      final reopened = MotionTrialStore(
        directory: () async => folder,
        retention: 2,
      );
      final trials = await reopened.list();
      expect(trials.map((trial) => trial.id), [third.id, second.id]);
      expect(trials.last.actualSteps, 0);
      expect(trials.last.label, '45° stationary');

      final file = File(
        '${folder.path}${Platform.pathSeparator}${trials.last.id}',
      );
      final lines = await file.readAsLines();
      final header = jsonDecode(lines.first) as Map<String, Object?>;
      expect(header['clock'], 'androidElapsedRealtimeNanos');
      expect(header['schemaVersion'], 1);
      expect(header['startNanos'], 9007199254740992);
      expect(header['endReason'], 'interrupted');
      expect(header['sampleCount'], 3);
      expect(header['actualSteps'], 0);
      expect(lines.skip(1).map(jsonDecode), [
        ['rotationVector', 9007199254740993, 0, 0, 0, 1, -1],
        ['accelerometer', 9007199254740994, 0, 0, 9.80665],
        ['gyroscope', 9007199254740995, 0, 0, 0.5],
      ]);
      expect(await folder.list().length, 2);
      final phaseFiveReplay = await reopened.read(second.id);
      expect(phaseFiveReplay.actualSteps, 0);
      expect(phaseFiveReplay.samples.last.values, [0, 0, 0.5]);
      expect(phaseFiveReplay.samples.first.timestampNanos, 9007199254740993);
    },
  );
  test(
    'step archives keep raw replay rows ahead of the decision annotation',
    () async {
      final folder = await Directory.systemTemp.createTemp('way-step-test-');
      addTearDown(() => folder.delete(recursive: true));
      final store = MotionTrialStore(directory: () async => folder);
      final trial = _trial(
        'Step test',
        40,
        analysis: {'acceptedSteps': 1},
        withArrival: true,
      );
      await store.save(trial);
      final lines = await File(
        '${folder.path}${Platform.pathSeparator}${trial.id}',
      ).readAsLines();
      expect(jsonDecode(lines.last), {
        'stepAnalysis': {'acceptedSteps': 1},
      });
      expect(jsonDecode(lines.first)['schemaVersion'], 2);
      final restored = await MotionTrialStore.readExportFile(
        File('${folder.path}${Platform.pathSeparator}${trial.id}'),
      );
      expect(restored.samples, hasLength(3));
      expect(restored.samples.last.arrivalNanos, 9007199254740996);
      expect(restored.samples.last.batchNanos, 9007199254740997);
      expect(restored.stepAnalysis, {'acceptedSteps': 1});
    },
  );
}

MotionTrial _trial(
  String label,
  int millis, {
  Map<String, Object?>? analysis,
  bool withArrival = false,
}) => MotionTrial(
  label: label,
  actualSteps: null,
  startedAtUtc: DateTime.utc(2026, 12, 5, 0, 0, 0, millis),
  startNanos: 9007199254740992,
  endNanos: 9007199254740996,
  end: TrialEnd.interrupted,
  state: const MotionState(
    9007199254740992,
    sensors: {},
    device: {'model': 'Test phone'},
  ),
  samples: [
    const MotionSample(MotionSensor.rotationVector, 9007199254740993, [
      0,
      0,
      0,
      1,
      -1,
    ]),
    const MotionSample(MotionSensor.accelerometer, 9007199254740994, [
      0,
      0,
      9.80665,
    ]),
    MotionSample(
      MotionSensor.gyroscope,
      9007199254740995,
      const [0, 0, 0.5],
      arrivalNanos: withArrival ? 9007199254740996 : null,
      batchNanos: withArrival ? 9007199254740997 : null,
    ),
  ],
  rejectedSamples: 0,
  stepAnalysis: analysis,
);
