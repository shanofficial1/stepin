part of 'site_config_parser.dart';

/// Converts a measured Roomino export and a versioned deployment into the
/// site contract used by the existing positioning and map services.
SiteConfig parseBuildingSite({
  required String floorPlanJson,
  required String beaconJson,
  required String jsonAsset,
  required String svgAsset,
}) {
  final geometry = _Fields(jsonDecode(floorPlanJson), jsonAsset);
  final deployment = _Fields(jsonDecode(beaconJson), 'beacon_config.json');
  final version = deployment.positiveInteger('version');
  if (geometry.value('units') != 'millimeters') {
    geometry.invalid('units', 'expected millimeters');
  }
  final box = _readViewBox(geometry);
  final origin = _readPoint(geometry.object('roominoOriginMm'));
  final path = deployment.object('path');
  final length = path.positiveNumber('lengthMeters');
  final corridor = StraightCorridor(
    id: 'main-corridor',
    start: (x: 0, y: 0),
    end: (x: length, y: 0),
  );
  final walls = Map<String, MapSegment>.unmodifiable({
    for (final wall in geometry.uniqueRecords(
      'sourceWalls',
      (wall, id) => (
        id: id,
        a: _readPoint(wall.object('a')),
        b: _readPoint(wall.object('b')),
      ),
    ))
      wall.id: (
        start: _subtract(wall.a, origin),
        end: _subtract(wall.b, origin),
      ),
  });
  final openings = _readOpenings(geometry, walls, box);
  final rooms = geometry.uniqueRecords(
    'rooms',
    (fields, id) => (
      id: id,
      name: fields.string('name'),
      polygon: _readPolygon(
        fields.value('polygonMm'),
        '${fields.path}.polygonMm',
        box,
      ),
    ),
  );

  final macs = <String>{};
  final proposals = <String, String>{};
  if (deployment.value('provisionalRoomOpenings') != null) {
    final entries = deployment.object('provisionalRoomOpenings');
    for (final id in entries._values.keys) {
      final opening = entries.string(id);
      if (!rooms.any((room) => room.id == id) ||
          !openings.containsKey(opening)) {
        entries.invalid(id, 'unknown room or source opening');
      }
      proposals[id] = opening;
    }
  }
  final site = SiteConfig(
    schemaVersion: 1,
    siteId: 'way-first-floor',
    siteVersion: '$version',
    siteName: geometry.string('floor'),
    corridor: corridor,
    map: _exportMap(svgAsset, box),
    destinations: [
      for (final room in rooms)
        DestinationConfig(
          id: room.id,
          name: room.name,
          distanceMeters: null,
          outlineSvg: room.polygon,
        ),
    ],
    beacons: deployment.uniqueRecords('beacons', (fields, id) {
      final mac = beaconMatchKey(fields.string('macAddress'));
      if (!isBluetoothAddress(mac) || !macs.add(mac)) {
        fields.invalid('macAddress', 'expected a unique Bluetooth address');
      }
      return _deploymentBeacon(fields, id, mac, length);
    }),
    phoneHeight: deployment.value('phoneHeight') == null
        ? null
        : _readPhoneHeight(deployment.object('phoneHeight')),
    floorPlan: FloorPlanGeometry(
      jsonAsset: jsonAsset,
      units: 'millimeters',
      viewBox: box,
      roominoOriginMm: origin,
      wallPolygons: _readPolygons(geometry, 'wallPolygonsMm', box),
      doorLeafPolygons: _readPolygons(geometry, 'doorLeafPolygonsMm', box),
      walls: walls,
      openings: openings,
      suggestedOpenings: Map.unmodifiable(proposals),
    ),
    alignmentIssue: 'Confirmed corridor endpoints are required',
  );
  final alignment = path.value('alignment');
  return alignment == null
      ? site
      : applyFloorPlanReferences(
          site,
          readFloorPlanReferences(site, alignment),
        );
}

const _mmPerMeter = 1000.0;

FloorPlanReferences readFloorPlanReferences(SiteConfig site, Object? value) {
  final floor = site.floorPlan!;
  final fields = _Fields(value, 'alignment');
  final roomino = switch (fields.value('coordinateSpace')) {
    'svgMillimeters' => false,
    'roominoMillimeters' => true,
    _ => fields.invalid(
      'coordinateSpace',
      'expected svgMillimeters or roominoMillimeters',
    ),
  };
  MapPixel? point(Object? value, String path) {
    if (value == null) return null;
    final result = _readPair(value, path);
    return roomino ? _subtract(result, floor.roominoOriginMm) : result;
  }

  final entrances = <String, MapPixel>{};
  if (fields.value('roomEntrances') != null) {
    final entries = fields.object('roomEntrances');
    for (final MapEntry(key: id, :value) in entries._values.entries) {
      final opening = floor.openings[value];
      final centre = value is String
          ? (opening == null
                ? entries.invalid(id, 'unknown opening ID')
                : segmentMidpoint(opening))
          : point(value, '${entries.path}.$id');
      if (centre == null) entries.invalid(id, 'missing entrance coordinates');
      entrances[id] = centre;
    }
  }
  return FloorPlanReferences(
    start: point(fields.value('startMm'), 'alignment.startMm'),
    end: point(fields.value('endMm'), 'alignment.endMm'),
    entrances: Map.unmodifiable(entrances),
  );
}

Map<String, Object?> encodeFloorPlanReferences(
  FloorPlanReferences references,
) => {
  'coordinateSpace': 'svgMillimeters',
  if (references.start case final point?) 'startMm': [point.x, point.y],
  if (references.end case final point?) 'endMm': [point.x, point.y],
  'roomEntrances': {
    for (final MapEntry(key: id, value: point) in references.entrances.entries)
      id: [point.x, point.y],
  },
};

SiteConfig applyFloorPlanReferences(
  SiteConfig site,
  FloorPlanReferences references,
) {
  final floor = site.floorPlan!;
  final box = floor.viewBox;
  final rooms = site.destinations
      .where((room) => room.outlineSvg.isNotEmpty)
      .toList();
  final start = references.start;
  final end = references.end;
  if ([
        start,
        end,
        ...references.entrances.values,
      ].nonNulls.any((point) => !_insideBox(point, box)) ||
      references.entrances.keys.any(
        (id) => !rooms.any((room) => room.id == id),
      )) {
    throw const FormatException(
      'Alignment contains coordinates outside the map or an unknown room',
    );
  }
  final length = site.corridor.lengthMeters;
  var aligned = false;
  var rotation = 0.0;
  String? issue = 'Confirmed corridor endpoints are required';
  if (start != null && end != null) {
    final delta = _subtract(end, start);
    final measured =
        math.sqrt(delta.x * delta.x + delta.y * delta.y) / _mmPerMeter;
    aligned = measured > 0 && (measured - length).abs() <= 0.001;
    if (aligned) {
      if (_crossesWall(start, delta, floor.wallPolygons)) {
        aligned = false;
        issue = 'The confirmed corridor line crosses a measured wall';
      } else {
        rotation = -math.atan2(delta.y, delta.x);
        issue = null;
      }
    } else {
      issue =
          'Map references are ${measured.toStringAsFixed(3)} m apart. The corridor is $length m.';
    }
  }
  final map = _exportMap(
    site.map.asset,
    box,
    start: aligned ? start : null,
    rotation: rotation,
  );
  final cos = math.cos(rotation);
  final sin = math.sin(rotation);
  double? along(MapPixel? door) {
    if (!aligned || door == null) return null;
    final delta = _subtract(door, start!);
    final distance = (delta.x * cos - delta.y * sin) / _mmPerMeter;
    return distance >= -0.001 && distance <= length + 0.001
        ? distance.clamp(0, length)
        : null;
  }

  return SiteConfig(
    schemaVersion: site.schemaVersion,
    siteId: site.siteId,
    siteVersion: site.siteVersion,
    siteName: site.siteName,
    corridor: site.corridor,
    map: map,
    destinations: [
      for (final room in rooms)
        DestinationConfig(
          id: room.id,
          name: room.name,
          distanceMeters: along(references.entrances[room.id]),
          outlineSvg: room.outlineSvg,
          entranceSvg: references.entrances[room.id],
        ),
      if (aligned) ...[
        const DestinationConfig(
          id: 'corridor:start',
          name: 'Corridor start',
          distanceMeters: 0,
        ),
        DestinationConfig(
          id: 'corridor:end',
          name: 'Corridor end',
          distanceMeters: length,
        ),
      ],
    ],
    beacons: site.beacons,
    phoneHeight: site.phoneHeight,
    floorPlan: floor,
    alignmentIssue: issue,
    references: references,
  );
}

MapConfig _exportMap(
  String asset,
  SvgViewBox box, {
  MapPixel? start,
  double rotation = 0,
}) => MapConfig(
  asset: asset,
  widthPixels: box.width,
  heightPixels: box.height,
  originPixels: start == null
      ? (x: 0, y: 0)
      : _subtract(start, (x: box.x, y: box.y)),
  pixelsPerMeter: _mmPerMeter,
  rotationRadians: rotation,
);

BeaconConfig _deploymentBeacon(
  _Fields fields,
  String id,
  String mac,
  double length,
) {
  final enabled = fields.value('enabled');
  if (enabled is! bool) fields.invalid('enabled', 'expected a boolean');
  final z = fields.value('installationHeightMeters') == null
      ? null
      : fields.nonnegativeNumber('installationHeightMeters');
  final lateral = fields.value('lateralOffsetMeters') == null
      ? null
      : fields.number('lateralOffsetMeters');
  final coordinate = fields.value('positionMeters');
  final double? longitudinal;
  final SitePoint point;
  if (coordinate is Map<String, Object?>) {
    if (lateral != null) {
      fields.invalid(
        'lateralOffsetMeters',
        'already specified by positionMeters.y',
      );
    }
    longitudinal = null;
    point = _readPoint(fields.object('positionMeters'));
  } else {
    longitudinal = fields.number('positionMeters');
    if (longitudinal < 0 || longitudinal > length) {
      fields.invalid(
        'positionMeters',
        'expected a longitudinal distance on the corridor',
      );
    }
    point = (x: longitudinal, y: lateral ?? 0);
  }
  LogDistanceCalibration? calibration;
  if (fields.value('calibration') != null) {
    try {
      final fit = fields.object('calibration');
      calibration = switch (fit.value('status')) {
        'provisional' => _readProvisionalFit(fit),
        'validated' => _readCalibration(fit),
        _ => null,
      };
    } on FormatException {
      // A beacon with no usable model is still visible in scanner diagnostics.
    }
  }
  return BeaconConfig(
    id: id,
    name: fields.string('name'),
    macAddress: mac,
    enabled: enabled,
    position: (x: point.x, y: point.y, z: z),
    calibration: calibration,
    longitudinalMeters: longitudinal,
    lateralOffsetMeters: lateral,
  );
}

LogDistanceCalibration _readProvisionalFit(_Fields fit) {
  final rSquared = fit.number('rSquared');
  if (rSquared < 0 || rSquared > 1) {
    fit.invalid('rSquared', 'expected a value in [0, 1]');
  }
  return LogDistanceCalibration(
    version: 'demo',
    phoneModel: 'Unspecified',
    validationReference: 'Previous WAY demo',
    referenceRssiDbm: fit.number('rssiAt1Meter'),
    pathLossExponent: fit.positiveNumber('pathLossExponent'),
    minDistanceMeters: null,
    maxDistanceMeters: null,
    rssiNoiseDb: fit.nonnegativeNumber('rmse'),
    provisional: true,
    rSquared: rSquared,
  );
}

Map<String, MapSegment> _readOpenings(
  _Fields fields,
  Map<String, MapSegment> walls,
  SvgViewBox box,
) {
  return Map.unmodifiable(
    Map.fromEntries(
      fields.uniqueRecords('sourceOpenings', (opening, id) {
        final wall =
            walls[opening.string('wallId')] ??
            opening.invalid('wallId', 'unknown source wall');
        final d = _subtract(wall.end, wall.start);
        final length = math.sqrt(d.x * d.x + d.y * d.y);
        final offset = opening.nonnegativeNumber('offset');
        final halfWidth = opening.positiveNumber('width') / 2;
        if (offset < halfWidth || offset + halfWidth > length) {
          opening.invalid('offset', 'opening extends beyond its source wall');
        }
        MapPixel at(double offset) => (
          x: wall.start.x + d.x * offset / length,
          y: wall.start.y + d.y * offset / length,
        );
        final start = at(offset - halfWidth);
        final end = at(offset + halfWidth);
        if (!_insideBox(start, box) || !_insideBox(end, box)) {
          opening.invalid('offset', 'opening outside the SVG viewBox');
        }
        return MapEntry(id, (start: start, end: end));
      }),
    ),
  );
}

SvgViewBox _readViewBox(_Fields fields) {
  final values = fields.value('svgViewBox');
  if (values is! List<Object?> ||
      values.length != 4 ||
      values.any((value) => value is! num || !value.isFinite)) {
    fields.invalid('svgViewBox', 'expected four finite numbers');
  }
  final box = values.cast<num>().map((value) => value.toDouble()).toList();
  if (box[2] <= 0 || box[3] <= 0) {
    fields.invalid('svgViewBox', 'expected positive dimensions');
  }
  return (x: box[0], y: box[1], width: box[2], height: box[3]);
}

List<List<MapPixel>> _readPolygons(_Fields fields, String key, SvgViewBox box) {
  final list = fields.value(key);
  if (list is! List<Object?>) fields.invalid(key, 'expected an array');
  return List.unmodifiable([
    for (var i = 0; i < list.length; i++)
      _readPolygon(list[i], '${fields.path}.$key[$i]', box),
  ]);
}

List<MapPixel> _readPolygon(Object? value, String path, SvgViewBox box) {
  if (value is! List<Object?> || value.length < 3) {
    throw FormatException(
      '$path: expected a polygon with at least three points',
    );
  }
  return List.unmodifiable(
    [for (var i = 0; i < value.length; i++) _readPair(value[i], '$path[$i]')]
        .map((point) {
          if (!_insideBox(point, box)) {
            throw FormatException('$path: point outside the SVG viewBox');
          }
          return point;
        }),
  );
}

MapPixel _readPair(Object? value, String path) {
  if (value case [final num x, final num y] when x.isFinite && y.isFinite) {
    return (x: x.toDouble(), y: y.toDouble());
  }
  throw FormatException('$path: expected two finite coordinates');
}

bool _insideBox(MapPixel p, SvgViewBox box) =>
    p.x >= box.x &&
    p.x <= box.x + box.width &&
    p.y >= box.y &&
    p.y <= box.y + box.height;

MapPixel _subtract(MapPixel a, MapPixel b) => (x: a.x - b.x, y: a.y - b.y);

/// The export fills wall polygons with the SVG even/odd rule. A positive
/// length inside a filled region invalidates the straight navigable segment.
bool _crossesWall(
  MapPixel start,
  MapPixel direction,
  List<List<MapPixel>> walls,
) {
  final cuts = <double>[0, 1];
  double cross(MapPixel a, MapPixel b) => a.x * b.y - a.y * b.x;
  for (final polygon in walls) {
    var previous = polygon.last;
    for (final vertex in polygon) {
      final wall = _subtract(vertex, previous);
      final denominator = cross(direction, wall);
      if (denominator != 0) {
        final offset = _subtract(previous, start);
        final fraction = cross(offset, wall) / denominator;
        final onWall = cross(offset, direction) / denominator;
        if (fraction > 0 && fraction < 1 && onWall >= 0 && onWall <= 1) {
          cuts.add(fraction);
        }
      }
      previous = vertex;
    }
  }
  cuts.sort();
  for (var i = 1; i < cuts.length; i++) {
    if (cuts[i] - cuts[i - 1] <= 1e-9) continue;
    final fraction = (cuts[i] + cuts[i - 1]) / 2;
    final x = start.x + direction.x * fraction;
    final y = start.y + direction.y * fraction;
    var inside = false;
    for (final polygon in walls) {
      var previous = polygon.last;
      for (final vertex in polygon) {
        if ((previous.y > y) != (vertex.y > y) &&
            x <
                (vertex.x - previous.x) *
                        (y - previous.y) /
                        (vertex.y - previous.y) +
                    previous.x) {
          inside = !inside;
        }
        previous = vertex;
      }
    }
    if (inside) return true;
  }
  return false;
}
