import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/site_config.dart';
import 'package:way/engine/fusion/ble_reliability.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/rssi/rssi_filter.dart';

import '../../fixtures/corridor_localization_replay.dart';

void main() {
  late SiteConfig site;
  late CorridorLocalizer localizer;
  late BleReliabilityEstimator assessor;
  setUpAll(() async {
    site = await loadSyntheticCorridor();
  });
  setUp(() {
    localizer = CorridorLocalizer(site);
    assessor = BleReliabilityEstimator(site, localizer);
  });

  FusionRadio evaluate(
    Map<String, FilteredRssi> samples,
    int time, {
    double variance = 0,
    double prior = 6,
  }) {
    final raw = localizer.estimate(
      samples,
      nowMicros: time,
      freshnessWindow: const Duration(seconds: 5),
    );
    return assessor.evaluate(
      samples,
      raw,
      nowMicros: time,
      predictedMetres: prior,
      varianceFor: (_) => variance,
      isOutlier: (_) => false,
    );
  }

  test('uses geometry, signal variance, freshness and calibrated noise', () {
    final samples = syntheticReadings(site, 6, 100000);
    final good = evaluate(samples, 100000);
    expect(good.measurement, isNotNull);
    final busy = evaluate(samples, 100000, variance: 14);
    expect(busy.beacons.values.every((beacon) => beacon.weight < 0.7), isTrue);
    expect(
      busy.measurement?.variance ?? double.infinity,
      greaterThan(good.measurement!.variance),
    );
    final stale = evaluate(samples, 2350000);
    expect(stale.availableBeacons, 0);
    expect(stale.measurement, isNull);
  });

  test('isolated attenuation loses influence and recovers gradually', () {
    const blocked = 'synthetic-end';
    final good = evaluate(syntheticReadings(site, 6, 100000), 100000);
    FusionRadio? obstructed;
    for (var i = 1; i <= 5; i++) {
      final time = i * 700000;
      final samples = syntheticReadings(site, 6, time);
      final before = samples[blocked]!;
      samples[blocked] = (rssiDbm: before.rssiDbm - 17, timestampMicros: time);
      obstructed = evaluate(samples, time);
    }
    expect(obstructed!.beacons[blocked]!.weight, lessThan(0.45));
    expect(obstructed.beacons['synthetic-inner']!.weight, greaterThan(0.8));
    final early = evaluate(syntheticReadings(site, 6, 4200000), 4200000);
    expect(
      early.beacons[blocked]!.weight,
      greaterThan(obstructed.beacons[blocked]!.weight),
    );
    expect(
      early.beacons[blocked]!.weight,
      lessThan(good.beacons[blocked]!.weight),
    );
    final healed = evaluate(syntheticReadings(site, 6, 4900000), 4900000);
    expect(
      healed.beacons[blocked]!.weight,
      greaterThan(early.beacons[blocked]!.weight),
    );
  });

  test(
    'useful remaining beacons contribute with weaker support after failures',
    () {
      final samples = syntheticReadings(site, 5.2, 100000);
      final original = evaluate(samples, 100000);
      expect(original.measurement, isNotNull);
      samples.remove('synthetic-wall');
      final missing = evaluate(samples, 100000);
      expect(missing.availableBeacons, 3);
      expect(missing.measurement, isNotNull);
      final single = evaluate(
        {'synthetic-start': samples['synthetic-start']!},
        100000,
        prior: 5.2,
      );
      expect(single.availableBeacons, 1);
      expect(
        single.measurement,
        isNull,
        reason: 'The distant remaining beacon has a wide compatible span',
      );
      final near = syntheticReadings(site, 2.5, 700000);
      final usable = evaluate(
        {'synthetic-start': near['synthetic-start']!},
        700000,
        prior: 2.5,
      );
      expect(usable.measurement, isNotNull);
      expect(
        usable.measurement!.reliability,
        lessThan(original.measurement!.reliability),
      );
      final none = evaluate({}, 800000);
      expect(none.measurement, isNull);
    },
  );

  test('an incorrect prior does not persistently suppress a coherent new BLE position', () {
    for (var i = 1; i < 6; i++) {
      final time = i * 600000;
      final recovered = evaluate(
        syntheticReadings(site, 12, time),
        time,
        prior: 3,
      );
      expect(
        recovered.beacons.values.every((beacon) => beacon.weight > 0.9),
        isTrue,
      );
      expect(recovered.measurement?.metres, closeTo(12, 0.25));
    }
  });
}
