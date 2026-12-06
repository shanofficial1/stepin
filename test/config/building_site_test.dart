import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/site_config.dart';
import 'package:way/config/site_config_parser.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/rssi/log_distance_ranging.dart';
import 'package:way/infrastructure/floor_plan_reference_store.dart';
import 'package:way/presentation/map/floor_plan_projection.dart';
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String json, svg, deployment;
  late SiteConfig actual;

  SiteConfig parse({String? floor, String? beacons}) => parseBuildingSite(
    floorPlanJson: floor ?? json,
    beaconJson: beacons ?? deployment,
    jsonAsset: buildingJsonAsset,
    svgAsset: buildingSvgAsset,
  );

  setUpAll(() async {
    json = await File(buildingJsonAsset).readAsString();
    svg = await File(buildingSvgAsset).readAsString();
    deployment = await File(beaconConfigAsset).readAsString();
    actual = parse();
  });

  test('starts from both original bundled assets and the provisional radio deployment', () async {
    final site = (await loadBundledSiteConfig(rootBundle))!;
    expect(site.floorPlan!.viewBox, (
      x: 0.0,
      y: 0.0,
      width: 15300.0,
      height: 24700.0,
    ));
    expect(site.floorPlan!.walls, hasLength(19));
    expect(site.floorPlan!.wallPolygons, hasLength(3));
    expect(site.floorPlan!.doorLeafPolygons, hasLength(12));
    expect(site.destinations, hasLength(9));
    expect(
      site.destinations.every(
        (room) => room.entranceSvg == null && room.distanceMeters == null,
      ),
      isTrue,
    );
    expect(site.hasCorridorAlignment, isFalse);
    expect(site.corridor.lengthMeters, 19.2);
    expect(site.beacons.map((beacon) => beacon.macAddress), [
      '30:76:F5:60:21:9A',
      '8C:94:DF:61:40:92',
      '68:09:47:77:10:DE',
    ]);
    expect(site.beacons.map((beacon) => beacon.longitudinalMeters), [
      0.0,
      9.6,
      19.2,
    ]);
    for (final beacon in site.beacons) {
      expect(beacon.position.z, isNull);
      expect(beacon.hasHorizontalCoordinates, isFalse);
      expect(beacon.calibration!.provisional, isTrue);
      expect(beacon.calibration!.maxDistanceMeters, isNull);
      final model = LogDistanceRanging.fromCalibration(beacon.calibration)!;
      expect(model.estimate(beacon.calibration!.referenceRssiDbm), (
        metres: 1.0,
        outsideCalibrationRange: true,
      ));
    }
  });

  test('the six proposed door assignments match the measured SVG and adjacent room polygons', () {
    final floor = actual.floorPlan!;
    final svgRoot = XmlDocument.parse(svg).rootElement;
    final doorGroup = svgRoot
        .findElements('g')
        .singleWhere((group) => group.getAttribute('id') == 'doors');
    final doorLeaves = doorGroup
        .findElements('polygon')
        .map(_svgPolygon)
        .toList();
    expect(doorLeaves, floor.doorLeafPolygons);
    final roomGroup = svgRoot
        .findElements('g')
        .singleWhere((group) => group.getAttribute('id') == 'rooms');
    final roomPolygons = {
      for (final room in roomGroup.findElements('polygon'))
        room.getAttribute('id'): _svgPolygon(room),
    };
    expect(floor.suggestedOpenings, hasLength(6));
    for (final room in actual.destinations) {
      expect(roomPolygons[room.id], room.outlineSvg);
      final doorId = floor.suggestedOpenings[room.id];
      if (doorId == null) continue;
      final door = floor.openings[doorId]!;
      for (final jamb in [door.start, door.end]) {
        expect(
          doorLeaves
              .expand((leaf) => leaf)
              .any((vertex) => _distance(jamb, vertex) < 61),
          isTrue,
          reason: doorId,
        );
      }
      final mid = segmentMidpoint(door);
      final adjacentRooms = actual.destinations.where(
        (room) =>
            _insideRoom((x: mid.x - 180, y: mid.y), room.outlineSvg) ||
            _insideRoom((x: mid.x + 180, y: mid.y), room.outlineSvg),
      );
      expect(adjacentRooms.map((room) => room.id), [room.id], reason: doorId);
      final projection = FloorPlanProjection(actual);
      final pick = projection.pick(projection.sceneAtSvg(mid), 0.01)!;
      expect(pick.geometryId, doorId);
      expect(pick.roomino.x, closeTo(mid.x - 6500, 1e-8));
      expect(pick.roomino.y, closeTo(mid.y + 102700, 1e-8));
    }
  });

  test('preserves the SVG scale and handles offsets, rotation, doors and both endpoints', () {
    final floor = jsonDecode(json) as Map<String, dynamic>;
    floor['svgViewBox'] = [-100, -200, 15400, 24900];
    // The oblique segment is a transform fixture independent of walkability.
    floor['wallPolygonsMm'] = [];
    final unaligned = parse(floor: jsonEncode(floor));
    final refs = readFloorPlanReferences(unaligned, {
      'coordinateSpace': 'roominoMillimeters',
      'startMm': [-6000, 104700],
      'endMm': [5520, 120060],
      'roomEntrances': {'area_u1x0xpae3k': 'door_p46k0c1qag'},
    });
    final aligned = applyFloorPlanReferences(unaligned, refs);
    final projection = FloorPlanProjection(aligned);
    expect(aligned.hasCorridorAlignment, isTrue);
    expect(aligned.map.pixelsPerMeter, 1000);
    expect(projection.svgAtSite(aligned.corridor.start), (x: 500.0, y: 2000.0));
    final end = projection.svgAtSite(aligned.corridor.end)!;
    expect(end.x, closeTo(12020, 1e-8));
    expect(end.y, closeTo(17360, 1e-8));
    for (final beacon in aligned.beacons) {
      final svg = projection.svgAtSite(
        aligned.corridor.pointAt(beacon.longitudinalMeters!),
      )!;
      final point = projection.sceneAtSvg(svg);
      expect(point.dx, closeTo(0, 1e-8));
      expect(point.dy, closeTo(beacon.longitudinalMeters!, 1e-8));
      expect(projection.svgAtScene(point).x, closeTo(svg.x, 1e-8));
    }
    expect(aligned.destinations.last.distanceMeters, 19.2);
    expect(
      aligned.destinations.first.entranceSvg,
      refs.entrances['area_u1x0xpae3k'],
    );
    expect(aligned.destinations.first.distanceMeters, isPositive);
  });

  test('reports an inconsistent survey without rescaling or exposing a corridor route', () {
    final aligned = applyFloorPlanReferences(
      actual,
      const FloorPlanReferences(
        start: (x: 6150, y: 5010),
        end: (x: 6150, y: 24300),
      ),
    );
    expect(aligned.hasCorridorAlignment, isFalse);
    expect(aligned.alignmentIssue, contains('19.290 m'));
    expect(aligned.corridor.lengthMeters, 19.2);
    expect(aligned.map.pixelsPerMeter, 1000);
    expect(aligned.destinations, hasLength(9));
  });

  test('accepts arbitrary enabled and disabled anchors with optional geometry and calibration', () {
    final config = jsonDecode(deployment) as Map<String, dynamic>;
    final beacons = config['beacons'] as List<dynamic>;
    beacons[0]['enabled'] = false;
    beacons[1].remove('calibration');
    beacons.add({
      ...beacons[2] as Map<String, dynamic>,
      'id': 'Lab',
      'macAddress': '2E:00:00:00:00:01',
      'positionMeters': {'x': 4.2, 'y': -1.4},
      'installationHeightMeters': 2.1,
    });
    final site = parse(beacons: jsonEncode(config));
    expect(site.beacons, hasLength(4));
    expect(site.beacons[0].enabled, isFalse);
    expect(site.beacons[1].calibration, isNull);
    expect(site.beacons.last.position, (x: 4.2, y: -1.4, z: 2.1));
    expect(site.beacons.last.hasHorizontalCoordinates, isTrue);
    final result = CorridorLocalizer(site).estimate(
      {
        'B1': (rssiDbm: -60, timestampMicros: 1),
        'B2': (rssiDbm: -60, timestampMicros: 1),
      },
      nowMicros: 1,
      freshnessWindow: const Duration(seconds: 1),
    );
    expect(result.status, CorridorEstimateStatus.noFreshEvidence);
    beacons.clear();
    expect(parse(beacons: jsonEncode(config)).beacons, isEmpty);
  });

  test('rejects duplicate MAC addresses, invalid coordinates and malformed floor data', () {
    final config = jsonDecode(deployment) as Map<String, dynamic>;
    final beacons = config['beacons'] as List<dynamic>;
    beacons[1]['macAddress'] = (beacons[0]['macAddress'] as String)
        .toLowerCase();
    expect(() => parse(beacons: jsonEncode(config)), throwsFormatException);
    beacons[1]['macAddress'] = '2E:00:00:00:00:01';
    beacons[1]['installationHeightMeters'] = -0.8;
    expect(() => parse(beacons: jsonEncode(config)), throwsFormatException);
    beacons[1].remove('installationHeightMeters');
    beacons[1]['positionMeters'] = 19.3;
    expect(() => parse(beacons: jsonEncode(config)), throwsFormatException);
    expect(() => parse(floor: '{'), throwsFormatException);
    expect(
      () => parse(floor: json.replaceFirst('millimeters', 'pixels')),
      throwsFormatException,
    );
  });

  test('distinguishes malformed SVG, viewBox offsets and inconsistent viewport dimensions', () {
    final box = actual.floorPlan!.viewBox;
    expect(() => validateBuildingSvg(svg, box), returnsNormally);
    expect(() => validateBuildingSvg('<svg', box), throwsFormatException);
    expect(
      () =>
          validateBuildingSvg(svg, (x: 10, y: 0, width: 15300, height: 24700)),
      throwsFormatException,
    );
    expect(
      () => validateBuildingSvg(
        svg.replaceFirst('width="15300"', 'width="23000"'),
        box,
      ),
      throwsFormatException,
    );
  });

  test('round-trips local confirmed references and rejects a different deployment revision', () async {
    const store = FloorPlanReferenceStore();
    const channel = MethodChannel('com.way.indoornav.way/map_references');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? saved;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'read') return saved;
      saved = call.arguments as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final verified = applyFloorPlanReferences(
      actual,
      const FloorPlanReferences(
        start: (x: 6150, y: 5100),
        end: (x: 6150, y: 24300),
      ),
    );
    await store.save(verified);
    expect(
      (await store.restore(actual))?.references.end,
      verified.references.end,
    );
    saved = saved!.replaceFirst('"siteVersion":"1"', '"siteVersion":"2"');
    expect(await store.restore(actual), same(actual));
    saved = '{';
    expect(await store.restore(actual), same(actual));
  });
}

List<MapPixel> _svgPolygon(XmlElement element) =>
    element.getAttribute('points')!.trim().split(RegExp(r'\s+')).map((pair) {
      final values = pair.split(',').map(double.parse).toList();
      return (x: values[0], y: values[1]);
    }).toList();

double _distance(MapPixel a, MapPixel b) =>
    math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.y - b.y, 2));

bool _insideRoom(MapPixel point, List<MapPixel> polygon) {
  var inside = false;
  var previous = polygon.last;
  for (final next in polygon) {
    if ((previous.y > point.y) != (next.y > point.y) &&
        point.x <
            (next.x - previous.x) *
                    (point.y - previous.y) /
                    (next.y - previous.y) +
                previous.x) {
      inside = !inside;
    }
    previous = next;
  }
  return inside;
}
