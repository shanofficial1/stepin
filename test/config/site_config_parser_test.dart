import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/site_config_parser.dart';

void main() {
  late String fixture;
  late Map<String, dynamic> fields;
  late Map<String, dynamic> corridor;
  late Map<String, dynamic> map;
  late List<dynamic> destinations;
  late List<dynamic> beacons;
  late Map<String, dynamic> calibration;

  setUpAll(() async {
    fixture = await File('test/fixtures/synthetic_site.json').readAsString();
  });

  setUp(() {
    fields = jsonDecode(fixture) as Map<String, dynamic>;
    corridor = fields['corridor'] as Map<String, dynamic>;
    map = fields['map'] as Map<String, dynamic>;
    destinations = fields['destinations'] as List<dynamic>;
    beacons = fields['beacons'] as List<dynamic>;
    calibration = beacons.first['calibration'] as Map<String, dynamic>;
  });

  void expectInvalid(String path) {
    expect(
      () => parseSiteConfig(jsonEncode(fields)),
      throwsA(_formatErrorAt(path)),
    );
  }

  test('reads versioned geometry, destinations and per-beacon calibration', () {
    final config = parseSiteConfig(fixture);

    expect(config.schemaVersion, 1);
    expect(config.siteId, 'synthetic-test-site');
    expect(config.siteVersion, 'fixture-1');
    expect(config.corridor.lengthMeters, 10);
    expect(config.corridor.pointAt(0), config.corridor.start);
    expect(config.corridor.pointAt(5), (x: 4.0, y: 6.0));
    expect(config.corridor.pointAt(10), config.corridor.end);
    expect(config.map.pixelAt(config.corridor.start), (x: 30.0, y: 180.0));
    expect(config.destinations.map((d) => d.distanceMeters), [0, 10]);
    expect(config.beacons.first.position, (x: -1.0, y: 3.0, z: 2.0));
    expect(config.beacons.first.calibration?.version, 'synthetic-model-a');
    expect(config.beacons.first.calibration?.referenceRssiDbm, -60);
    expect(config.beacons.last.calibration?.pathLossExponent, 1.5);
    expect(config.beacons.last.calibration?.rssiNoiseDb, 0);
    expect(config.phoneHeight?.meanMeters, 1.25);
    expect(config.phoneHeight?.standardDeviationMeters, 0.25);
    expect(config.beacons.clear, throwsUnsupportedError);
    expect(config.destinations.clear, throwsUnsupportedError);
  });

  test('accepts absent phone height and no destinations or beacons', () {
    fields.remove('phoneHeight');
    beacons.clear();
    destinations.clear();
    final config = parseSiteConfig(jsonEncode(fields));

    expect(config.phoneHeight, isNull);
    expect(config.beacons, isEmpty);
    expect(config.destinations, isEmpty);
  });

  test('rotates site coordinates before converting to image pixels', () {
    map['rotationRadians'] = math.pi / 2;
    map['originPixels'] = {'x': 100, 'y': 100};
    final config = parseSiteConfig(jsonEncode(fields));
    final pixel = config.map.pixelAt(config.corridor.end);

    expect(pixel.x, closeTo(0, 1e-9));
    expect(pixel.y, closeTo(30, 1e-9));
  });

  test('rejects invalid distances when sampling the path', () {
    final path = parseSiteConfig(fixture).corridor;

    for (final distance in [-0.01, 10.01, double.nan, double.infinity]) {
      expect(() => path.pointAt(distance), throwsRangeError);
    }
  });

  test('rejects malformed JSON and a non-object root', () {
    expect(() => parseSiteConfig('{'), throwsFormatException);
    expect(() => parseSiteConfig('[]'), throwsA(_formatErrorAt(r'$')));
  });

  test('rejects unsupported schema versions', () {
    fields['schemaVersion'] = 2;
    expectInvalid(r'$.schemaVersion');
  });

  test('rejects unrecognized coordinate units', () {
    fields['units'] = 'feet';
    expectInvalid(r'$.units');
  });

  test('rejects a missing version and a whitespace-padded ID', () {
    fields.remove('siteVersion');
    expectInvalid(r'$.siteVersion');
    fields['siteVersion'] = 'fixture-1';
    fields['siteId'] = ' site';
    expectInvalid(r'$.siteId');
  });

  test('rejects a zero-length path', () {
    corridor['endMeters'] = corridor['startMeters'];
    expectInvalid(r'$.corridor');
  });

  test('rejects a path length that overflows', () {
    corridor['startMeters'] = {'x': -1e308, 'y': 0};
    corridor['endMeters'] = {'x': 1e308, 'y': 0};
    expectInvalid(r'$.corridor');
  });

  test('rejects a nonnumeric coordinate', () {
    corridor['startMeters']['x'] = '1';
    expectInvalid(r'$.corridor.startMeters.x');
  });

  test('rejects a nonpositive map scale and invalid image dimensions', () {
    map['pixelsPerMeter'] = 0;
    expectInvalid(r'$.map.pixelsPerMeter');
    map['pixelsPerMeter'] = 10;
    map['widthPixels'] = 0;
    expectInvalid(r'$.map.widthPixels');
  });

  test('rejects a transform placing a corridor endpoint outside the map', () {
    map['pixelsPerMeter'] = 100;
    expectInvalid(r'$.map');
  });

  test('rejects external and noncanonical asset paths', () {
    for (final asset in [
      'https://example.com/map.png',
      'assets/maps/../map.png',
      'assets/maps//map.png',
      r'assets/maps/sub\map.png',
    ]) {
      map['asset'] = asset;
      expectInvalid(r'$.map.asset');
    }
  });

  test('rejects destinations outside the corridor', () {
    for (final distance in [-1, 11]) {
      destinations.first['distanceMeters'] = distance;
      expectInvalid(r'$.destinations[0].distanceMeters');
    }
  });

  test('rejects duplicate destination and beacon IDs', () {
    destinations.last['id'] = destinations.first['id'];
    expectInvalid(r'$.destinations[1].id');
    destinations.removeLast();
    beacons.last['id'] = beacons.first['id'];
    expectInvalid(r'$.beacons[1].id');
  });

  test('rejects beacon addresses repeated in different case', () {
    beacons[0]['id'] = 'aa:bb:cc:dd:ee:f1';
    beacons[1]['id'] = 'AA:BB:CC:DD:EE:F1';
    expectInvalid(r'$.beacons[1].id');
  });

  test('rejects absent and negative beacon heights', () {
    final position = beacons.first['positionMeters'] as Map<String, dynamic>;
    position.remove('z');
    expectInvalid(r'$.beacons[0].positionMeters.z');
    position['z'] = -1;
    expectInvalid(r'$.beacons[0].positionMeters.z');
  });

  test('rejects invalid optional phone-height data', () {
    fields['phoneHeight']['standardDeviationMeters'] = -0.1;
    expectInvalid(r'$.phoneHeight.standardDeviationMeters');
  });

  void expectUnavailableCalibration([String? source]) {
    final config = parseSiteConfig(source ?? jsonEncode(fields));
    expect(config.beacons.first.id, 'synthetic-beacon-a');
    expect(config.beacons.first.calibration, isNull);
    expect(config.beacons.last.calibration?.version, 'synthetic-model-b');
  }

  test('retains RSSI configuration without a calibration block', () {
    beacons.first.remove('calibration');
    expectUnavailableCalibration();
  });

  test('excludes unknown calibration models per beacon', () {
    calibration['model'] = 'polynomial';
    expectUnavailableCalibration();
  });

  test('excludes models with missing or nonfinite coefficients', () {
    calibration.remove('referenceRssiDbm');
    expectUnavailableCalibration();
    final overflow = fixture.replaceFirst('-60', '-1e309');
    expectUnavailableCalibration(overflow);
  });

  test(
    'excludes models with a nonpositive path-loss exponent or negative noise',
    () {
      calibration['pathLossExponent'] = 0;
      expectUnavailableCalibration();
      calibration['pathLossExponent'] = 2;
      calibration['rssiNoiseDb'] = -1;
      expectUnavailableCalibration();
    },
  );

  test('excludes models with zero, reversed or equal range bounds', () {
    calibration['minDistanceMeters'] = 0;
    expectUnavailableCalibration();
    calibration['minDistanceMeters'] = 2;
    for (final maximum in [1, 2]) {
      calibration['maxDistanceMeters'] = maximum;
      expectUnavailableCalibration();
    }
  });

  test('requires external calibration validation metadata', () {
    calibration.remove('validationReference');
    expectUnavailableCalibration();
  });
}

Matcher _formatErrorAt(String path) => isA<FormatException>().having(
  (error) => error.message,
  'message',
  startsWith('$path:'),
);
