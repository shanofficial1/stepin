import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/site_config.dart';
import 'package:way/config/site_config_parser.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/engine/navigation/destination_service.dart';
import 'package:way/engine/rssi/log_distance_ranging.dart';
import 'package:way/infrastructure/floor_plan_reference_store.dart';
import 'package:way/presentation/map/floor_plan_projection.dart';
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String json, svg, deployment;
  late SiteConfig actual;

  test('an exact-length reference pair through a measured wall cannot enable guidance', () {
    final crossing = applyFloorPlanReferences(
      actual,
      const FloorPlanReferences(
        start: (x: 500, y: 2000),
        end: (x: 12020, y: 17360),
      ),
    );
    expect(crossing.hasCorridorAlignment, isFalse);
    expect(crossing.alignmentIssue, contains('crosses a measured wall'));
  });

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

  test(
    'searches configured aliases and exposes provisional and disabled rooms',
    () {
      const ai = 'area_fdie1ku0vb';
      const msc = 'area_u1x0xpae3k';
      final config = jsonDecode(deployment) as Map<String, dynamic>;
      config['destinationMetadata'] = {
        ai: {
          'aliases': ['Artificial intelligence'],
        },
        msc: {'enabled': false},
      };
      final site = parse(beacons: jsonEncode(config));
      final catalogue = DestinationService(site);
      final room = catalogue.search('  ARTIFICIAL INT ').single;
      expect(room.config.id, ai);
      expect(room.config.outlineSvg, isNotEmpty);
      expect(room.config.provisionalDoorId, 'door_pz2ip0vl8e');
      expect(room.availability, DestinationAvailability.alignmentPending);
      expect(room.accesses, isEmpty);
      expect(
        catalogue.byId(msc)?.availability,
        DestinationAvailability.disabled,
      );
      expect(catalogue.search(''), hasLength(9));
    },
  );

  test('loads multiple verified thresholds and declines a projected access through a wall', () {
    const ai = 'area_fdie1ku0vb';
    const staff = 'area_74wp1jhm2x';
    const chamber = 'area_f8u81u2f5f';
    final refs = readFloorPlanReferences(actual, {
      'coordinateSpace': 'svgMillimeters',
      'startMm': [6150, 5100],
      'endMm': [6150, 24300],
      'roomEntrances': {
        ai: [
          {'doorId': 'door_pz2ip0vl8e', 'transverseVerified': true},
          {
            'pointMm': [6150, 15500],
          },
        ],
        staff: [7000, 9000],
      },
    });
    final stored = readFloorPlanReferences(
      actual,
      encodeFloorPlanReferences(refs),
    );
    final site = applyFloorPlanReferences(actual, stored);
    final catalogue = DestinationService(site);
    final accesses = catalogue.byId(ai)!.accesses;
    expect(accesses, hasLength(2));
    final first = accesses.first;
    expect(first.doorId, 'door_pz2ip0vl8e');
    expect(first.transverseMetres, closeTo(0.337, 0.002));
    expect(first.point.x, closeTo((first.entranceSvg!.y - 5100) / 1000, 1e-9));
    expect(accesses.last.transverseMetres, 0);
    expect(
      catalogue.byId(staff)?.availability,
      DestinationAvailability.inaccessible,
    );
    expect(
      catalogue.byId(chamber)?.availability,
      DestinationAvailability.entranceUnverified,
    );
    expect(catalogue.byId('corridor:end')?.accesses.single.metres, 19.2);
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
      'B0:CB:D8:E9:02:6A',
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

  test('configured source doorways give wall-checked corridor access after alignment', () async {
    final bundled = (await loadBundledSiteConfig(rootBundle))!;
    final aligned = applyFloorPlanReferences(
      bundled,
      const FloorPlanReferences(
        start: (x: 6150, y: 5100),
        end: (x: 6150, y: 24300),
      ),
    );
    final catalogue = DestinationService(aligned);
    final links = aligned.floorPlan!.configuredOpenings;
    expect(links, hasLength(6));
    expect(
      catalogue.byId('area_fdie1ku0vb')?.availability,
      DestinationAvailability.available,
    );
    for (final room in catalogue.all.where(
      (room) => room.config.outlineSvg.isNotEmpty,
    )) {
      if (room.accesses.isEmpty) {
        expect(room.availability, isNot(DestinationAvailability.available));
        continue;
      }
      final access = room.accesses.single;
      expect(access.doorId, links[room.config.id]);
      expect(
        access.entranceSvg,
        segmentMidpoint(aligned.floorPlan!.openings[access.doorId]!),
      );
      expect(access.transverseEnd, isNull);
      expect(access.point, aligned.corridor.pointAt(access.metres));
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

  test('derives the common corridor span and interpolates verified visual references', () {
    final suggestion = actual.floorPlan!.corridorSuggestion!;
    expect(suggestion.shorterWallMm / 1000, closeTo(18.389, 0.001));
    expect(suggestion.longerWallMm / 1000, closeTo(20.143, 0.001));
    expect(actual.hasCorridorAlignment, isFalse);
    final (start: start, end: end) = suggestion.overlap;
    final visual = applyFloorPlanReferences(
      actual,
      FloorPlanReferences(start: start, end: end, visualAlignment: true),
    );
    expect(visual.hasCorridorAlignment, isTrue);
    expect(visual.alignmentNotice, contains('18.389 m'));
    expect(visual.map.pixelsPerMeter, 1000);
    final projection = FloorPlanProjection(visual);
    for (final metres in [0.0, 6.3, 9.6, 19.2]) {
      final fraction = metres / 19.2;
      final expected = (
        x: start.x + fraction * (end.x - start.x),
        y: start.y + fraction * (end.y - start.y),
      );
      final point = projection.svgAtSite(visual.corridor.pointAt(metres))!;
      expect(point.x, closeTo(expected.x, 1e-8));
      expect(point.y, closeTo(expected.y, 1e-8));
      final scene = projection.sceneAtDistance(metres);
      expect(projection.sceneAtSvg(point).dy, closeTo(scene.dy, 1e-8));
    }
    final reversed = applyFloorPlanReferences(
      actual,
      FloorPlanReferences(start: end, end: start, visualAlignment: true),
    );
    expect(reversed.hasCorridorAlignment, isFalse);
    expect(reversed.alignmentIssue, contains('at the top'));
    expect(
      readFloorPlanReferences(
        actual,
        encodeFloorPlanReferences(visual.references),
      ).visualAlignment,
      isTrue,
    );
  });

  test(
    'a verified corridor access is stored separately from a room threshold',
    () {
      const room = 'area_fdie1ku0vb';
      final site = applyFloorPlanReferences(
        actual,
        const FloorPlanReferences(
          start: (x: 6150, y: 5100),
          end: (x: 6150, y: 24300),
          visualAlignment: true,
          entranceOptions: {
            room: [
              EntranceReference(svg: (x: 6150, y: 15000), accessOnly: true),
            ],
          },
        ),
      );
      final access = DestinationService(site).byId(room)!.accesses.single;
      expect(access.entranceSvg, isNull);
      expect(access.metres, closeTo(9.9, 1e-8));
      expect(access.side, 0);
      expect(
        site.destinations.firstWhere((item) => item.id == room).outlineSvg,
        isNotEmpty,
      );
    },
  );

  test(
    'missing long side walls leave automatic corridor inference unavailable',
    () {
      final floor = jsonDecode(json) as Map<String, dynamic>;
      floor['sourceWalls'] = [];
      floor['sourceOpenings'] = [];
      final config = jsonDecode(deployment) as Map<String, dynamic>;
      config.remove('provisionalRoomOpenings');
      final site = parse(floor: jsonEncode(floor), beacons: jsonEncode(config));
      expect(site.floorPlan!.corridorSuggestion, isNull);
      expect(site.hasCorridorAlignment, isFalse);
    },
  );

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
    final unconfirmed = applyFloorPlanReferences(
      actual,
      const FloorPlanReferences(),
    );
    await store.save(unconfirmed);
    expect(await store.restore(verified), same(verified));
    await store.save(verified);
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
