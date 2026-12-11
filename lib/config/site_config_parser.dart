import 'dart:convert';
import 'dart:math' as math;

import '../domain/beacon_id.dart';
import '../domain/path_segment.dart';
import 'site_config.dart';

part 'floor_plan_export.dart';

SiteConfig parseSiteConfig(String source) {
  final root = _Fields(jsonDecode(source), r'$');
  final schemaVersion = root.value('schemaVersion');
  if (schemaVersion is! int || schemaVersion != 1) {
    root.invalid('schemaVersion', 'expected supported schema version 1');
  }
  if (root.value('units') != 'meters') {
    root.invalid('units', 'expected meters');
  }

  final corridor = _readCorridor(root.object('corridor'));
  final map = _readMap(root.object('map'));
  if (!map.contains(corridor.start) || !map.contains(corridor.end)) {
    root.invalid(
      'map',
      'transform must place both corridor endpoints on the map',
    );
  }

  return SiteConfig(
    schemaVersion: schemaVersion,
    siteId: root.string('siteId'),
    siteVersion: root.string('siteVersion'),
    siteName: root.string('siteName'),
    corridor: corridor,
    map: map,
    destinations: root.uniqueRecords('destinations', (fields, id) {
      final distance = fields.number('distanceMeters');
      if (distance < 0 || distance > corridor.lengthMeters) {
        fields.invalid('distanceMeters', 'expected a distance on the corridor');
      }
      return DestinationConfig(
        id: id,
        name: fields.string('name'),
        distanceMeters: distance,
        aliases: _readAliases(fields),
        enabled: _readOptionalBool(fields, 'enabled', fallback: true),
      );
    }),
    beacons: root.uniqueRecords(
      'beacons',
      _readBeacon,
      matchKey: beaconMatchKey,
    ),
    phoneHeight: root.value('phoneHeight') == null
        ? null
        : _readPhoneHeight(root.object('phoneHeight')),
  );
}

List<String> _readAliases(_Fields fields) {
  final value = fields.value('aliases');
  if (value == null) return const [];
  if (value is! List<Object?> ||
      value.any((alias) => alias is! String || alias.trim().isEmpty)) {
    fields.invalid('aliases', 'expected an array of nonempty names');
  }
  return List.unmodifiable(value.cast<String>().map((alias) => alias.trim()));
}

bool _readOptionalBool(_Fields fields, String key, {required bool fallback}) {
  final value = fields.value(key);
  if (value == null) return fallback;
  if (value is! bool) fields.invalid(key, 'expected a boolean');
  return value;
}

StraightCorridor _readCorridor(_Fields fields) {
  final id = fields.string('id');
  final start = _readPoint(fields.object('startMeters'));
  final end = _readPoint(fields.object('endMeters'));
  try {
    return StraightCorridor(id: id, start: start, end: end);
  } on ArgumentError {
    throw FormatException(
      '${fields.path}: expected finite, distinct endpoints with a finite length',
    );
  }
}

SitePoint _readPoint(_Fields fields) =>
    (x: fields.number('x'), y: fields.number('y'));

MapConfig _readMap(_Fields fields) {
  final asset = fields.string('asset');
  final segments = asset.split('/');
  if (!asset.startsWith('assets/maps/') ||
      asset.contains(RegExp(r'[\\:?#\x00-\x1f]')) ||
      segments.any(
        (segment) => segment.isEmpty || segment == '.' || segment == '..',
      )) {
    fields.invalid('asset', 'expected a local asset path under assets/maps/');
  }

  final origin = fields.object('originPixels');
  return MapConfig(
    asset: asset,
    widthPixels: fields.positiveInteger('widthPixels').toDouble(),
    heightPixels: fields.positiveInteger('heightPixels').toDouble(),
    originPixels: (x: origin.number('x'), y: origin.number('y')),
    pixelsPerMeter: fields.positiveNumber('pixelsPerMeter'),
    rotationRadians: fields.number('rotationRadians'),
  );
}

BeaconConfig _readBeacon(_Fields fields, String id) {
  final position = fields.object('positionMeters');
  return BeaconConfig(
    id: id,
    position: (
      x: position.number('x'),
      y: position.number('y'),
      z: position.nonnegativeNumber('z'),
    ),
    calibration: _readOptionalCalibration(fields),
  );
}

LogDistanceCalibration? _readOptionalCalibration(_Fields beacon) {
  if (beacon.value('calibration') == null) return null;
  try {
    return _readCalibration(beacon.object('calibration'));
  } on FormatException {
    // The beacon can still supply diagnostic RSSI while the model is unusable.
    return null;
  }
}

LogDistanceCalibration _readCalibration(_Fields fields) {
  if (fields.value('model') != 'logDistance') {
    fields.invalid('model', 'expected a supported logDistance model');
  }
  final minDistance = fields.positiveNumber('minDistanceMeters');
  final maxDistance = fields.positiveNumber('maxDistanceMeters');
  if (maxDistance <= minDistance) {
    fields.invalid('maxDistanceMeters', 'must exceed minDistanceMeters');
  }
  return LogDistanceCalibration(
    version: fields.string('version'),
    phoneModel: fields.string('phoneModel'),
    validationReference: fields.string('validationReference'),
    referenceRssiDbm: fields.number('referenceRssiDbm'),
    pathLossExponent: fields.positiveNumber('pathLossExponent'),
    minDistanceMeters: minDistance,
    maxDistanceMeters: maxDistance,
    rssiNoiseDb: fields.nonnegativeNumber('rssiNoiseDb'),
  );
}

PhoneHeightConfig _readPhoneHeight(_Fields fields) => PhoneHeightConfig(
  meanMeters: fields.positiveNumber('meanMeters'),
  standardDeviationMeters: fields.nonnegativeNumber('standardDeviationMeters'),
);

final class _Fields {
  factory _Fields(Object? value, String path) {
    if (value is! Map<String, Object?>) {
      throw FormatException('$path: expected an object');
    }
    return _Fields._(value, path);
  }

  const _Fields._(this._values, this.path);

  final Map<String, Object?> _values;
  final String path;

  Object? value(String key) => _values[key];

  Never invalid(String key, String description) =>
      throw FormatException('$path.$key: $description');

  _Fields object(String key) => _Fields(value(key), '$path.$key');

  String string(String key) {
    final input = value(key);
    if (input is! String || input.isEmpty || input.trim() != input) {
      invalid(
        key,
        'expected a nonempty string without leading or trailing whitespace',
      );
    }
    return input;
  }

  double number(String key) {
    final input = value(key);
    if (input is! num || !input.isFinite) {
      invalid(key, 'expected a finite number');
    }
    return input.toDouble();
  }

  double positiveNumber(String key) {
    final input = number(key);
    if (input <= 0) invalid(key, 'expected a positive number');
    return input;
  }

  double nonnegativeNumber(String key) {
    final input = number(key);
    if (input < 0) invalid(key, 'expected a nonnegative number');
    return input;
  }

  int positiveInteger(String key) {
    final input = value(key);
    if (input is! int || input <= 0) {
      invalid(key, 'expected a positive integer');
    }
    return input;
  }

  List<T> uniqueRecords<T>(
    String key,
    T Function(_Fields, String) read, {
    String Function(String)? matchKey,
  }) {
    final input = value(key);
    if (input is! List<Object?>) invalid(key, 'expected an array');

    final ids = <String>{};
    final records = <T>[];
    for (var index = 0; index < input.length; index++) {
      final fields = _Fields(input[index], '$path.$key[$index]');
      final id = fields.string('id');
      if (!ids.add(matchKey?.call(id) ?? id)) {
        fields.invalid('id', 'duplicate ID "$id"');
      }
      records.add(read(fields, id));
    }
    return records;
  }
}
