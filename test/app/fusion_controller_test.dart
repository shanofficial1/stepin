import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/ble_scan_controller.dart';
import 'package:way/app/corridor_position_controller.dart';
import 'package:way/app/fusion_controller.dart';
import 'package:way/engine/fusion/ble_reliability.dart';
import 'package:way/engine/fusion/sensor_fusion_service.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/infrastructure/ble/ble_scanner.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/motion/pdr_csv_store.dart';
import 'package:way/infrastructure/motion/positioning_trace.dart';
import 'package:way/presentation/developer/positioning_monitor_page.dart';

import '../fixtures/corridor_localization_replay.dart';
import '../fixtures/pdr_motion_replay.dart';
import '../fixtures/step_detection_replay.dart';

void main() {
  testWidgets(
    'production receives validated IMU steps and resets its epoch after inactivity',
    (tester) async {
      final site = await tester.runAsync(loadSyntheticCorridor);
      final scanner = _Scanner();
      final ble = BleScanController(beacons: site!.beacons, scanner: scanner);
      final localizer = CorridorLocalizer(site);
      final radio = CorridorPositionController(ble, localizer: localizer);
      final imu = StreamController<MotionEvent>(sync: true);
      final controller = FusionController(
        path: site.corridor,
        radio: radio,
        scanner: ble,
        reliability: BleReliabilityEstimator(site, localizer),
        motionEvents: imu.stream,
      );
      addTearDown(() async {
        controller.dispose();
        radio.dispose();
        ble.dispose();
        await imu.close();
        await scanner.stream.close();
      });

      const first = 1000000000;
      imu.add(_active(1, first));
      expect(controller.revision3Preview, isNull);
      expect(controller.revision4Preview, isNull);
      controller.setRevision3Preview(true);
      controller.setRevision4Preview(true);
      final trace = PositioningTrace(DateTime.utc(2026), first);
      expect(controller.attachTrace(trace), isTrue);
      expect(controller.attachTrace(trace), isFalse);
      scanner.stream.add(
        const BleScanState(
          BleScanStatus.scanning,
          first ~/ 1000,
          session: 1,
          startMicros: first ~/ 1000,
        ),
      );
      for (final beacon in site.beacons) {
        scanner.stream.add(
          BleAdvertisement(
            beaconId: beacon.id,
            rssiDbm: syntheticRssi(beacon, 6).round(),
            timestampMicros: first ~/ 1000 + 100,
            session: 1,
          ),
        );
      }
      await tester.pump(const Duration(milliseconds: 110));
      final initial = controller.displayedMetres.value;
      expect(initial, isNotNull);
      tester.view.physicalSize = const Size(1000, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: PositioningMonitorPage(controller: controller, site: site),
        ),
      );
      await tester.pump();
      expect(
        find.textContaining('Calibrated corridor RSSI grid'),
        findsWidgets,
      );
      expect(find.textContaining('Filtered RSSI'), findsWidgets);

      final walk = walking('isolated', [600]);
      for (final frame in walk.frames) {
        imu.add(
          MotionBatch(
            first + frame.time,
            1,
            rawMotion(frame, offsetNanos: first, tilt: 0.7),
          ),
        );
      }
      expect(controller.pdr.acceptedSteps, 1);
      expect(controller.service.alternatives, hasLength(3));
      expect(controller.displayedMetres.value, initial);
      expect(controller.heldAge.value, isNotNull);
      expect(controller.stepDetector?.acceptedCount, 1);
      expect(controller.revision3Preview?.acceptedCount, 1);
      expect(controller.revision4Preview?.acceptedCount, 1);
      await tester.pump(const Duration(milliseconds: 510));
      final counter = find.byKey(const Key('positioning-monitor-step-count'));
      expect(tester.widget<Text>(counter).data, '1');
      final stateBeforeReset = controller.navigationFix.value;
      final readingsBeforeReset = ble
          .readingFor(site.beacons.first.id)
          ?.filteredRssiDbm;
      await tester.ensureVisible(find.text('Reset Counter'));
      await tester.tap(find.text('Reset Counter'));
      await tester.pump();
      expect(tester.widget<Text>(counter).data, '0');
      expect(controller.navigationFix.value, stateBeforeReset);
      expect(
        ble.readingFor(site.beacons.first.id)?.filteredRssiDbm,
        readingsBeforeReset,
      );
      expect(controller.acceptedSteps, 1);
      for (final frame in walking(
        'rotation handling',
        [640],
        vertical: 1.6,
        horizontal: 1.05,
        rotation: 1.4,
      ).frames) {
        final offset = first + walk.frames.last.time + 20000000;
        imu.add(
          MotionBatch(
            offset + frame.time,
            1,
            rawMotion(frame, offsetNanos: offset, tilt: 0.7),
          ),
        );
      }
      expect(controller.pdr.acceptedSteps, 1);
      expect(controller.stepDetector?.rejectedCount, greaterThan(0));
      expect(controller.revision3Preview?.acceptedCount, 2);
      expect(controller.revision4Preview?.acceptedCount, 2);
      controller.detachTrace(trace);
      final trial = trace.finish(
        DiagnosticCsvKind.fusion,
        controller.nowNanos,
        'stop',
      );
      final events = trial.rows.map((row) => row[1]).toList();
      expect(
        events,
        containsAll([
          'ble_packet',
          'imu_raw',
          'imu_processed',
          'step_decision',
          'experimental_step_decision',
          'experimental_step_settings',
          'pdr_predict',
          'fusion_observe',
          'end',
        ]),
      );
      expect(events.where((event) => event == 'pdr_predict'), hasLength(1));
      expect(trial.rows.every((row) => row[2] == first), isTrue);

      const second = 6000000000;
      const suspended = second - 100000000;
      scanner.stream.add(
        const BleScanState(BleScanStatus.inactive, suspended ~/ 1000),
      );
      imu.add(const MotionState(suspended, sensors: {}, device: {}));
      expect(controller.active, isFalse);
      expect(controller.service.decision, FusionDecision.paused);
      expect(controller.revision3Preview, isNull);
      expect(controller.revision4Preview, isNull);

      // Android is free to deliver the IMU resume before the new BLE scan.
      imu.add(_active(2, second));
      scanner.stream.add(
        const BleScanState(
          BleScanStatus.scanning,
          second ~/ 1000,
          session: 2,
          startMicros: second ~/ 1000,
        ),
      );
      expect(controller.service.positionMetres, isNull);
      expect(controller.pdr.acceptedSteps, 0);
      imu.add(const MotionBatch(second + 1000000, 1, []));
      for (final beacon in site.beacons) {
        scanner.stream.add(
          BleAdvertisement(
            beaconId: beacon.id,
            rssiDbm: syntheticRssi(beacon, 10).round(),
            timestampMicros: second ~/ 1000 + 100,
            session: 2,
          ),
        );
      }
      await tester.pump(const Duration(milliseconds: 110));
      expect(controller.displayedMetres.value, closeTo(10, 0.5));
      expect(controller.heldAge.value, isNull);
      expect(controller.revision3Preview?.acceptedCount, 0);
      expect(controller.revision4Preview?.acceptedCount, 0);
      controller.setRevision3Preview(false);
      controller.setRevision4Preview(false);
      expect(controller.revision3Preview, isNull);
      expect(controller.revision4Preview, isNull);
      scanner.stream.add(const BleScanState(BleScanStatus.inactive, 5000000));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

MotionState _active(int session, int nanos) => MotionState(
  nanos,
  session: session,
  startNanos: nanos,
  sensors: {
    for (final sensor in MotionSensor.values)
      sensor: SensorAvailability.streaming,
  },
  device: const {},
);

class _Scanner implements BleScanner {
  final stream = StreamController<BleScanEvent>.broadcast(sync: true);

  @override
  Stream<BleScanEvent> events(BleBeaconFilter filter) => stream.stream;

  @override
  Future<void> perform(BleScanAction action) async {}
}
