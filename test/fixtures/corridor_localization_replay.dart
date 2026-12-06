import 'dart:io';
import 'dart:math' as math;

import 'package:way/config/site_config.dart';
import 'package:way/config/site_config_parser.dart';
import 'package:way/engine/rssi/rssi_filter.dart';

Future<SiteConfig> loadSyntheticCorridor() async => parseSiteConfig(
  await File('test/fixtures/synthetic_corridor_localization.json')
      .readAsString(),
);

/// Ideal advertisements from the labelled synthetic fixture. The diagonal
/// corridor has a known coordinate basis (3/5, 4/5).
Map<String, FilteredRssi> syntheticReadings(
  SiteConfig site,
  double alongMeters,
  int timestampMicros, {
  double phoneHeight = 1.25,
}) {
  return {
    for (final beacon in site.beacons)
      beacon.id: (
        rssiDbm: syntheticRssi(beacon, alongMeters, phoneHeight: phoneHeight),
        timestampMicros: timestampMicros,
      ),
  };
}

double syntheticRssi(
  BeaconConfig beacon,
  double alongMeters, {
  double phoneHeight = 1.25,
}) {
  final dx = 4 + 0.6 * alongMeters - beacon.position.x;
  final dy = 3 + 0.8 * alongMeters - beacon.position.y;
  final dz = phoneHeight - beacon.position.z!;
  final calibration = beacon.calibration!;
  // log10(sqrt(r²)) equals log10(r²)/2.
  return calibration.referenceRssiDbm -
      5 *
          calibration.pathLossExponent *
          math.log(dx * dx + dy * dy + dz * dz) /
          math.ln10;
}
