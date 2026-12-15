import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/distance_calibration.dart';
import 'package:way/config/positioning_options.dart';
import 'package:way/config/site_config.dart';
import 'package:way/engine/fusion/ble_reliability.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/localization/nearest_two_beacon_estimator.dart';
import 'package:way/engine/rssi/log_distance_ranging.dart';

import '../../fixtures/corridor_localization_replay.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SiteConfig site;
  setUpAll(() async {
    final bundled = (await loadBundledSiteConfig(rootBundle))!;
    site = bundled.withBeaconCalibrations({
      for (final beacon in bundled.beacons)
        beacon.id: ?fixedDistanceCalibration(
          DistanceCalibrationMode.original,
          beacon.macAddress,
        ),
    });
  });

  test('all three methods estimate a corridor fix from the same calibrated measurements', () {
    final localizer = CorridorLocalizer(site);
    final ranges = _ranges(1000, {'B1': 16, 'B2': 6.5, 'B3': 3});
    final readings = {
      for (final beacon in site.beacons)
        beacon.id: (
          timestampMicros: 1000,
          rssiDbm: LogDistanceRanging.fromCalibration(beacon.calibration)!
              .equivalentRssiDbm(ranges[beacon.id]!.estimate.metres)!,
        ),
    };
    const freshness = Duration(seconds: 1);
    final normal = localizer.estimate(
      readings,
      nowMicros: 1000,
      freshnessWindow: freshness,
    );
    expect(normal.nearestTwo, isNull);
    expect(normal.positionMeters, closeTo(16.15, .16));
    for (final method in [
      PositionEstimationMode.nearestBeacon,
      PositionEstimationMode.nearestTwo,
    ]) {
      final raw = localizer.estimateNearestTwo(
        ranges,
        nowMicros: 1000,
        freshnessWindow: freshness,
        method: method,
      );
      final quality = BleReliabilityEstimator(site, localizer).evaluate(
        readings,
        raw,
        nowMicros: 1000,
        predictedMetres: null,
        varianceFor: (_) => 0,
        isOutlier: (_) => false,
        unfiltered: true,
        nearestTwoReadings: ranges,
        pairMethod: method,
      );
      final pair = quality.estimate.nearestTwo!;
      expect(pair.method, method);
      expect(pair.contributors.keys, ['B3', 'B2']);
      expect(pair.startBeaconId, 'B2');
      expect(pair.endBeaconId, 'B3');
      expect(pair.segmentLengthMetres, closeTo(9.6, 1e-9));
      expect(pair.closestBeaconId, 'B3');
      final expected = method == PositionEstimationMode.nearestBeacon
          ? 19.2 - 3
          : 9.6 + 9.6 * 6.5 / 9.5;
      expect(pair.metres, closeTo(expected, 1e-9));
      expect(quality.measurement?.metres, closeTo(expected, 1e-9));
    }
  });

  test(
    'nearest method handles either endpoint, exact ties and segment clamping',
    () {
      final estimator = NearestTwoBeaconEstimator(site);
      NearestTwoFix fix(double dA, double dB) => estimator.estimate(
        _ranges(1000, {'B1': 24, 'B2': dA, 'B3': dB}),
        nowMicros: 1000,
        freshness: const Duration(seconds: 1),
        method: PositionEstimationMode.nearestBeacon,
      )!;
      expect(fix(2, 7).metres, closeTo(11.6, 1e-9));
      expect(fix(7, 2).metres, closeTo(17.2, 1e-9));
      expect(fix(2, 2).closestBeaconId, 'B2');
      final clipped = fix(10, 12);
      expect(clipped.metres, closeTo(19.2, 1e-9));
      expect(clipped.rangeClamped, isTrue);
      expect(clipped.beyondSegmentBeaconIds, ['B2', 'B3']);
      expect(clipped.provisional, isTrue);
      expect(clipped.confidence, lessThan(fix(2, 7).confidence));
      final otherEndpoint = fix(12, 10);
      expect(otherEndpoint.metres, closeTo(9.6, 1e-9));
    },
  );

  for (final method in [
    PositionEstimationMode.nearestBeacon,
    PositionEstimationMode.nearestTwo,
  ]) {
    test(
      '${method.label} stabilizes pair changes and allows a provisional radio fix',
      () {
        final estimator = NearestTwoBeaconEstimator(site);
        final selection = BeaconPairSelection();
        NearestTwoFix? fix(int time, Map<String, double> ranges) =>
            estimator.estimate(
              _ranges(time, ranges),
              nowMicros: time,
              freshness: const Duration(seconds: 1),
              method: method,
              selection: selection,
            );
        expect(fix(1000, {'B1': 8.8, 'B2': 2, 'B3': 9})?.startBeaconId, 'B1');
        expect(fix(2000, {'B1': 9, 'B2': 2, 'B3': 8.8})?.startBeaconId, 'B1');
        expect(fix(3000, {'B1': 9.4, 'B2': 2, 'B3': 8.8})?.startBeaconId, 'B1');
        expect(fix(3000, {'B1': 9.4, 'B2': 2, 'B3': 8.8})?.startBeaconId, 'B1');
        expect(fix(4000, {'B1': 9.4, 'B2': 2, 'B3': 8.8})?.startBeaconId, 'B2');
        expect(fix(5000, {'B1': 8, 'B2': 2, 'B3': 26})?.startBeaconId, 'B1');
        expect(fix(6000, {'B2': 2, 'B3': 26}), isNull);
        expect(
          estimator.estimate(
            {
              ..._ranges(1100000, {'B2': 2}),
              ..._ranges(1000, {'B1': 8}),
            },
            nowMicros: 1100000,
            freshness: const Duration(seconds: 1),
            method: method,
          ),
          isNull,
        );

        final ranges = _ranges(7000, {'B2': 3, 'B3': 9});
        final localizer = CorridorLocalizer(site);
        final raw = localizer.estimateNearestTwo(
          ranges,
          nowMicros: 7000,
          freshnessWindow: const Duration(seconds: 1),
          method: method,
        );
        final quality = BleReliabilityEstimator(site, localizer).evaluate(
          {
            'B2': (timestampMicros: 7000, rssiDbm: -79.0),
            'B3': (timestampMicros: 7000, rssiDbm: -66.5),
          },
          raw,
          nowMicros: 7000,
          predictedMetres: null,
          varianceFor: (_) => 0,
          isOutlier: (_) => false,
          nearestTwoReadings: ranges,
          pairMethod: method,
        );
        expect(quality.estimate.nearestTwo?.provisional, isTrue);
        expect(quality.measurement, isNotNull);
      },
    );
  }

  test('nearest-reference hysteresis avoids switching endpoints on nearly equal ranges', () {
    final estimator = NearestTwoBeaconEstimator(site);
    final selection = BeaconPairSelection();
    NearestTwoFix? fix(int time, double lower, double upper) =>
        estimator.estimate(
          _ranges(time, {'B2': lower, 'B3': upper}),
          nowMicros: time,
          freshness: const Duration(seconds: 1),
          method: PositionEstimationMode.nearestBeacon,
          selection: selection,
        );
    expect(fix(1000, 2.8, 3)?.closestBeaconId, 'B2');
    final held = fix(2000, 3, 2.8)!;
    expect(held.measuredClosestBeaconId, 'B3');
    expect(held.closestBeaconId, 'B2');
    expect(held.metres, closeTo(12.6, 1e-9));
    expect(fix(3000, 3.25, 2.8)?.closestBeaconId, 'B3');
  });

  test('pair selection considers every configured beacon', () async {
    final deployment = await loadSyntheticCorridor();
    final fix = NearestTwoBeaconEstimator(deployment).estimate(
      _ranges(1000, {
        'synthetic-start': 8,
        'synthetic-end': 6,
        'synthetic-wall': 4,
        'synthetic-inner': 2,
      }),
      nowMicros: 1000,
      freshness: const Duration(seconds: 1),
    );
    expect(fix?.contributors.keys, ['synthetic-inner', 'synthetic-wall']);
  });
}

Map<String, BeaconDistance> _ranges(int time, Map<String, double> metres) => {
  for (final entry in metres.entries)
    entry.key: (
      estimate: (metres: entry.value, outsideCalibrationRange: false),
      timestampMicros: time,
    ),
};
