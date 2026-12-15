import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/distance_calibration.dart';
import 'package:way/domain/path_segment.dart';
import 'package:way/engine/fusion/ble_reliability.dart';
import 'package:way/engine/fusion/sensor_fusion_service.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/localization/nearest_two_beacon_estimator.dart';
import 'package:way/engine/rssi/estimated_distance_filter.dart';
import 'package:way/engine/rssi/log_distance_ranging.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final limit in [.1, .5, 1.0]) {
    test(
      '$limit m distance limit runs on logical ticks and preserves packet time',
      () {
        final filter = EstimatedDistanceFilter(
          limitMetres: limit,
          interval: const Duration(milliseconds: 100),
          freshness: const Duration(milliseconds: 450),
        );
        filter.offer(_distance(3, 0));
        expect(filter.valueAt(0)?.estimate.metres, 3);
        filter.offer(_distance(6, 20000));
        filter.offer(_distance(7, 30000));
        expect(filter.tick(99999), isFalse);
        expect(filter.tick(100000), isTrue);
        expect(
          filter.valueAt(100000)?.estimate.metres,
          closeTo(3 + limit, 1e-9),
        );
        expect(filter.valueAt(100000)?.timestampMicros, 30000);
        expect(filter.tick(100001), isFalse);
        filter.offer(_distance(2, 130000));
        expect(filter.tick(200000), isTrue);
        expect(filter.valueAt(200000)?.estimate.metres, closeTo(3, 1e-9));
        expect(filter.lastChangeMetres, -limit);
        filter.offer(_distance(3 - limit / 2, 230000));
        expect(filter.tick(300000), isTrue);
        expect(filter.valueAt(300000)?.estimate.metres, 3 - limit / 2);
        expect(filter.tick(900000), isFalse);
        expect(filter.valueAt(900000), isNull);
        filter.offer(_distance(8, 1000000));
        expect(filter.valueAt(1000000)?.estimate.metres, 8);
      },
    );
  }

  test('nearest two uses the shortest usable ranges and reduces confidence for bad closure or extrapolation', () async {
    final site = (await loadBundledSiteConfig(rootBundle))!;
    final deployment = site.withBeaconCalibrations({
      for (final beacon in site.beacons)
        beacon.id: ?fixedDistanceCalibration(
          DistanceCalibrationMode.original,
          beacon.macAddress,
        ),
    });
    final estimator = NearestTwoBeaconEstimator(deployment);
    NearestTwoFix? fix(Map<String, BeaconDistance> distances) =>
        estimator.estimate(
          distances,
          nowMicros: 2000000,
          freshness: const Duration(seconds: 1),
        );
    final reference = fix({
      'B1': _distance(9, 1900000),
      'B2': _distance(3, 1800000),
      'B3': _distance(6.6, 1950000),
    })!;
    expect(reference.contributors, {'B2': 1800000, 'B3': 1950000});
    expect(reference.metres, closeTo(12.6, 1e-9));
    expect(reference.rangeDisagreementMetres, closeTo(0, 1e-9));
    expect(reference.rangeResidualInNoiseUnits, closeTo(0, 1e-9));
    final disagree = fix({
      'B2': _distance(9, 1800000),
      'B3': _distance(9, 1950000),
    })!;
    expect(disagree.metres, closeTo(14.4, 1e-9));
    expect(disagree.confidence, lessThan(reference.confidence));
    expect(disagree.rangeResidualInNoiseUnits, greaterThan(0));
    expect(
      fix({
        'B2': _distance(3, 1800000, extrapolated: true),
        'B3': _distance(6.6, 1950000),
      })!.confidence,
      lessThan(reference.confidence),
    );
    expect(
      fix({
        'B1': _distance(.01, 990000),
        'B2': _distance(3, 1800000),
        'B3': _distance(6.6, 1950000),
      })?.contributors.keys,
      ['B2', 'B3'],
    );
    expect(
      fix({
        'B1': _distance(double.nan, 1900000),
        'B2': _distance(3, 1800000),
        'B3': _distance(6.6, 2100000),
      }),
      isNull,
    );

    final ranges = {
      'B1': _distance(9, 1900000),
      'B2': _distance(3, 1800000),
      'B3': _distance(6.6, 1950000),
    };
    final localizer = CorridorLocalizer(deployment);
    final estimate = localizer.estimateNearestTwo(
      ranges,
      nowMicros: 2000000,
      freshnessWindow: const Duration(seconds: 1),
    );
    final radio = BleReliabilityEstimator(deployment, localizer).evaluate(
      {
        for (final range in ranges.entries)
          range.key: (
            rssiDbm: -65.0,
            timestampMicros: range.value.timestampMicros,
          ),
      },
      estimate,
      nowMicros: 2000000,
      predictedMetres: null,
      varianceFor: (id) => id == 'B2' ? 10000 : 0,
      isOutlier: (_) => false,
      nearestTwoReadings: ranges,
    );
    expect(radio.estimate.nearestTwo?.contributors.keys, ['B3', 'B1']);
  });

  test('stationary hold keeps an established marker live and permits movement, outage recovery and a fresh origin', () {
    final fusion = SensorFusionService(
      StraightCorridor(
        id: 'corridor',
        start: (x: 0, y: 0),
        end: (x: 19.2, y: 0),
      ),
      settings: const FusionSettings(validateOrigin: true),
    );
    fusion.start(0);
    FusionDecision observe(
      double metres,
      int seconds, {
      FusionMotion motion = FusionMotion.stationary,
      bool hold = true,
    }) {
      final now = seconds * 1000000000;
      return fusion.observe(
        (
          metres: metres,
          variance: .3,
          reliability: .8,
          oldestNanos: now,
          newestNanos: now,
        ),
        nowNanos: now,
        motion: motion,
        unfilteredRadio: true,
        stationaryPositionHold: hold,
      );
    }

    expect(observe(2, 1), FusionDecision.initialized);
    expect(observe(6, 2), FusionDecision.stationaryHold);
    expect(
      observe(4, 3, motion: FusionMotion.unknown),
      FusionDecision.stationaryHold,
    );
    expect(fusion.displayedMetres, 2);
    expect(fusion.stationaryPositionHeld, isTrue);
    expect(fusion.held, isFalse);
    expect(
      observe(5, 4, motion: FusionMotion.walking),
      FusionDecision.corrected,
    );
    expect(fusion.displayedMetres, 5);
    expect(observe(7, 5), FusionDecision.stationaryHold);
    expect(observe(7, 6, hold: false), FusionDecision.corrected);
    expect(fusion.stationaryPositionHeld, isFalse);
    expect(observe(8, 7), FusionDecision.stationaryHold);
    fusion.markRadioUnavailable(reacquire: true);
    expect(observe(10, 8), FusionDecision.corrected);
    expect(fusion.displayedMetres, 10);
    expect(observe(8, 9), FusionDecision.stationaryHold);
    expect(observe(12, 15), FusionDecision.corrected);
    expect(fusion.displayedMetres, 12);
    fusion.start(16000000000);
    expect(observe(6, 17), FusionDecision.initialized);
    expect(fusion.displayedMetres, 6);
  });
}

BeaconDistance _distance(
  double metres,
  int time, {
  bool extrapolated = false,
}) => (
  estimate: (metres: metres, outsideCalibrationRange: extrapolated),
  timestampMicros: time,
);
