import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/ble_scan_controller.dart';
import 'package:way/app/corridor_position_controller.dart';
import 'package:way/app/distance_calibration_provider.dart';
import 'package:way/app/fusion_controller.dart';
import 'package:way/app/way_app.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/distance_calibration.dart';
import 'package:way/config/navigation_tuning.dart';
import 'package:way/config/positioning_options.dart';
import 'package:way/config/site_config.dart';
import 'package:way/engine/fusion/ble_reliability.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/rssi/log_distance_ranging.dart';
import 'package:way/engine/rssi/rssi_filter.dart';
import 'package:way/infrastructure/ble/ble_scanner.dart';
import 'package:way/infrastructure/distance_calibration_store.dart';
import 'package:way/presentation/settings/in_app_calibration_page.dart';

import '../fixtures/corridor_localization_replay.dart';

const _store = DistanceCalibrationStore();
const _channel = MethodChannel('com.way.indoornav.way/map_references');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late SiteConfig site;
  late SiteConfig synthetic;
  final disk = <String, String>{};

  setUpAll(() async {
    site = (await loadBundledSiteConfig(rootBundle))!;
    synthetic = await loadSyntheticCorridor();
  });

  setUp(() {
    disk.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      if (call.method.startsWith('read')) {
        return disk[call.method.substring(4)];
      }
      disk[call.method.substring(5)] = call.arguments as String;
      return null;
    });
  });

  tearDown(
    () =>
        binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null),
  );

  test('uses measured addresses and fixed coefficients with separate fit and uncertainty metrics', () async {
    final provider = await DistanceCalibrationProvider.load(site, _store);
    addTearDown(provider.dispose);
    expect(provider.mode, DistanceCalibrationMode.original);
    expect(site.beacons.map((b) => b.macAddress), [
      '30:76:F5:60:21:9A',
      '8C:94:DF:61:40:92',
      'B0:CB:D8:E9:02:6A',
    ]);
    expect(site.beacons.map((b) => b.longitudinalMeters), [0, 9.6, 19.2]);
    final original = provider.apply(site);
    await provider.select(DistanceCalibrationMode.corrected);
    expect(provider.apply(site).corridor, same(site.corridor));
    final corrected = provider.apply(site);
    for (final (i, expectedOriginal, expectedCorrected, rSquared, rmse) in [
      (0, .810, .762, .7922, 1.316),
      (1, 1.990, 1.884, .8332, 2.860),
      (2, 1.840, 1.796, .8838, 2.102),
    ]) {
      final starting = original.beacons[i].calibration!;
      final adjusted = corrected.beacons[i].calibration!;
      expect(starting.pathLossExponent, expectedOriginal);
      expect(adjusted.pathLossExponent, expectedCorrected);
      expect(adjusted.rSquared, rSquared);
      expect(adjusted.fitRmseDb, rmse);
      expect(adjusted.referenceRssiDbm, starting.referenceRssiDbm);
      expect(adjusted.rssiNoiseDb, starting.rssiNoiseDb);
      expect(corrected.beacons[i].position, original.beacons[i].position);
      final ranging = LogDistanceRanging.fromCalibration(adjusted)!;
      expect(ranging.estimate(adjusted.referenceRssiDbm)?.metres, 1);
      expect(
        ranging
            .estimate(adjusted.referenceRssiDbm - expectedCorrected * 5)
            ?.metres,
        closeTo(3.16227766, 1e-7),
      );
      expect(
        ranging
            .estimate(adjusted.referenceRssiDbm - expectedCorrected * 12)
            ?.outsideCalibrationRange,
        isTrue,
      );
      expect(ranging.isExtrapolatedRssi(adjusted.referenceRssiDbm + 1), isTrue);
    }
  });

  test('keeps an incomplete or invalid in-app profile unavailable and persists fits separately', () async {
    final provider = await DistanceCalibrationProvider.load(site, _store);
    addTearDown(provider.dispose);
    await provider.select(DistanceCalibrationMode.inApp);
    expect(provider.inAppComplete, isFalse);
    expect(
      provider
          .apply(site)
          .beacons
          .every((beacon) => beacon.calibration == null),
      isTrue,
    );
    await expectLater(
      provider.saveFit(site.beacons.first, {1: List.filled(5, -63)}),
      throwsFormatException,
    );
    final samples = {
      1.0: [-62, -62, -63, -63, -97],
      2.0: List.filled(5, -69),
      10.0: List.filled(5, -83),
    };
    await provider.saveFit(site.beacons.first, samples);
    expect(provider.inAppFitFor(site.beacons.first)?.referenceRssiDbm, -63);
    expect(provider.inAppComplete, isFalse);
    expect(provider.apply(site).beacons.first.calibration, isNull);
    for (final beacon in site.beacons.skip(1)) {
      await provider.saveFit(beacon, samples);
    }
    expect(provider.inAppComplete, isTrue);
    expect(
      provider.apply(site).beacons.first.calibration?.pathLossExponent,
      closeTo(2, .002),
    );
    final fitFile = disk['InAppCalibration'];
    await Future.wait([
      provider.select(DistanceCalibrationMode.corrected),
      provider.setFingerprintPreview(false),
    ]);
    expect(disk['InAppCalibration'], fitFile);
    final reopened = await DistanceCalibrationProvider.load(site, _store);
    addTearDown(reopened.dispose);
    expect(reopened.mode, DistanceCalibrationMode.corrected);
    expect(reopened.fingerprintPreview, isFalse);
    expect(
      reopened.apply(site).beacons.first.calibration?.referenceRssiDbm,
      -77,
    );
    await reopened.select(DistanceCalibrationMode.inApp);
    expect(
      reopened.apply(site).beacons.first.calibration?.referenceRssiDbm,
      -63,
    );
    final saved = jsonDecode(fitFile!) as Map<String, dynamic>;
    saved['byMac'][site.beacons.first.macAddress]['pathLossExponent'] = 0;
    disk['InAppCalibration'] = jsonEncode(saved);
    final damaged = await DistanceCalibrationProvider.load(site, _store);
    addTearDown(damaged.dispose);
    expect(damaged.mode, DistanceCalibrationMode.inApp);
    expect(damaged.inAppComplete, isFalse);
    expect(
      damaged.apply(site).beacons.every((beacon) => beacon.calibration == null),
      isTrue,
    );
  });

  test(
    'extrapolated RSSI receives less fusion weight than a calibrated reading',
    () async {
      final provider = await DistanceCalibrationProvider.load(site, _store);
      addTearDown(provider.dispose);
      final active = provider.apply(site);
      final estimator = BleReliabilityEstimator(
        active,
        CorridorLocalizer(active),
      );
      FusionRadio measure(double rssi, int time) => estimator.evaluate(
        {'B1': (rssiDbm: rssi, timestampMicros: time)},
        const CorridorEstimate(status: CorridorEstimateStatus.noFreshEvidence),
        nowMicros: time,
        predictedMetres: null,
        varianceFor: (_) => 0,
        isOutlier: (_) => false,
      );
      final inside = measure(-82, 1200000).beacons['B1']!;
      final outside = measure(-86, 1400000).beacons['B1']!;
      expect(inside.extrapolated, isFalse);
      expect(outside.extrapolated, isTrue);
      expect(outside.weight, closeTo(inside.weight * .5, 1e-9));
    },
  );

  test(
    'manual fits persist by beacon and never overwrite other profiles',
    () async {
      final beacon = site.beacons.first;
      final provider = await DistanceCalibrationProvider.load(site, _store);
      addTearDown(provider.dispose);
      final revision = provider.revision;
      await provider.saveManualFit(
        beacon,
        referenceRssiDbm: -63.25,
        pathLossExponent: 1.85,
      );
      expect(provider.revision, revision);
      expect(provider.fitFor(beacon)?.referenceRssiDbm, -77);
      expect(disk['InAppCalibration'], isNull);
      await provider.select(DistanceCalibrationMode.manual);
      expect(
        provider.apply(site).beacons[0].calibration?.referenceRssiDbm,
        -63.25,
      );
      expect(provider.apply(site).beacons[1].calibration, isNull);
      final oldRevision = provider.revision;
      await provider.saveManualFit(
        site.beacons[1],
        referenceRssiDbm: -68,
        pathLossExponent: 2,
        rSquared: .7,
        rmseDb: 2.5,
      );
      expect(provider.revision, oldRevision + 1);
      await expectLater(
        provider.saveManualFit(
          beacon,
          referenceRssiDbm: -67,
          pathLossExponent: .01,
        ),
        throwsFormatException,
      );

      final reopened = await DistanceCalibrationProvider.load(site, _store);
      addTearDown(reopened.dispose);
      expect(reopened.mode, DistanceCalibrationMode.manual);
      expect(reopened.fitFor(beacon)?.referenceRssiDbm, -63.25);
      expect(reopened.fitFor(beacon)?.rSquared, isNull);
      expect(reopened.fitFor(site.beacons[1])?.fitRmseDb, 2.5);
      final originalManualFile = disk['ManualCalibration'];
      await reopened.select(DistanceCalibrationMode.corrected);
      expect(reopened.fitFor(beacon)?.pathLossExponent, .762);
      expect(disk['ManualCalibration'], originalManualFile);
      await reopened.select(DistanceCalibrationMode.manual);
      await reopened.resetManualFit(beacon);
      expect(reopened.fitFor(beacon), isNull);
      expect(reopened.fitFor(site.beacons[1])?.rSquared, .7);
      final damaged =
          jsonDecode(disk['ManualCalibration']!) as Map<String, dynamic>;
      damaged['byBeacon'][site.beacons[1].macAddress]['pathLossExponent'] = .01;
      disk['ManualCalibration'] = jsonEncode(damaged);
      expect(await _store.loadManualFits(site.siteId), isEmpty);
    },
  );

  testWidgets(
    'gross distance is excluded before smoothing and both estimators',
    (tester) async {
      final provider = await DistanceCalibrationProvider.load(site, _store);
      addTearDown(provider.dispose);
      final deployment = provider.apply(site);
      final scanner = _Scanner();
      addTearDown(scanner.eventsController.close);
      final clock = _Clock();
      const options = PositioningOptions(
        filter: BleFilterMode.raw,
        distanceFilter: EstimatedDistanceMode.halfMetre,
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
        path: site.corridor,
        radio: radio,
        scanner: ble,
        reliability: BleReliabilityEstimator(deployment, localizer),
        options: options,
      );
      scanner.start();
      Future<void> packet(String id, int rss, int offset) async {
        clock.elapsedMicroseconds = offset;
        scanner.advertise(id, rss, 1000000 + offset);
        await tester.pump(const Duration(milliseconds: 100));
      }

      await packet('B1', -77, 10000);
      await packet('B2', -80, 30000);
      expect(ble.readingFor('B1')?.distance?.metres, 1);
      await packet('B1', -85, 220000);
      expect(ble.readingFor('B1')?.distance?.metres, 1.5);
      await packet('B1', -96, 500000);
      final rejected = ble.readingFor('B1')!;
      expect(rejected.filteredRssiDbm, -96);
      expect(rejected.convertedDistance?.metres, closeTo(221.66, .005));
      expect(rejected.distance, isNull);
      expect(rejected.rangeRejection, contains('25.0 m'));
      expect(fusion.quality?.beacons['B1']?.weight, 0);
      expect(radio.estimateRawRssi().contributors, isNot(contains('B1')));
      expect(radio.tracking.value.estimate.contributors, isNot(contains('B1')));

      final ratio = options.copyWith(
        estimator: PositionEstimationMode.nearestTwo,
      );
      ble.applyFilterOptions(ratio);
      fusion.applyPositioningOptions(ratio);
      await packet('B3', -64, 700000);
      expect(
        radio.tracking.value.estimate.nearestTwo?.contributors.keys,
        containsAll(['B2', 'B3']),
      );
      await packet('B1', -77, 900000);
      expect(ble.readingFor('B1')?.distance?.metres, 1);
      expect(ble.readingFor('B1')?.rangeRejection, isNull);
      fusion.dispose();
      radio.dispose();
      ble.dispose();
    },
  );

  testWidgets('known-distance capture saves only the selected beacon fit', (
    tester,
  ) async {
    final scanner = _Scanner();
    final ble = BleScanController(beacons: site.beacons, scanner: scanner);
    final provider = await DistanceCalibrationProvider.load(site, _store);
    addTearDown(provider.dispose);
    addTearDown(ble.dispose);
    addTearDown(scanner.eventsController.close);
    scanner.start();
    await tester.pumpWidget(
      MaterialApp(
        home: InAppCalibrationPage(provider: provider, scanner: ble),
      ),
    );
    for (final (metres, rssi) in [(1, -70), (2, -76), (10, -90)]) {
      await tester.enterText(find.byType(TextField), '$metres');
      await tester.tap(find.text('Capture RSSI'));
      for (var i = 1; i <= 5; i++) {
        scanner.advertise('B1', rssi, 1100000 + metres * 1000000 + i * 100000);
        scanner.advertise('B2', -60, 1100000 + metres * 1000000 + i * 100000);
      }
      await tester.pump(const Duration(seconds: 8));
      expect(find.textContaining('Captured 5 samples'), findsOneWidget);
    }
    await tester.ensureVisible(find.text('Fit and save this beacon'));
    await tester.tap(find.text('Fit and save this beacon'));
    await tester.pumpAndSettle();
    expect(find.text('Saved independent fit for B1.'), findsOneWidget);
    final stored = await _store.loadFits(site.siteId);
    expect(stored.keys, [site.beacons.first.macAddress]);
    expect(stored.values.single.referenceRssiDbm, -70);
    expect(provider.inAppComplete, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Settings switches live ranging and saves the selected mode', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(700, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final scanner = _Scanner();
    addTearDown(scanner.eventsController.close);
    await tester.pumpWidget(
      WayApp(
        loadConfig: () async => site,
        bleScanner: scanner,
        calibrationStore: _store,
      ),
    );
    await tester.pumpAndSettle();
    expect(scanner.filter?.addresses['B0:CB:D8:E9:02:6A'], 'B3');
    expect(scanner.filter?.addresses['68:09:47:77:10:DE'], isNull);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Distance Calibration'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Path-loss exponent 0.810'), findsOneWidget);
    await tester.tap(find.text('Corrected Graph Calibration'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Path-loss exponent 0.762'), findsOneWidget);
    expect(
      (await _store.loadSelection()).mode,
      DistanceCalibrationMode.corrected,
    );
    await tester.tap(find.text('In-App Calibration'));
    await tester.pumpAndSettle();
    expect(find.text('Requires completed beacon calibration'), findsOneWidget);
    expect(find.textContaining('positioning is paused'), findsOneWidget);
    await tester.ensureVisible(find.text('Manual Calibration'));
    await tester.tap(find.text('Manual Calibration'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Edit manual beacon values'));
    await tester.tap(find.text('Edit manual beacon values'));
    await tester.pumpAndSettle();
    final equation = find.textContaining('d = 10^(');
    expect(equation, findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), '-68.25');
    await tester.enterText(find.byType(TextField).at(1), '1.75');
    scanner.start();
    scanner.advertise('B1', -74, 1010000);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('d = 10^((-68.25'), findsOneWidget);
    expect(find.text('Estimated distance 2.13 m'), findsOneWidget);
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Saved the manual fit for B1.'), findsOneWidget);
    expect((await _store.loadSelection()).mode, DistanceCalibrationMode.manual);
    expect(
      (await _store.loadManualFits(site.siteId)).values.single.referenceRssiDbm,
      -68.25,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('Path-loss exponent 1.750'), findsOneWidget);
    expect(scanner.subscriptions, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'switching preserves RSSI and holds the fused marker pending fresh radio evidence',
    (tester) async {
      final scanner = _Scanner();
      final clock = _Clock();
      final ble = BleScanController(
        beacons: synthetic.beacons,
        scanner: scanner,
        clock: clock,
        filterSettings: RssiFilterSettings(
          emaTimeConstant: const Duration(milliseconds: 10),
        ),
      );
      final localizer = CorridorLocalizer(synthetic);
      final radio = CorridorPositionController(ble, localizer: localizer);
      final fusion = FusionController(
        path: synthetic.corridor,
        radio: radio,
        scanner: ble,
        site: synthetic,
        tuning: const NavigationTuning(),
        reliability: BleReliabilityEstimator(synthetic, localizer),
      );
      addTearDown(scanner.eventsController.close);
      scanner.start();
      Future<void> round(
        SiteConfig models,
        double metres,
        int timestamp,
      ) async {
        clock.elapsedMicroseconds = timestamp - 1000000;
        for (final beacon in models.beacons) {
          scanner.advertise(
            beacon.id,
            syntheticRssi(beacon, metres).round(),
            timestamp,
          );
        }
        await tester.pump(const Duration(milliseconds: 110));
      }

      for (var i = 0; i <= 5; i++) {
        await round(synthetic, 9, 1200000 + i * 630000);
      }
      final marker = fusion.displayedMetres.value;
      expect(marker, closeTo(9, .5));
      final id = synthetic.beacons.first.id;
      final oldReading = ble.readingFor(id)!;
      final history = ble.historyFor(id);
      final replacement = synthetic.withBeaconCalibrations({
        for (final beacon in synthetic.beacons)
          beacon.id: _changedFit(beacon.calibration!),
      });
      final newLocalizer = CorridorLocalizer(replacement);
      final cutoff = radio.radioClockMicros;
      ble.applyCalibration(
        DistanceCalibrationMode.corrected,
        replacement.beacons,
      );
      fusion.replaceRadioCalibration(
        BleReliabilityEstimator(replacement, newLocalizer),
        cutoff,
      );
      radio.replaceEstimator(newLocalizer, afterMicros: cutoff);
      final newReading = ble.readingFor(id)!;
      expect(newReading.rssiDbm, oldReading.rssiDbm);
      expect(newReading.filteredRssiDbm, oldReading.filteredRssiDbm);
      expect(
        newReading.rawDistance?.metres,
        isNot(oldReading.rawDistance?.metres),
      );
      expect(newReading.distance?.metres, isNot(oldReading.distance?.metres));
      expect(ble.historyFor(id), history);
      expect(scanner.subscriptions, 1);
      expect(radio.radioReadings, isEmpty);
      expect(fusion.service.relocalizing, isTrue);
      expect(fusion.service.pendingCorrectionMetres, isNull);
      expect(fusion.displayedMetres.value, marker);
      expect(fusion.navigationFix.value.held, isTrue);
      await round(replacement, 12, cutoff + 650000);
      expect(fusion.displayedMetres.value, marker);
      expect(fusion.service.positionMetres, isNull);
      for (var i = 2; i <= 6; i++) {
        await round(replacement, 12, cutoff + i * 650000);
      }
      expect(fusion.service.relocalizing, isFalse);
      expect(fusion.displayedMetres.value, closeTo(12, .6));
      fusion.dispose();
      radio.dispose();
      ble.dispose();
    },
  );
}

LogDistanceCalibration _changedFit(LogDistanceCalibration before) =>
    LogDistanceCalibration(
      version: 'replacement',
      phoneModel: before.phoneModel,
      validationReference: before.validationReference,
      referenceRssiDbm: before.referenceRssiDbm + 2,
      pathLossExponent: before.pathLossExponent,
      minDistanceMeters: before.minDistanceMeters,
      maxDistanceMeters: before.maxDistanceMeters,
      rssiNoiseDb: before.rssiNoiseDb,
    );

class _Scanner implements BleScanner {
  final eventsController = StreamController<BleScanEvent>.broadcast(sync: true);
  BleBeaconFilter? filter;
  int subscriptions = 0;

  @override
  Stream<BleScanEvent> events(BleBeaconFilter filter) {
    this.filter = filter;
    subscriptions++;
    return eventsController.stream;
  }

  @override
  Future<void> perform(BleScanAction action) async {}

  void start() => eventsController.add(
    const BleScanState(
      BleScanStatus.scanning,
      1000000,
      session: 1,
      startMicros: 1000000,
    ),
  );

  void advertise(String id, int rssi, int timestamp) => eventsController.add(
    BleAdvertisement(
      beaconId: id,
      rssiDbm: rssi,
      timestampMicros: timestamp,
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
