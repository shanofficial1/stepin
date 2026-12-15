import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/site_config.dart';
import 'package:way/domain/path_segment.dart';
import 'package:way/engine/navigation/destination_service.dart';
import 'package:way/engine/navigation/navigation_service.dart';
import 'package:way/engine/navigation/route_calculation_service.dart';

void main() {
  final path = StraightCorridor(
    id: 'test',
    start: (x: 0, y: 0),
    end: (x: 19.2, y: 0),
  );
  late NavigationService session;

  DestinationAccess access(double metres, {int side = 0, SitePoint? door}) =>
      DestinationAccess(
        metres: metres,
        point: path.pointAt(metres),
        side: side,
        transverseEnd: door,
      );

  NavigationDestination room(String id, List<DestinationAccess> accesses) =>
      NavigationDestination(
        DestinationConfig(
          id: id,
          name: id,
          distanceMeters: accesses.firstOrNull?.metres,
        ),
        accesses.isEmpty
            ? DestinationAvailability.entranceUnverified
            : DestinationAvailability.available,
        accesses,
      );

  void fix(
    double? metres,
    int ms, {
    int? radioMs,
    double confidence = 0.8,
    double? uncertainty = 0.3,
    bool held = false,
    bool walking = false,
    bool reanchored = false,
  }) {
    session.update((
      metres: metres,
      confidence: confidence,
      uncertaintyMetres: uncertainty,
      held: held,
      walking: walking,
      reanchored: reanchored,
      nowNanos: ms * 1000000,
      positionNanos: ms * 1000000,
      radioNanos: radioMs == null ? null : radioMs * 1000000,
    ));
  }

  setUp(() => session = NavigationService(path));

  test('straight corridor routes both ways and measures a verified connector separately', () {
    const calculator = CorridorRouteCalculationService();
    final destination = access(7.5, door: (x: 7.5, y: 1.2));
    final forward = calculator.calculate(path, 3.5, destination)!;
    expect(forward.direction, CorridorDirection.towardEnd);
    expect(forward.longitudinalMetres, 4);
    expect(forward.transverseMetres, 1.2);
    expect(forward.remainingMetres, 5.2);
    expect(forward.points, [
      path.pointAt(3.5),
      path.pointAt(7.5),
      (x: 7.5, y: 1.2),
    ]);
    final reverse = calculator.calculate(path, 10, destination)!;
    expect(reverse.direction, CorridorDirection.towardStart);
    expect(reverse.remainingMetres, 3.7);
    expect(
      calculator.calculate(path, 7.5, destination)?.direction,
      CorridorDirection.none,
    );
    expect(calculator.calculate(path, double.nan, destination), isNull);
    expect(calculator.calculate(path, 20, destination), isNull);
    expect(
      calculator.calculate(
        path,
        2,
        DestinationAccess(metres: 7, point: (x: 7, y: 5)),
      ),
      isNull,
    );
  });

  test('retains a chosen entrance until the session changes and supports cancellation', () {
    final east = access(15);
    final west = access(3);
    expect(session.state, NavigationState.idle);
    session.select(room('two doors', [west, east]));
    expect(session.state, NavigationState.waitingForPosition);
    fix(12, 500);
    expect(session.access, same(east));
    fix(4, 1000);
    expect(session.access, same(east));
    session.select(room('west', [west]));
    expect(session.route?.direction, CorridorDirection.towardStart);
    session.cancel();
    fix(3, 1500);
    expect(session.state, NavigationState.cancelled);
    expect(session.destination, isNull);
    expect(session.route, isNull);
  });

  test('searchable unverified destination has no route even with a reliable position', () {
    session.select(room('unverified', []));
    fix(6, 500);
    expect(session.state, NavigationState.destinationSelected);
    expect(session.route, isNull);
  });

  test('small position changes keep the cached route while remaining distance uses the accepted fix', () {
    session.select(room('end', [access(18)]));
    fix(6, 500);
    final cached = session.route;
    fix(6.02, 600);
    expect(session.route, same(cached));
    expect(session.remainingMetres, closeTo(11.98, 1e-8));
    fix(6.15, 700);
    expect(session.route, isNot(same(cached)));
  });

  test('warns after sustained walking away and clears on return or stationary evidence', () {
    session.select(room('destination', [access(10)]));
    fix(6, 500, walking: true);
    fix(5.5, 900, walking: true);
    expect(session.movingAway, isFalse);
    fix(5, 1250, walking: true);
    expect(session.movingAway, isTrue);
    expect(session.movementDirection, CorridorDirection.towardStart);
    fix(5.6, 1600, walking: true);
    expect(session.movingAway, isFalse);
    fix(4.5, 2000);
    fix(4, 2400);
    expect(session.movementDirection, CorridorDirection.none);
    expect(session.movingAway, isFalse);
  });

  test('nearby side instructions depend on the observed walking direction', () {
    session.select(room('threshold', [access(10, side: 1)]));
    fix(7, 500, walking: true);
    fix(7.8, 900, walking: true);
    expect(session.side, isNull);
    fix(8.6, 1250, walking: true);
    expect(session.side, EntranceSide.left);
    fix(8.7, 1600);
    expect(session.side, isNull);
    fix(13, 2100, walking: true, reanchored: true);
    fix(12, 2500, walking: true);
    fix(11, 2900, walking: true);
    expect(session.side, EntranceSide.right);
  });

  test(
    'recovery and crossing the target do not count as sustained walking away',
    () {
      session.select(room('threshold', [access(10)]));
      fix(7, 500, walking: true);
      fix(8, 900, walking: true);
      fix(9, 1300, walking: true);
      fix(10.8, 1650, walking: true);
      expect(session.movingAway, isFalse);
      fix(14, 2050, walking: true, reanchored: true);
      expect(session.movingAway, isFalse);
    },
  );

  test('continues on trusted fusion through BLE loss and pauses when confidence falls', () {
    session.select(room('destination', [access(10)]));
    fix(7.5, 500, radioMs: 500);
    fix(8.6, 2000, walking: true);
    expect(session.state, NavigationState.approaching);
    expect(session.remainingMetres, closeTo(1.4, 1e-8));
    fix(9.7, 4000, walking: true);
    expect(
      session.arrivalValidation,
      ArrivalValidation.waitingForFreshEvidence,
    );
    final beforeLoss = session.route;
    fix(9.7, 4500, confidence: 0.25, uncertainty: 2.1, held: true);
    expect(session.state, NavigationState.positionUncertain);
    expect(session.lastReliableMetres, 9.7);
    expect(session.route, same(beforeLoss));
    expect(session.remainingMetres, closeTo(.3, 1e-9));
    expect(session.destination?.config.id, 'destination');
    fix(9.6, 5000, radioMs: 5000);
    expect(session.state, NavigationState.approaching);
    expect(session.arrivalValidation, ArrivalValidation.confirmingProximity);
  });

  test('arrives at the corridor access after independent support and latches the announcement', () {
    session.select(room('destination', [access(10, door: (x: 10, y: 1))]));
    fix(9.5, 1000, radioMs: 1000);
    expect(session.arrivalValidation, ArrivalValidation.confirmingProximity);
    expect(session.remainingMetres, 1.5);
    fix(9.5, 1600, radioMs: 1000);
    fix(9.5, 2200, radioMs: 1600);
    expect(session.state, NavigationState.approaching);
    fix(9.5, 2300, radioMs: 2200);
    expect(session.state, NavigationState.arrived);
    expect(session.arrivalValidation, ArrivalValidation.confirmed);
    expect(session.route, isNull);
    fix(11.2, 3000, held: true);
    expect(session.state, NavigationState.arrived);
    session.select(room('changed', [access(5)]));
    expect(session.state, NavigationState.positionUncertain);
  });

  test(
    'rejects insufficient confidence, stale rounds and interrupted proximity',
    () {
      session.select(room('destination', [access(10)]));
      fix(9.7, 1000, radioMs: 1000, confidence: 0.36, uncertainty: 1.7);
      expect(session.arrivalValidation, ArrivalValidation.unreliablePosition);
      fix(9.7, 4000, radioMs: 1000);
      expect(
        session.arrivalValidation,
        ArrivalValidation.waitingForFreshEvidence,
      );
      fix(9.7, 4500, radioMs: 4500);
      fix(9.2, 5100, radioMs: 5100);
      expect(session.arrivalValidation, ArrivalValidation.outsideRadius);
      fix(9.7, 5700, radioMs: 5700);
      fix(9.7, 6300, radioMs: 6300);
      expect(session.state, NavigationState.approaching);
    },
  );

  test('draws an estimated route both ways and keeps it through loss until BLE-only arrival', () {
    session.select(room('room', [access(10)]));
    expect(session.state, NavigationState.waitingForPosition);
    expect(session.route, isNull);
    fix(8, 100, confidence: .3, uncertainty: 2.0);
    expect(session.route?.direction, CorridorDirection.towardEnd);
    expect(session.remainingMetres, 2);
    expect(session.state, NavigationState.positionUncertain);
    fix(11, 700, radioMs: 700, confidence: .45, uncertainty: 1.1);
    expect(session.route?.direction, CorridorDirection.towardStart);
    final route = session.route;
    fix(null, 1300);
    expect(session.route, same(route));
    expect(session.remainingMetres, 1);
    for (final t in [1900, 2500, 3100]) {
      fix(10.2, t, radioMs: t, confidence: .45, uncertainty: 1.1);
    }
    expect(session.state, NavigationState.arrived);
  });
}
