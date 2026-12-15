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
  final metadata = <String, _Fields>{};
  if (deployment.value('destinationMetadata') != null) {
    final entries = deployment.object('destinationMetadata');
    for (final id in entries._values.keys) {
      if (!rooms.any((room) => room.id == id)) {
        entries.invalid(id, 'unknown room ID');
      }
      metadata[id] = entries.object(id);
    }
  }
  final wallPolygons = _readPolygons(geometry, 'wallPolygonsMm', box);
  final doorLeaves = _readPolygons(geometry, 'doorLeafPolygonsMm', box);
  final proposals = <String, String>{};
  final ambiguous = <String>{};
  for (final entry in openings.entries) {
    final door = entry.value;
    if ([door.start, door.end].any(
      (jamb) => !doorLeaves.any(
        (leaf) =>
            leaf.any((vertex) => _distanceSquared(jamb, vertex) <= 61 * 61),
      ),
    )) {
      continue;
    }
    final middle = segmentMidpoint(door);
    final delta = _subtract(door.end, door.start);
    final scale = 180 / math.sqrt(_distanceSquared(door.start, door.end));
    final left = (x: middle.x - delta.y * scale, y: middle.y + delta.x * scale);
    final right = (
      x: middle.x + delta.y * scale,
      y: middle.y - delta.x * scale,
    );
    final adjacent = rooms.where(
      (room) =>
          _insidePolygon(left, room.polygon) ||
          _insidePolygon(right, room.polygon),
    );
    if (adjacent.length == 1) {
      final id = adjacent.single.id;
      if (proposals.containsKey(id)) {
        ambiguous.add(id);
      } else {
        proposals[id] = entry.key;
      }
    }
  }
  ambiguous.forEach(proposals.remove);
  final configuredOpenings = <String, String>{};
  if (deployment.value('provisionalRoomOpenings') != null) {
    final entries = deployment.object('provisionalRoomOpenings');
    for (final id in entries._values.keys) {
      final opening = entries.string(id);
      if (!rooms.any((room) => room.id == id) ||
          !openings.containsKey(opening)) {
        entries.invalid(id, 'unknown room or source opening');
      }
      if (proposals[id] == opening) configuredOpenings[id] = opening;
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
          aliases: metadata[room.id] == null
              ? const []
              : _readAliases(metadata[room.id]!),
          enabled:
              metadata[room.id] == null ||
              _readOptionalBool(metadata[room.id]!, 'enabled', fallback: true),
          provisionalDoorId: proposals[room.id],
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
      wallPolygons: wallPolygons,
      doorLeafPolygons: doorLeaves,
      walls: walls,
      openings: openings,
      suggestedOpenings: Map.unmodifiable(proposals),
      configuredOpenings: Map.unmodifiable(configuredOpenings),
      corridorSuggestion: _inferCorridor(walls.values, length, wallPolygons),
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
  final options = <String, List<EntranceReference>>{};
  if (fields.value('roomEntrances') != null) {
    final entries = fields.object('roomEntrances');
    for (final MapEntry(key: id, :value) in entries._values.entries) {
      EntranceReference readEntrance(Object? value) {
        if (value is String) {
          final opening =
              floor.openings[value] ??
              entries.invalid(id, 'unknown opening ID');
          return EntranceReference(
            svg: segmentMidpoint(opening),
            doorId: value,
          );
        }
        if (value is Map<String, Object?>) {
          final reference = _Fields(value, '${entries.path}.$id');
          final doorId = reference.value('doorId') == null
              ? null
              : reference.string('doorId');
          final opening = doorId == null
              ? null
              : floor.openings[doorId] ??
                    reference.invalid('doorId', 'unknown opening ID');
          final svg =
              point(reference.value('pointMm'), '${reference.path}.pointMm') ??
              (opening == null
                  ? reference.invalid('pointMm', 'missing entrance coordinates')
                  : segmentMidpoint(opening));
          return EntranceReference(
            svg: svg,
            doorId: doorId,
            transverseVerified: _readOptionalBool(
              reference,
              'transverseVerified',
              fallback: false,
            ),
            accessOnly: _readOptionalBool(
              reference,
              'accessOnly',
              fallback: false,
            ),
          );
        }
        return EntranceReference(
          svg:
              point(value, '${entries.path}.$id') ??
              entries.invalid(id, 'missing entrance coordinates'),
        );
      }

      final choices =
          value is List<Object?> && value.isNotEmpty && value.first is! num
          ? value.map(readEntrance).toList()
          : [readEntrance(value)];
      final doorIds = <String>{};
      final positions = <MapPixel>{};
      for (final choice in choices) {
        final door = choice.doorId;
        if ((door != null && !doorIds.add(door)) ||
            !positions.add(choice.svg)) {
          entries.invalid(id, 'duplicate entrance');
        }
      }
      entrances[id] = choices.first.svg;
      options[id] = List.unmodifiable(choices);
    }
  }
  return FloorPlanReferences(
    start: point(fields.value('startMm'), 'alignment.startMm'),
    end: point(fields.value('endMm'), 'alignment.endMm'),
    entrances: Map.unmodifiable(entrances),
    entranceOptions: Map.unmodifiable(options),
    visualAlignment: _readOptionalBool(
      fields,
      'visualAlignment',
      fallback: false,
    ),
  );
}

Map<String, Object?> encodeFloorPlanReferences(
  FloorPlanReferences references,
) => {
  'coordinateSpace': 'svgMillimeters',
  if (references.visualAlignment) 'visualAlignment': true,
  if (references.start case final point?) 'startMm': [point.x, point.y],
  if (references.end case final point?) 'endMm': [point.x, point.y],
  'roomEntrances': {
    for (final id in {
      ...references.entrances.keys,
      ...references.entranceOptions.keys,
    })
      id: [
        for (final option in references.optionsFor(id))
          {
            'pointMm': [option.svg.x, option.svg.y],
            'doorId': ?option.doorId,
            if (option.transverseVerified) 'transverseVerified': true,
            if (option.accessOnly) 'accessOnly': true,
          },
      ],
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
  final roomIds = {
    ...references.entrances.keys,
    ...references.entranceOptions.keys,
  };
  if ([start, end].nonNulls.any((point) => !_insideBox(point, box)) ||
      roomIds.any((id) => !rooms.any((room) => room.id == id)) ||
      roomIds
          .expand(references.optionsFor)
          .any(
            (option) =>
                !_insideBox(option.svg, box) ||
                (option.doorId != null &&
                    !floor.openings.containsKey(option.doorId)),
          )) {
    throw const FormatException(
      'Alignment contains coordinates outside the map or an unknown room',
    );
  }
  final length = site.corridor.lengthMeters;
  var aligned = false;
  var rotation = 0.0;
  var longitudinalScale = _mmPerMeter;
  String? notice;
  String? issue = 'Confirmed corridor endpoints are required';
  if (start != null && end != null) {
    final delta = _subtract(end, start);
    final measured =
        math.sqrt(delta.x * delta.x + delta.y * delta.y) / _mmPerMeter;
    final discrepancy = (measured - length).abs();
    if (references.visualAlignment && end.y <= start.y) {
      issue = 'Choose B1 at the top and B3 at the bottom.';
    } else if (measured > 0 &&
        (discrepancy <= 0.001 ||
            (references.visualAlignment && discrepancy <= length * 0.10))) {
      if (_crossesWall(start, delta, floor.wallPolygons)) {
        issue = 'The confirmed corridor line crosses a measured wall';
      } else {
        aligned = true;
        rotation = -math.atan2(delta.y, delta.x);
        longitudinalScale = measured * _mmPerMeter / length;
        issue = null;
        if (discrepancy > 0.001) {
          notice =
              'Selected map span: ${measured.toStringAsFixed(3)} m. '
              'Tracking span: $length m. Marker positions are interpolated.';
        }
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
    longitudinalScale: longitudinalScale,
  );
  DestinationEntranceConfig entrance(EntranceReference reference) {
    final pending = DestinationEntranceConfig(reference: reference);
    if (!aligned) return pending;
    final min = (x: box.x, y: box.y);
    final point = map.siteAt(_subtract(reference.svg, min));
    if (point.x < -0.001 || point.x > length + 0.001) return pending;
    if (reference.accessOnly && point.y.abs() > 0.35) return pending;
    final access = point.x.clamp(0.0, length).toDouble();
    final pixel = map.pixelAt(site.corridor.pointAt(access));
    final accessSvg = (x: pixel.x + box.x, y: pixel.y + box.y);
    if (_crossesWall(
      accessSvg,
      _subtract(reference.svg, accessSvg),
      floor.wallPolygons,
    )) {
      return pending;
    }
    return DestinationEntranceConfig(
      reference: reference,
      accessMetres: access,
      transverseEnd: reference.transverseVerified && !reference.accessOnly
          ? point
          : null,
    );
  }

  DestinationConfig configureRoom(DestinationConfig room) {
    final explicit = references.optionsFor(room.id);
    final choices = [
      for (final reference in explicit)
        if (references.visualAlignment &&
            reference.doorId != null &&
            floor.suggestedOpenings[room.id] != reference.doorId)
          DestinationEntranceConfig(reference: reference)
        else
          entrance(reference),
      if (floor.configuredOpenings[room.id] case final opening?
          when explicit.isEmpty && aligned)
        entrance(
          EntranceReference(
            svg: segmentMidpoint(floor.openings[opening]!),
            doorId: opening,
          ),
        ),
    ];
    final accessible = choices
        .where((entrance) => entrance.accessMetres != null)
        .firstOrNull;
    return DestinationConfig(
      id: room.id,
      name: room.name,
      distanceMeters: accessible?.accessMetres,
      outlineSvg: room.outlineSvg,
      entranceSvg: switch ((accessible ?? choices.firstOrNull)?.reference) {
        final EntranceReference ref when !ref.accessOnly => ref.svg,
        _ => null,
      },
      aliases: room.aliases,
      enabled: room.enabled,
      entrances: List.unmodifiable(choices),
      provisionalDoorId: room.provisionalDoorId,
    );
  }

  return SiteConfig(
    schemaVersion: site.schemaVersion,
    siteId: site.siteId,
    siteVersion: site.siteVersion,
    siteName: site.siteName,
    corridor: site.corridor,
    map: map,
    destinations: [
      ...rooms.map(configureRoom),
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
    alignmentNotice: notice,
    references: references,
  );
}

MapConfig _exportMap(
  String asset,
  SvgViewBox box, {
  MapPixel? start,
  double rotation = 0,
  double longitudinalScale = _mmPerMeter,
}) => MapConfig(
  asset: asset,
  widthPixels: box.width,
  heightPixels: box.height,
  originPixels: start == null
      ? (x: 0, y: 0)
      : _subtract(start, (x: box.x, y: box.y)),
  pixelsPerMeter: _mmPerMeter,
  longitudinalPixelsPerMeter: longitudinalScale,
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

double _distanceSquared(MapPixel a, MapPixel b) {
  final d = _subtract(a, b);
  return d.x * d.x + d.y * d.y;
}

bool _insidePolygon(MapPixel point, List<MapPixel> polygon) {
  var inside = false;
  var last = polygon.last;
  for (final next in polygon) {
    if ((last.y > point.y) != (next.y > point.y) &&
        point.x <
            last.x +
                (next.x - last.x) * (point.y - last.y) / (next.y - last.y)) {
      inside = !inside;
    }
    last = next;
  }
  return inside;
}

/// Find a unique narrow pair of long, approximately vertical source walls.
/// Their common span gives a visual guide. It carries no beacon survey.
({MapSegment overlap, double shorterWallMm, double longerWallMm})?
_inferCorridor(
  Iterable<MapSegment> walls,
  double length,
  List<List<MapPixel>> polygons,
) {
  final ordered =
      [
        for (final wall in walls)
          if (wall.start.y < wall.end.y)
            wall
          else
            (start: wall.end, end: wall.start),
      ].where((wall) {
        final d = _subtract(wall.end, wall.start);
        return d.y >= length * 750 && d.x.abs() <= d.y * 0.05;
      }).toList();
  final candidates =
      <({MapSegment overlap, double shorterWallMm, double longerWallMm})>[];
  double xAt(MapSegment wall, double y) =>
      wall.start.x +
      (wall.end.x - wall.start.x) *
          (y - wall.start.y) /
          (wall.end.y - wall.start.y);
  for (var i = 0; i < ordered.length; i++) {
    final a = ordered[i];
    for (final b in ordered.skip(i + 1)) {
      final top = math.max(a.start.y, b.start.y);
      final bottom = math.min(a.end.y, b.end.y);
      if (bottom - top < length * 750 ||
          [top, bottom].any((y) {
            final gap = (xAt(a, y) - xAt(b, y)).abs();
            return gap < 450 || gap > 3500;
          })) {
        continue;
      }
      MapPixel midpoint(double y) => (x: (xAt(a, y) + xAt(b, y)) / 2, y: y);
      final start = midpoint(top);
      final end = midpoint(bottom);
      if (_crossesWall(start, _subtract(end, start), polygons)) continue;
      final aLength = math.sqrt(_distanceSquared(a.start, a.end));
      final bLength = math.sqrt(_distanceSquared(b.start, b.end));
      candidates.add((
        overlap: (start: start, end: end),
        shorterWallMm: math.min(aLength, bLength),
        longerWallMm: math.max(aLength, bLength),
      ));
    }
  }
  return candidates.length == 1 ? candidates.single : null;
}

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
