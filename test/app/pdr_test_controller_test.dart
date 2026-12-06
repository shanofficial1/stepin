import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/pdr_test_controller.dart';
import 'package:way/domain/path_segment.dart';
import 'package:way/engine/localization/corridor_fix_gate.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/engine/pdr/pdr_service.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/motion/pdr_csv_store.dart';

import '../fixtures/pdr_motion_replay.dart';
import '../fixtures/step_detection_replay.dart';

void main() {
  testWidgets(
    'uses shared BLE, saves on pause and restarts with fresh evidence',
    (tester) async {
      const initial = CorridorTrackingState(
        estimate: CorridorEstimate(
          status: CorridorEstimateStatus.noFreshEvidence,
        ),
        decision: CorridorFixDecision.evidenceHeld,
      );
      final tracker = ValueNotifier(initial);
      final streams = <StreamController<MotionEvent>>[];
      final store = _Store();
      final pdr = PdrService(
        StraightCorridor(
          id: 'corridor',
          start: (x: 0, y: 0),
          end: (x: 10, y: 0),
        ),
      );
      final controller = PdrTestController(
        service: pdr,
        tracking: tracker,
        store: store,
        motionEvents: () {
          final stream = StreamController<MotionEvent>(sync: true);
          streams.add(stream);
          return stream.stream;
        },
      );
      addTearDown(() async {
        controller.dispose();
        tracker.dispose();
        for (final stream in streams) {
          await stream.close();
        }
      });

      const base = 1000000000;
      expect(streams, isEmpty);
      controller.start();
      streams.single.add(_active(1, base));
      tracker.value = _ble(4, base + 200000000);
      expect(pdr.positionMeters, 4);
      await tester.pump();
      final updates = controller.readings.value;
      final fixture = walking('isolated', [600]);
      for (final frame in fixture.frames.where(
        (frame) => frame.time <= 1200000000,
      )) {
        streams.single.add(
          MotionBatch(
            base + frame.time,
            1,
            rawMotion(frame, offsetNanos: base, tilt: 0.65),
          ),
        );
      }
      expect(pdr.acceptedSteps, 1);
      expect(pdr.positionMeters, 4);
      expect(controller.readings.value, updates);
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.readings.value, updates + 1);
      final movedBle = _ble(4.7, base + 1280000000);
      tracker.value = movedBle;
      expect(
        pdr.positionMeters,
        4,
        reason: 'Wait for aligned acceleration past the BLE round',
      );
      for (final frame in fixture.frames.where(
        (frame) => frame.time > 1200000000 && frame.time <= 1300000000,
      )) {
        streams.single.add(
          MotionBatch(
            base + frame.time,
            1,
            rawMotion(frame, offsetNanos: base, tilt: 0.65),
          ),
        );
      }
      expect(pdr.positionMeters, closeTo(4 + pdr.totalWalkingMeters, 1e-9));
      expect(tracker.value, same(movedBle));

      streams.single.add(
        const MotionState(base + 1300000000, sensors: {}, device: {}),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.running, isFalse);
      expect(controller.status, 'Collection paused');
      expect(streams.single.hasListener, isFalse);
      final rows = store.trials.single.rows;
      expect(
        rows.every((row) => row.length == PdrCsvTrial.columns.length),
        isTrue,
      );
      expect(rows.any((row) => row[1] == 'step'), isTrue);
      expect(rows.last[1], 'pause');

      controller.start();
      streams.last.add(_active(2, base + 2000000000));
      expect(pdr.positionMeters, isNull);
      expect(pdr.acceptedSteps, 0);
      streams.last.add(const MotionBatch(base + 2100000000, 1, []));
      tracker.value = _ble(7, base + 2300000000);
      expect(pdr.positionMeters, 7);
      controller.stop();
      await tester.pump(const Duration(milliseconds: 100));
      expect(store.trials, hasLength(2));
    },
  );
}

MotionState _active(int session, int start) => MotionState(
  start,
  session: session,
  startNanos: start,
  sensors: {
    for (final sensor in MotionSensor.values)
      sensor: SensorAvailability.streaming,
  },
  device: const {},
);

CorridorTrackingState _ble(double metres, int time) => CorridorTrackingState(
  estimate: CorridorEstimate(
    status: CorridorEstimateStatus.reliable,
    positionMeters: metres,
    maxResidualInNoiseUnits: 1,
    contributors: {'a': time ~/ 1000 - 10000, 'b': time ~/ 1000},
  ),
  decision: CorridorFixDecision.accepted,
  fix: (positionMeters: metres, timestampMicros: time ~/ 1000),
);

class _Store extends PdrCsvStore {
  final trials = <PdrCsvTrial>[];

  @override
  Future<List<SavedPdrTrial>> list() async => [
    for (final trial in trials) (id: trial.id, startedAt: trial.startedAt),
  ];

  @override
  Future<void> save(PdrCsvTrial trial) async {
    trials.add(trial);
  }
}
