import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/site_config.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/rssi/rssi_filter.dart';

import '../../fixtures/corridor_localization_replay.dart';

void main() {
  const window = Duration(seconds: 5);
  const timestamp = 1000000;
  late SiteConfig site;
  late CorridorLocalizer localizer;

  setUpAll(() async {
    site = await loadSyntheticCorridor();
    localizer = CorridorLocalizer(site);
  });

  CorridorEstimate estimate(
    Map<String, FilteredRssi> readings, {
    int now = timestamp,
  }) => localizer.estimate(readings, nowMicros: now, freshnessWindow: window);

  test(
    'resolves a midpoint and an off-centre position on the configured axis',
    () {
      for (final metres in [10.0, 4.3]) {
        final result = estimate(syntheticReadings(site, metres, timestamp));
        expect(result.status, CorridorEstimateStatus.reliable);
        expect(result.positionMeters, closeTo(metres, 0.01));
        expect(
          result.contributors.keys,
          unorderedEquals(site.beacons.map((b) => b.id)),
        );
      }
    },
  );

  test('uses the configured phone height with an off-axis wall mount', () {
    final result = estimate(syntheticReadings(site, 8, timestamp));
    expect(localizer.phoneHeightMeters, 1.25);
    expect(result.positionMeters, closeTo(8, 0.01));
    expect(result.contributors, contains('synthetic-wall'));

    final tallerSite = _withBeacons(site, site.beacons, height: 1.8);
    final tallerLocalizer = CorridorLocalizer(tallerSite);
    final tallerResult = tallerLocalizer.estimate(
      syntheticReadings(site, 8, timestamp, phoneHeight: 1.8),
      nowMicros: timestamp,
      freshnessWindow: window,
    );
    expect(tallerResult.positionMeters, closeTo(8, 0.01));
  });

  test(
    'uses configurable spacing and phone height when the site omits height',
    () {
      final baseline = CorridorLocalizer(
        _withBeacons(site, site.beacons),
        settings: CorridorEstimatorSettings(
          candidateSpacingMeters: 1,
          fallbackPhoneHeightMeters: 1.7,
        ),
      );
      final result = baseline.estimate(
        syntheticReadings(site, 4.3, timestamp, phoneHeight: 1.7),
        nowMicros: timestamp,
        freshnessWindow: window,
      );
      expect(baseline.usesFallbackHeight, isTrue);
      expect(baseline.phoneHeightMeters, 1.7);
      expect(result.positionMeters, 4.0);
    },
  );

  test('exposes the two equally plausible sides of a wall-mounted beacon', () {
    final readings = syntheticReadings(site, 5, timestamp)
      ..removeWhere((id, _) => id != 'synthetic-wall');
    final result = estimate(readings);

    expect(result.status, CorridorEstimateStatus.ambiguous);
    expect([
      result.positionMeters,
      result.alternativeMeters,
    ], unorderedEquals([5.0, 15.0]));
  });

  test(
    'continues with a missing beacon and uses only its remaining evidence',
    () {
      final readings = syntheticReadings(site, 12.7, timestamp)
        ..remove('synthetic-inner');
      final result = estimate(readings);
      expect(result.status, CorridorEstimateStatus.reliable);
      expect(result.positionMeters, closeTo(12.7, 0.01));
      expect(result.contributors, isNot(contains('synthetic-inner')));
      expect(result.contributors, hasLength(3));
    },
  );

  test('distinguishes an informative single beacon from weak geometry', () {
    final near = syntheticReadings(site, 2, timestamp)
      ..removeWhere((id, _) => id != 'synthetic-start');
    expect(estimate(near).status, CorridorEstimateStatus.reliable);

    final far = syntheticReadings(site, 16, timestamp)
      ..removeWhere((id, _) => id != 'synthetic-start');
    expect(estimate(far).status, CorridorEstimateStatus.weakEvidence);
  });

  test('discards all stale samples and unknown or invalid observations', () {
    final readings = syntheticReadings(site, 10, timestamp);
    final stale = estimate(readings, now: timestamp + window.inMicroseconds);
    expect(stale.status, CorridorEstimateStatus.noFreshEvidence);
    expect(stale.positionMeters, isNull);

    expect(
      estimate({
        'unknown': (rssiDbm: -50, timestampMicros: timestamp),
        'synthetic-wall': (rssiDbm: double.nan, timestampMicros: timestamp),
        'synthetic-inner': (rssiDbm: -88, timestampMicros: timestamp + 1),
      }).status,
      CorridorEstimateStatus.noFreshEvidence,
    );
  });

  test('limits the effect of a noisy beacon with a large residual', () {
    final first = site.beacons.first;
    final model = first.calibration!;
    final noisy = BeaconConfig(
      id: first.id,
      position: first.position,
      calibration: LogDistanceCalibration(
        version: model.version,
        phoneModel: model.phoneModel,
        validationReference: model.validationReference,
        referenceRssiDbm: model.referenceRssiDbm,
        pathLossExponent: model.pathLossExponent,
        minDistanceMeters: model.minDistanceMeters,
        maxDistanceMeters: model.maxDistanceMeters,
        rssiNoiseDb: 12,
      ),
    );
    final readings = syntheticReadings(site, 10, timestamp);
    readings[first.id] = (
      rssiDbm: readings[first.id]!.rssiDbm - 24,
      timestampMicros: timestamp,
    );
    final baseline = CorridorLocalizer(
      _withBeacons(site, [noisy, ...site.beacons.skip(1)], height: 1.25),
    );
    final result = baseline.estimate(
      readings,
      nowMicros: timestamp,
      freshnessWindow: window,
    );
    expect(result.status, CorridorEstimateStatus.reliable);
    expect(result.positionMeters, closeTo(10, 0.2));
  });

  test('an outside-range boundary does not create a reliable fix', () {
    final beacon = site.beacons.first;
    final model = beacon.calibration!;
    final limitedRange = BeaconConfig(
      id: beacon.id,
      position: beacon.position,
      calibration: LogDistanceCalibration(
        version: model.version,
        phoneModel: model.phoneModel,
        validationReference: model.validationReference,
        referenceRssiDbm: model.referenceRssiDbm,
        pathLossExponent: model.pathLossExponent,
        minDistanceMeters: 2,
        maxDistanceMeters: 4,
        rssiNoiseDb: model.rssiNoiseDb,
      ),
    );
    final baseline = CorridorLocalizer(
      _withBeacons(site, [limitedRange], height: 1.25),
    );
    final result = baseline.estimate(
      {
        beacon.id: (
          rssiDbm: syntheticRssi(beacon, 13),
          timestampMicros: timestamp,
        ),
      },
      nowMicros: timestamp,
      freshnessWindow: window,
    );

    expect(result.status, isNot(CorridorEstimateStatus.reliable));
    expect(result.contributors, isEmpty);
  });
}

SiteConfig _withBeacons(
  SiteConfig site,
  List<BeaconConfig> beacons, {
  double? height,
}) => SiteConfig(
  schemaVersion: site.schemaVersion,
  siteId: site.siteId,
  siteVersion: site.siteVersion,
  siteName: site.siteName,
  corridor: site.corridor,
  map: site.map,
  destinations: site.destinations,
  beacons: beacons,
  phoneHeight: height == null
      ? null
      : PhoneHeightConfig(meanMeters: height, standardDeviationMeters: 0.25),
);
