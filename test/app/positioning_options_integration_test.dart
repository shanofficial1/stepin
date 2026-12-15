import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/ble_scan_controller.dart';
import 'package:way/app/corridor_position_controller.dart';
import 'package:way/app/fusion_controller.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/distance_calibration.dart';
import 'package:way/config/navigation_tuning.dart';
import 'package:way/config/positioning_options.dart';
import 'package:way/config/site_config.dart';
import 'package:way/engine/fusion/ble_reliability.dart';
import 'package:way/engine/pdr/beacon_direction.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/infrastructure/ble/ble_scanner.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/navigation_store.dart';

import '../fixtures/corridor_localization_replay.dart';
import '../fixtures/pdr_motion_replay.dart';
import '../fixtures/step_detection_replay.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SiteConfig site;
  setUpAll(() async {
    site = await loadSyntheticCorridor();
  });

  test('all four filter modes and independent switches persist in the production storage format', () async {
    const channel = MethodChannel('com.way.indoornav.way/map_references');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? saved;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readPositioningOptions') return saved;
      expect(call.method, 'writePositioningOptions');
      saved = call.arguments as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const store = NavigationStore();
    final defaults = await store.loadPositioningOptions();
    expect(defaults.filter, BleFilterMode.adaptive);
    expect(defaults.distanceFilter, EstimatedDistanceMode.normal);
    expect(defaults.estimator, PositionEstimationMode.normal);
    expect(defaults.stationaryHold, isFalse);
    expect(defaults.mode, PositioningMode.normal);
    expect(defaults.usesStepPriority, isFalse);
    expect(BleFilterMode.values, hasLength(4));
    for (final mode in BleFilterMode.values) {
      await store.savePositioningOptions(
        PositioningOptions(
          stepDetection: false,
          stepUpdates: true,
          direction: StepDirectionMode.ble,
          filter: mode,
          incrementInterval: const Duration(milliseconds: 200),
          distanceFilter: EstimatedDistanceMode.halfMetre,
          estimator: PositionEstimationMode.nearestTwo,
          stationaryHold: true,
          mode: PositioningMode.stepPriority,
          correctionValidation: const Duration(milliseconds: 3500),
          correctionDisagreementMetres: 2.5,
          correctionAgreementMetres: .8,
        ),
      );
      final loaded = await store.loadPositioningOptions();
      expect(loaded.stepDetection, isFalse);
      expect(loaded.stepUpdates, isTrue);
      expect(loaded.filter, mode);
      expect(loaded.direction, StepDirectionMode.ble);
      expect(loaded.incrementInterval, const Duration(milliseconds: 200));
      expect(loaded.distanceFilter, EstimatedDistanceMode.halfMetre);
      expect(loaded.estimator, PositionEstimationMode.nearestTwo);
      expect(loaded.stationaryHold, isTrue);
      expect(loaded.mode, PositioningMode.stepPriority);
      expect(loaded.usesStepPriority, isFalse);
      expect(loaded.copyWith(stepDetection: true).usesStepPriority, isTrue);
      expect(loaded.correctionValidation.inMilliseconds, 3500);
      expect(loaded.correctionDisagreementMetres, 2.5);
      expect(loaded.correctionAgreementMetres, .8);
    }
    saved = '{"version":1,"estimator":"nearestTwo"}';
    expect(
      (await store.loadPositioningOptions()).estimator.label,
      'Two-Beacon Distance Ratio',
    );
    for (final method in PositionEstimationMode.values) {
      await store.savePositioningOptions(defaults.copyWith(estimator: method));
      expect((await store.loadPositioningOptions()).estimator, method);
    }
  });

  for (final method in PositionEstimationMode.values.where(
    (mode) => mode.usesBeaconPair,
  )) {
    testWidgets(
      'Step-Priority acquires and corrects positions with ${method.label}',
      (tester) async {
        final bundled = (await tester.runAsync(
          () => loadBundledSiteConfig(rootBundle),
        ))!;
        final deployment = bundled.withBeaconCalibrations({
          for (final beacon in bundled.beacons)
            beacon.id: ?fixedDistanceCalibration(
              DistanceCalibrationMode.original,
              beacon.macAddress,
            ),
        });
        final scanner = _Scanner();
        final clock = _Clock();
        addTearDown(scanner.eventsController.close);
        final options = PositioningOptions(
          mode: PositioningMode.stepPriority,
          filter: BleFilterMode.raw,
          distanceFilter: EstimatedDistanceMode.tenthMetre,
          estimator: method,
        );
        final ble = BleScanController(
          beacons: deployment.beacons,
          scanner: scanner,
          options: options,
          clock: clock,
        );
        final localizer = CorridorLocalizer(deployment);
        final radio = CorridorPositionController(ble, localizer: localizer);
        final fusion = FusionController(
          path: deployment.corridor,
          radio: radio,
          scanner: ble,
          reliability: BleReliabilityEstimator(deployment, localizer),
          site: deployment,
          tuning: const NavigationTuning(values: {'validation': 1.5}),
          options: options,
        );
        try {
          scanner.start(1000000);
          Future<void> round(int stamp, int b2, int b3) async {
            clock.elapsedMicroseconds = stamp - 1000000;
            scanner.packet('B2', b2, stamp);
            scanner.packet('B3', b3, stamp);
            await tester.pump(const Duration(milliseconds: 120));
          }

          await round(1010000, -69, -49);
          expect(fusion.displayedMetres.value, isNull);
          expect(
            ble.readingFor('B2')?.distance,
            ble.readingFor('B2')?.convertedDistance,
          );
          await round(1280000, -79, -63);
          final d2 = ble.readingFor('B2')!.convertedDistance!.metres;
          final d3 = ble.readingFor('B3')!.convertedDistance!.metres;
          expect(ble.readingFor('B2')?.distance?.metres, lessThan(d2));
          expect(radio.nearestTwoReadings!['B2']!.estimate.metres, d2);
          for (final stamp in [1840000, 2390000, 2950000]) {
            await round(stamp, -79, -63);
          }
          expect(
            fusion.displayedMetres.value,
            closeTo(
              9.6 +
                  (method == PositionEstimationMode.nearestBeacon
                      ? d2
                      : 9.6 * (d2 / (d2 + d3))),
              .001,
            ),
          );
          expect(fusion.quality?.estimate.nearestTwo?.method, method);
          expect(radio.acquiringStepPriorityOrigin, isFalse);
          expect(ble.readingFor('B2')?.distance?.metres, d2);
          expect(ble.readingFor('B3')?.distance?.metres, d3);
          final origin = fusion.displayedMetres.value!;
          await round(3080000, -84, -54);
          expect(fusion.displayedMetres.value, origin);
          for (var i = 1; i <= 68; i++) {
            await round(3080000 + 130000 * i, -84, -54);
          }
          expect(fusion.displayedMetres.value, greaterThan(origin + 2));
          expect(fusion.quality?.estimate.nearestTwo?.method, method);
          expect(scanner.subscriptions, 1);
        } finally {
          fusion.dispose();
          radio.dispose();
          ble.dispose();
        }
      },
    );
  }

  testWidgets(
    'nearest two feeds the production fix from independently limited ranges',
    (tester) async {
      final bundled = (await tester.runAsync(
        () => loadBundledSiteConfig(rootBundle),
      ))!;
      final deployment = bundled.withBeaconCalibrations({
        for (final beacon in bundled.beacons)
          beacon.id: ?fixedDistanceCalibration(
            DistanceCalibrationMode.original,
            beacon.macAddress,
          ),
      });
      final scanner = _Scanner();
      addTearDown(scanner.eventsController.close);
      final clock = _Clock();
      const options = PositioningOptions(
        filter: BleFilterMode.raw,
        distanceFilter: EstimatedDistanceMode.halfMetre,
        estimator: PositionEstimationMode.nearestTwo,
      );
      final ble = BleScanController(
        beacons: deployment.beacons,
        scanner: scanner,
        clock: clock,
        options: options,
      );
      final localizer = CorridorLocalizer(deployment);
      final radio = CorridorPositionController(ble, localizer: localizer);
      final fusion = FusionController(
        path: deployment.corridor,
        radio: radio,
        scanner: ble,
        reliability: BleReliabilityEstimator(deployment, localizer),
        options: options,
        tuning: const NavigationTuning(),
        site: deployment,
      );
      try {
        scanner.start(1000000);
        scanner.packet('B1', -86, 1010000);
        scanner.packet('B2', -82, 1010000);
        scanner.packet('B3', -63, 1010000);
        clock.elapsedMicroseconds = 120000;
        await tester.pump(const Duration(milliseconds: 110));
        final d2 = ble.readingFor('B2')!.distance!.metres;
        final d3 = ble.readingFor('B3')!.distance!.metres;
        final first = 9.6 + 9.6 * d2 / (d2 + d3);
        expect(fusion.quality?.usedBeaconIds, ['B2', 'B3']);
        expect(fusion.displayedMetres.value, closeTo(first, 1e-9));
        scanner.packet('B2', -87, 1280000);
        clock.elapsedMicroseconds = 300000;
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 110));
        final limited = ble.readingFor('B2')!;
        expect(limited.filteredRssiDbm, -87);
        expect(limited.convertedDistance!.metres, greaterThan(d2 + .5));
        expect(limited.distance?.metres, closeTo(d2 + .5, 1e-9));
        expect(ble.readingFor('B3')?.distance?.metres, d3);
        expect(
          fusion.displayedMetres.value,
          closeTo(9.6 + 9.6 * (d2 + .5) / (d2 + .5 + d3), 1e-9),
        );
        ble.applyFilterOptions(
          options.copyWith(distanceFilter: EstimatedDistanceMode.normal),
        );
        expect(ble.readingFor('B2')?.filteredRssiDbm, -87);
        expect(ble.readingFor('B2')?.distance, limited.convertedDistance);
        expect(scanner.subscriptions, 1);
      } finally {
        fusion.dispose();
        radio.dispose();
        ble.dispose();
      }
    },
  );

  testWidgets(
    'per-beacon increment timers hold between ticks, expire and reset safely on mode change',
    (tester) async {
      final scanner = _Scanner();
      final clock = _Clock();
      const options = PositioningOptions(
        filter: BleFilterMode.halfDb,
        incrementInterval: Duration(milliseconds: 200),
      );
      final ble = BleScanController(
        beacons: site.beacons,
        scanner: scanner,
        options: options,
        clock: clock,
        staleTimeout: const Duration(milliseconds: 500),
      );
      final a = site.beacons.first.id, b = site.beacons[1].id;
      scanner.start(0);
      scanner.packet(a, -40, 1000);
      scanner.packet(b, -71, 1000);
      scanner.packet(a, -47, 20000);
      scanner.packet(a, -45, 40000);
      scanner.packet(b, -60, 40000);
      clock.elapsedMicroseconds = 100000;
      await tester.pump(const Duration(milliseconds: 100));
      expect(ble.readingFor(a)?.filteredRssiDbm, -40);
      expect(ble.readingFor(b)?.filteredRssiDbm, -71);
      clock.elapsedMicroseconds = 205000;
      await tester.pump(const Duration(milliseconds: 100));
      expect(ble.readingFor(a)?.filteredRssiDbm, -40.5);
      expect(ble.readingFor(b)?.filteredRssiDbm, -70.5);
      expect(ble.readingFor(a)?.incrementDb, -.5);
      clock.elapsedMicroseconds = 545000;
      await tester.pump(const Duration(milliseconds: 400));
      expect(ble.readingFor(a)?.filteredRssiDbm, isNull);
      expect(ble.readingFor(a)?.rawDistance, isNotNull);
      ble.applyFilterOptions(options.copyWith(filter: BleFilterMode.raw));
      expect(ble.readingFor(b)?.rssiDbm, -60);
      expect(ble.readingFor(b)?.filteredRssiDbm, isNull);
      scanner.packet(b, -75, 546000);
      expect(ble.readingFor(b)?.filteredRssiDbm, -75);
      scanner.packet(b, -54, 547000);
      expect(ble.readingFor(b)?.filteredRssiDbm, -54);
      expect(ble.readingFor(b)?.distance, ble.readingFor(b)?.rawDistance);
      expect(scanner.subscriptions, 1);
      ble.dispose();
      await scanner.eventsController.close();
    },
  );

  testWidgets(
    'Step-Priority uses live BLE direction and preserves the fixed displacement',
    (tester) async {
      final scanner = _Scanner();
      final clock = _Clock();
      final motion = StreamController<MotionEvent>(sync: true);
      addTearDown(scanner.eventsController.close);
      addTearDown(motion.close);
      const options = PositioningOptions(
        mode: PositioningMode.stepPriority,
        filter: BleFilterMode.raw,
      );
      final ble = BleScanController(
        beacons: site.beacons,
        scanner: scanner,
        clock: clock,
        options: options,
      );
      final localizer = CorridorLocalizer(site);
      final radio = CorridorPositionController(ble, localizer: localizer);
      final fusion = FusionController(
        path: site.corridor,
        radio: radio,
        scanner: ble,
        reliability: BleReliabilityEstimator(site, localizer),
        motionEvents: motion.stream,
        tuning: const NavigationTuning(
          relaxed: false,
          values: {'validation': 1.5, 'step': .9},
        ),
        site: site,
        options: options,
        headingAlignment: () => (corridorDegrees: 180, offsetDegrees: 0),
      );
      try {
        scanner.start(1000000);
        Future<void> round(double metres, int stamp) async {
          clock.elapsedMicroseconds = stamp - 1000000;
          for (final beacon in site.beacons) {
            scanner.packet(
              beacon.id,
              syntheticRssi(beacon, metres).round(),
              stamp,
            );
          }
          await tester.pump(const Duration(milliseconds: 110));
        }

        for (final stamp in [1010000, 1670000, 2330000, 2990000]) {
          await round(6, stamp);
        }
        final initial = fusion.displayedMetres.value!;
        await round(7, 3650000);
        await round(8, 4310000);
        expect(fusion.corridorDirection, CorridorDirection.towardB3);
        expect(fusion.displayedMetres.value, initial);
        const begin = 4400000000;
        motion.add(
          const MotionState(
            begin,
            session: 1,
            startNanos: begin,
            sensors: {
              MotionSensor.accelerometer: SensorAvailability.streaming,
              MotionSensor.rotationVector: SensorAvailability.streaming,
            },
            device: {},
          ),
        );
        for (final frame in walking('isolated', [600]).frames) {
          motion.add(
            MotionBatch(begin + frame.time, 1, [
              for (final sample in rawMotion(
                frame,
                offsetNanos: begin,
                tilt: .7,
              ))
                MotionSample(
                  sample.sensor,
                  sample.timestampNanos,
                  sample.values,
                  accuracy: 3,
                ),
            ]),
          );
        }
        expect(fusion.acceptedSteps, 1);
        expect(fusion.lastStepDirection?.source, 'BLE movement toward B3');
        expect(fusion.lastAppliedStepMetres, closeTo(.5, 1e-9));
        expect(fusion.displayedMetres.value, closeTo(initial + .5, 1e-9));
      } finally {
        fusion.dispose();
        radio.dispose();
        ble.dispose();
      }
    },
  );

  testWidgets(
    'production steps move once with heading, count alone when requested and allow BLE-only updates',
    (tester) async {
      final scanner = _Scanner();
      final motion = StreamController<MotionEvent>(sync: true);
      addTearDown(scanner.eventsController.close);
      addTearDown(motion.close);
      const options = PositioningOptions(filter: BleFilterMode.raw);
      final ble = BleScanController(
        beacons: site.beacons,
        scanner: scanner,
        options: options,
      );
      final localizer = CorridorLocalizer(site);
      final radio = CorridorPositionController(ble, localizer: localizer);
      final fusion = FusionController(
        path: site.corridor,
        radio: radio,
        scanner: ble,
        reliability: BleReliabilityEstimator(site, localizer),
        motionEvents: motion.stream,
        tuning: const NavigationTuning(relaxed: false),
        site: site,
        options: options,
        headingAlignment: () => (corridorDegrees: 0, offsetDegrees: 0),
      );
      const origin = 1000000000;
      motion.add(
        const MotionState(
          origin,
          session: 1,
          startNanos: origin,
          sensors: {
            MotionSensor.accelerometer: SensorAvailability.streaming,
            MotionSensor.rotationVector: SensorAvailability.streaming,
          },
          device: {},
        ),
      );
      scanner.start(origin ~/ 1000);
      void positionAt(double metres, int stamp) {
        for (final beacon in site.beacons) {
          scanner.packet(
            beacon.id,
            syntheticRssi(beacon, metres).round(),
            stamp,
          );
        }
      }

      positionAt(6, 1001000);
      await tester.pump(const Duration(milliseconds: 110));
      final start = fusion.displayedMetres.value!;
      void walk(int base) {
        for (final frame in walking('isolated', [600]).frames) {
          motion.add(
            MotionBatch(base + frame.time, 1, [
              for (final sample in rawMotion(
                frame,
                offsetNanos: base,
                tilt: .7,
              ))
                MotionSample(
                  sample.sensor,
                  sample.timestampNanos,
                  sample.values,
                  accuracy: 3,
                ),
            ]),
          );
        }
      }

      walk(origin + 10000000);
      expect(fusion.acceptedSteps, 1);
      expect(fusion.pdr.acceptedSteps, 1);
      expect(fusion.lastAppliedStepMetres, closeTo(.5, 1e-8));
      expect(fusion.displayedMetres.value, closeTo(start + .5, 1e-8));
      final predicted = fusion.displayedMetres.value;
      fusion.applyPositioningOptions(options.copyWith(stepUpdates: false));
      walk(origin + 2500000000);
      expect(fusion.acceptedSteps, 2);
      expect(fusion.pdr.acceptedSteps, 1);
      expect(fusion.displayedMetres.value, predicted);
      expect(
        fusion.lastStepDisposition,
        'Step-based position updates disabled',
      );
      fusion.applyPositioningOptions(options.copyWith(stepDetection: false));
      walk(origin + 5000000000);
      expect(fusion.acceptedSteps, 2);
      final precedingHeading = fusion.phoneHeading.value!;
      final headingAt = origin + 7500000000;
      motion.add(
        MotionBatch(headingAt, 1, [
          MotionSample(MotionSensor.rotationVector, headingAt, [
            0,
            0,
            -1,
            0,
          ], accuracy: 3),
        ]),
      );
      expect(fusion.phoneHeading.value, isNotNull);
      expect(
        (fusion.phoneHeading.value! - precedingHeading).abs(),
        greaterThan(30),
      );
      expect(fusion.displayedMetres.value, predicted);
      positionAt(8, 8900000);
      await tester.pump(const Duration(milliseconds: 120));
      expect(fusion.displayedMetres.value, closeTo(8, .5));
      fusion.dispose();
      radio.dispose();
      ble.dispose();
    },
  );
}

class _Scanner implements BleScanner {
  final eventsController = StreamController<BleScanEvent>.broadcast(sync: true);
  int subscriptions = 0;

  @override
  Stream<BleScanEvent> events(BleBeaconFilter filter) {
    subscriptions++;
    return eventsController.stream;
  }

  @override
  Future<void> perform(BleScanAction action) async {}

  void start(int stamp) => eventsController.add(
    BleScanState(BleScanStatus.scanning, stamp, session: 1, startMicros: stamp),
  );
  void packet(String id, int rssi, int stamp) => eventsController.add(
    BleAdvertisement(
      beaconId: id,
      rssiDbm: rssi,
      timestampMicros: stamp,
      session: 1,
    ),
  );
}

class _Clock extends Fake implements Stopwatch {
  @override
  int elapsedMicroseconds = 0;
  @override
  void start() {}
  @override
  void stop() {}
}
