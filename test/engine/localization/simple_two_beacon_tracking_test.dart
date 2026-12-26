import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/positioning_options.dart';
import 'package:way/engine/localization/simple_two_beacon_tracking.dart';

void main() {
  test(
    'first pair seeds the display and then only the latest target is followed',
    () {
      final tracking = SimpleTwoBeaconTracking();
      tracking.update(availableBeacons: 1, single: _single('B1', 0, 2));
      tracking.advance();
      expect(tracking.metres, isNull);
      _followPair(tracking, 2);
      expect(tracking.metres, 2);
      expect(tracking.diagnostics.method, SimpleTrackingMethod.twoBeacon);
      _followPair(tracking, 8);
      expect(tracking.metres, 2);
      for (var i = 1; i <= 12; i++) {
        tracking.advance();
        expect(tracking.metres, 2 + .5 * i);
      }
      _followPair(tracking, 1);
      tracking.advance();
      expect(tracking.metres, 7.5);
      _followPair(tracking, 7.8);
      tracking.advance();
      expect(tracking.metres, 7.8);
      expect(
        SimpleTwoBeaconTracking.interval,
        const Duration(milliseconds: 500),
      );
    },
  );

  test('a remaining endpoint drives motion both ways and recovery changes the edge without a jump', () {
    final tracking = SimpleTwoBeaconTracking();
    _followPair(tracking, 5);
    tracking.update(availableBeacons: 1, single: _single('B2', 9.6, 6));
    expect(tracking.target?.metres, closeTo(3.6, 1e-9));
    expect(tracking.target?.supportsArrival, isTrue);
    expect(tracking.diagnostics.method, SimpleTrackingMethod.singleBeacon);
    expect(tracking.diagnostics.remainingBeaconId, 'B2');
    expect(tracking.diagnostics.remainingRangeMetres, 6);
    expect(tracking.diagnostics.confidence, inExclusiveRange(0, .6));
    tracking.advance();
    expect(tracking.diagnostics.appliedIncrementMetres, -.5);
    tracking.update(availableBeacons: 1, single: _single('B1', 0, 7));
    tracking.advance();
    expect(tracking.metres, 5);
    expect(tracking.diagnostics.appliedIncrementMetres, .5);

    tracking.update(availableBeacons: 0);
    tracking.advance();
    expect(tracking.metres, 5);
    expect(tracking.diagnostics.method, SimpleTrackingMethod.hold);
    expect(tracking.diagnostics.edge?.startId, 'B1');
    _followPair(
      tracking,
      15,
      start: 'B2',
      end: 'B3',
      startMetres: 9.6,
      endMetres: 19.2,
    );
    tracking.advance();
    expect(tracking.metres, 5.5);
    expect(tracking.diagnostics.edge?.startId, 'B2');
  });

  test('an interior beacon uses a clearly established side and holds after ambiguous loss', () {
    final tracking = SimpleTwoBeaconTracking();
    _followPair(tracking, 7, end: 'B3', endMetres: 19.2);
    final interior = _single('B2', 9.6, 2);
    tracking.update(availableBeacons: 1, single: interior);
    expect(tracking.target?.metres, closeTo(7.6, 1e-9));
    expect(tracking.target?.supportsArrival, isFalse);
    tracking.advance();
    expect(tracking.metres, 7.5);

    tracking.update(availableBeacons: 0);
    tracking.update(availableBeacons: 1, single: interior);
    tracking.advance();
    expect(tracking.metres, 7.5);
    expect(tracking.target, isNull);
    expect(tracking.diagnostics.reason, contains('previous side is unclear'));

    final midpoint = SimpleTwoBeaconTracking();
    _followPair(midpoint, 9.6, end: 'B3', endMetres: 19.2);
    midpoint.update(availableBeacons: 1, single: interior);
    expect(midpoint.diagnostics.method, SimpleTrackingMethod.hold);
    expect(midpoint.metres, 9.6);
  });

  test('limits an overshoot, holds an outlying anchor and rejects an unusable range', () {
    final tracking = SimpleTwoBeaconTracking();
    _followPair(tracking, 9.4);
    tracking.update(availableBeacons: 1, single: _single('B1', 0, 11));
    expect(tracking.target?.supportsArrival, isFalse);
    expect(tracking.target?.metres, 9.6);
    expect(tracking.diagnostics.reason, contains('edge boundary'));
    tracking.advance();
    expect(tracking.metres, 9.6);
    expect(tracking.diagnostics.appliedIncrementMetres, closeTo(.2, 1e-9));

    tracking.update(availableBeacons: 1, single: _single('B3', 19.2, 4));
    expect(tracking.diagnostics.reason, contains('does not reach'));
    tracking.update(availableBeacons: 1, single: _single('B1', 0, 26));
    expect(tracking.target, isNull);
    expect(tracking.diagnostics.reason, contains('range is invalid'));
    expect(tracking.metres, 9.6);
  });
}

void _followPair(
  SimpleTwoBeaconTracking tracking,
  double metres, {
  String start = 'B1',
  String end = 'B2',
  double startMetres = 0,
  double endMetres = 9.6,
}) => tracking.update(
  availableBeacons: 2,
  pair: (
    metres: metres,
    variance: .5,
    confidence: .8,
    rangeDisagreementMetres: 0,
    rangeResidualInNoiseUnits: 0,
    contributors: {start: 100, end: 101},
    method: PositionEstimationMode.nearestTwo,
    startBeaconId: start,
    endBeaconId: end,
    startMetres: startMetres,
    endMetres: endMetres,
    closestBeaconId: start,
    measuredClosestBeaconId: start,
    segmentLengthMetres: endMetres - startMetres,
    rangeClamped: false,
    provisional: false,
    beyondSegmentBeaconIds: const [],
  ),
);

SingleBeaconRange _single(String id, double along, double distance) => (
  id: id,
  reading: (
    estimate: (metres: distance, outsideCalibrationRange: distance > 10),
    timestampMicros: 120,
  ),
  anchor: (along: along, relativeNoise: .15, maximumUsableDistance: 25),
);
