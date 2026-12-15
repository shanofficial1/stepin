import '../../domain/path_segment.dart';
import 'destination_service.dart';
import 'route_calculation_service.dart';

enum NavigationState {
  idle,
  destinationSelected,
  waitingForPosition,
  navigating,
  positionUncertain,
  approaching,
  arrived,
  cancelled,
}

enum ArrivalValidation {
  outsideRadius,
  unreliablePosition,
  waitingForFreshEvidence,
  confirmingProximity,
  confirmed,
}

enum EntranceSide { left, right }

typedef NavigationFix = ({
  double? metres,
  double confidence,
  double? uncertaintyMetres,
  bool held,
  bool walking,
  bool reanchored,
  int nowNanos,
  int? positionNanos,
  int? radioNanos,
});

const NavigationFix noNavigationFix = (
  metres: null,
  confidence: 0,
  uncertaintyMetres: null,
  held: false,
  walking: false,
  reanchored: false,
  nowNanos: 0,
  positionNanos: null,
  radioNanos: null,
);

final class NavigationSettings {
  const NavigationSettings({
    this.arrivalRadiusMetres = 0.5,
    this.approachRadiusMetres = 2,
    this.minimumConfidence = 0.35,
    this.maximumUncertaintyMetres = 1.8,
    this.arrivalConfidence = 0.40,
    this.arrivalUncertaintyMetres = 1.5,
    this.arrivalRounds = 3,
    this.arrivalDwellNanos = 1200000000,
    this.maximumRadioAgeNanos = 2500000000,
    this.routeUpdateMetres = 0.05,
    this.directionConfidence = 0.45,
    this.directionChangeMetres = 0.18,
    this.directionTravelMetres = 0.8,
    this.directionMinimumNanos = 500000000,
    this.directionMaximumGapNanos = 2000000000,
  }) : assert(arrivalRadiusMetres > 0),
       assert(approachRadiusMetres >= arrivalRadiusMetres),
       assert(arrivalRounds >= 2),
       assert(arrivalDwellNanos > 0);

  final double arrivalRadiusMetres,
      approachRadiusMetres,
      minimumConfidence,
      maximumUncertaintyMetres;
  final double arrivalConfidence, arrivalUncertaintyMetres, routeUpdateMetres;
  final double directionConfidence,
      directionChangeMetres,
      directionTravelMetres;
  final int arrivalRounds,
      arrivalDwellNanos,
      maximumRadioAgeNanos,
      directionMinimumNanos,
      directionMaximumGapNanos;
}

typedef NavigationGuidance = ({
  NavigationState state,
  CorridorDirection direction,
  int? remainingDecimetres,
  bool movingAway,
  EntranceSide? side,
});

/// Event-driven guidance. Inputs are accepted fused observations on the
/// monotonic clock. This service has no channel back to positioning.
final class NavigationService {
  NavigationService(
    this.path, {
    this.settings = const NavigationSettings(),
    this.calculator = const CorridorRouteCalculationService(),
  });

  final PathSegment? path;
  final NavigationSettings settings;
  final RouteCalculationService calculator;

  NavigationDestination? destination;
  DestinationAccess? _chosenAccess;
  DestinationAccess? get access =>
      _chosenAccess ?? destination?.accesses.firstOrNull;
  NavigationRoute? route;
  NavigationFix fix = noNavigationFix;
  double? lastReliableMetres;
  int? lastReliableNanos;
  bool positionReliable = false;
  double? remainingMetres;
  int? routeCalculationMicros;
  final _routeTiming = Stopwatch();
  NavigationState state = NavigationState.idle;
  ArrivalValidation arrivalValidation = ArrivalValidation.outsideRadius;
  double? _motionAnchor;
  int? _motionAnchorNanos, _motionStartNanos, _motionTipNanos;
  var _motionSign = 0;
  var _motionVotes = 0;
  var _motionDistance = 0.0;
  var _awayVotes = 0;
  var _awayDistance = 0.0;
  int? _awayStartNanos;
  var _arrivalCount = 0;
  int? _arrivalStart, _latestArrivalRound;

  CorridorDirection direction = CorridorDirection.none;
  CorridorDirection get movementDirection => _motionIsQualified
      ? directionOf(_motionSign.toDouble())
      : CorridorDirection.none;
  bool movingAway = false;
  EntranceSide? side;

  NavigationGuidance get guidance => (
    state: state,
    direction: direction,
    remainingDecimetres: remainingMetres == null
        ? null
        : (remainingMetres! * 10).round(),
    movingAway: movingAway,
    side: side,
  );

  void select(NavigationDestination value) {
    _reset();
    destination = value;
    state = NavigationState.destinationSelected;
    update(fix);
  }

  void cancel() {
    _reset();
    destination = null;
    state = NavigationState.cancelled;
  }

  void _reset() {
    _chosenAccess = null;
    route = null;
    routeCalculationMicros = null;
    remainingMetres = null;
    direction = CorridorDirection.none;
    _latestArrivalRound = null;
    _resetArrival(ArrivalValidation.outsideRadius);
    _resetMotion();
  }

  void update(NavigationFix observation) {
    if (observation.nowNanos < fix.nowNanos) return;
    fix = observation;
    final selected = destination;
    final corridor = path;
    final metres = fix.metres;
    final currentPosition =
        corridor != null &&
        metres != null &&
        validPathDistance(corridor, metres);
    positionReliable =
        currentPosition &&
        !fix.held &&
        _quality(settings.minimumConfidence, settings.maximumUncertaintyMetres);
    if (positionReliable) {
      lastReliableMetres = metres;
      lastReliableNanos = fix.positionNanos ?? fix.nowNanos;
    }
    if (selected == null || state == NavigationState.arrived) return;
    if (selected.availability != DestinationAvailability.available ||
        corridor == null) {
      return;
    }
    if (!currentPosition || (fix.held && route != null)) {
      _resetMotion();
      _resetArrival(ArrivalValidation.unreliablePosition);
      state = route == null && lastReliableMetres == null && !currentPosition
          ? NavigationState.waitingForPosition
          : NavigationState.positionUncertain;
      return;
    }
    final access = _chosenAccess ??= selected.nearestAccess(metres);
    if (access == null) return;
    final delta = access.metres - metres;
    final longitudinal = delta.abs();
    final previousDirection = direction;
    direction = directionOf(delta);
    if (route == null ||
        (route!.originMetres - metres).abs() >= settings.routeUpdateMetres ||
        previousDirection != direction) {
      _routeTiming
        ..reset()
        ..start();
      route = calculator.calculate(corridor, metres, access);
      _routeTiming.stop();
      routeCalculationMicros = _routeTiming.elapsedMicroseconds;
    }
    if (route == null) {
      remainingMetres = null;
      state = NavigationState.destinationSelected;
      return;
    }
    remainingMetres = longitudinal + route!.transverseMetres;
    if (!positionReliable) {
      _resetMotion();
      _resetArrival(ArrivalValidation.unreliablePosition);
      state = NavigationState.positionUncertain;
      return;
    }
    _trackMovement(metres, access.metres);
    final measuredDirection = movementDirection;
    movingAway =
        measuredDirection != CorridorDirection.none &&
        measuredDirection != direction &&
        _awayVotes >= 2 &&
        _awayDistance >= settings.directionTravelMetres &&
        _motionTipNanos! - _awayStartNanos! >= settings.directionMinimumNanos;
    state = longitudinal <= settings.approachRadiusMetres
        ? NavigationState.approaching
        : NavigationState.navigating;
    side =
        state == NavigationState.approaching &&
            !movingAway &&
            measuredDirection != CorridorDirection.none &&
            access.side != 0
        ? (access.side * _motionSign > 0
              ? EntranceSide.left
              : EntranceSide.right)
        : null;
    _validateArrival(longitudinal);
  }

  bool _quality(double confidence, double uncertainty) {
    final value = fix.uncertaintyMetres;
    return fix.confidence.isFinite &&
        fix.confidence >= confidence &&
        fix.confidence <= 1 &&
        value != null &&
        value.isFinite &&
        value >= 0 &&
        value <= uncertainty;
  }

  void _validateArrival(double longitudinal) {
    if (longitudinal > settings.arrivalRadiusMetres) {
      _resetArrival(ArrivalValidation.outsideRadius);
      return;
    }
    if (!_quality(
      settings.arrivalConfidence,
      settings.arrivalUncertaintyMetres,
    )) {
      _resetArrival(ArrivalValidation.unreliablePosition);
      return;
    }
    final radio = fix.radioNanos;
    if (radio == null ||
        radio > fix.nowNanos ||
        fix.nowNanos - radio > settings.maximumRadioAgeNanos) {
      _resetArrival(ArrivalValidation.waitingForFreshEvidence);
      return;
    }
    if (radio <= (_latestArrivalRound ?? -1)) return;
    if (fix.reanchored ||
        radio - (_latestArrivalRound ?? radio) >
            settings.maximumRadioAgeNanos) {
      _resetArrival(ArrivalValidation.waitingForFreshEvidence);
    }
    _latestArrivalRound = radio;
    _arrivalStart ??= radio;
    _arrivalCount++;
    arrivalValidation = ArrivalValidation.confirmingProximity;
    if (_arrivalCount >= settings.arrivalRounds &&
        radio - _arrivalStart! >= settings.arrivalDwellNanos) {
      state = NavigationState.arrived;
      arrivalValidation = ArrivalValidation.confirmed;
      remainingMetres = null;
      route = null;
      movingAway = false;
    }
  }

  void _resetArrival(ArrivalValidation reason) {
    _arrivalCount = 0;
    _arrivalStart = null;
    arrivalValidation = reason;
  }

  bool get _motionIsQualified =>
      _motionVotes >= 2 &&
      _motionDistance >= settings.directionTravelMetres &&
      _motionTipNanos! - _motionStartNanos! >= settings.directionMinimumNanos &&
      fix.nowNanos - _motionTipNanos! <= settings.directionMaximumGapNanos;

  void _trackMovement(double metres, double target) {
    final stamp = fix.positionNanos;
    if (!fix.walking ||
        fix.reanchored ||
        fix.confidence < settings.directionConfidence ||
        stamp == null ||
        stamp > fix.nowNanos) {
      _resetMotion(metres, stamp);
      return;
    }
    final anchor = _motionAnchor;
    final time = _motionAnchorNanos;
    if (anchor == null ||
        time == null ||
        stamp - time > settings.directionMaximumGapNanos) {
      _resetMotion(metres, stamp);
      return;
    }
    if (stamp <= time) return;
    final delta = metres - anchor;
    final threshold =
        settings.directionChangeMetres + 0.25 * fix.uncertaintyMetres!;
    if (delta.abs() < threshold) return;
    final sign = delta.sign.toInt();
    if (sign != _motionSign) {
      _motionSign = sign;
      _motionVotes = 0;
      _motionDistance = 0;
      _motionStartNanos = time;
    }
    _motionVotes++;
    _motionDistance += delta.abs();
    final before = anchor - target;
    final after = metres - target;
    if (before * after >= 0 && after.abs() > before.abs()) {
      _awayStartNanos ??= time;
      _awayVotes++;
      _awayDistance += after.abs() - before.abs();
    } else {
      _awayStartNanos = null;
      _awayVotes = 0;
      _awayDistance = 0;
    }
    _motionTipNanos = stamp;
    _motionAnchor = metres;
    _motionAnchorNanos = stamp;
  }

  void _resetMotion([double? metres, int? stamp]) {
    _motionAnchor = metres;
    _motionAnchorNanos = stamp;
    _motionStartNanos = _motionTipNanos = null;
    _motionVotes = _motionSign = 0;
    _motionDistance = 0;
    _awayStartNanos = null;
    _awayVotes = 0;
    _awayDistance = 0;
    movingAway = false;
    side = null;
  }
}
