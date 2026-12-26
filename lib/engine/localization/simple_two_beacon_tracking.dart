import 'dart:math' as math;

import '../rssi/log_distance_ranging.dart';
import 'nearest_two_beacon_estimator.dart';

enum SimpleTrackingMethod {
  twoBeacon('Two-Beacon'),
  singleBeacon('Single-Beacon Fallback'),
  hold('Position Hold');

  const SimpleTrackingMethod(this.label);
  final String label;
}

typedef SimpleCorridorEdge = ({
  String startId,
  String endId,
  double startMetres,
  double endMetres,
});

typedef SimplePositionTarget = ({
  double metres,
  double uncertaintyMetres,
  double confidence,
  int timestampMicros,
  bool supportsArrival,
});

typedef SingleBeaconRange = ({
  String id,
  BeaconDistance reading,
  BeaconCorridorAnchor anchor,
});

typedef SimpleTrackingDiagnostics = ({
  SimpleTrackingMethod method,
  int availableBeacons,
  SimpleCorridorEdge? edge,
  String? remainingBeaconId,
  double? remainingRangeMetres,
  double? targetMetres,
  double? displayedMetres,
  double appliedIncrementMetres,
  double confidence,
  String reason,
});

/// One newest target and one displayed position. An edge is established only
/// by a pair. A single range can refine a position on that edge.
final class SimpleTwoBeaconTracking {
  static const interval = Duration(milliseconds: 500);
  static const maximumStepMetres = .50;

  double? metres;
  SimplePositionTarget? target;
  SimpleCorridorEdge? edge;
  NearestTwoFix? pair;
  SingleBeaconRange? remainingBeacon;
  var method = SimpleTrackingMethod.hold;
  var availableBeacons = 0;
  var appliedIncrementMetres = 0.0;
  var reason = 'Waiting for a fresh beacon pair';
  bool _hasSideEvidence = false;

  SimpleTrackingDiagnostics get diagnostics => (
    method: method,
    availableBeacons: availableBeacons,
    edge: edge,
    remainingBeaconId: remainingBeacon?.id,
    remainingRangeMetres: remainingBeacon?.reading.estimate.metres,
    targetMetres: target?.metres,
    displayedMetres: metres,
    appliedIncrementMetres: appliedIncrementMetres,
    confidence: target?.confidence ?? 0.0,
    reason: reason,
  );

  void update({
    required int availableBeacons,
    NearestTwoFix? pair,
    SingleBeaconRange? single,
    bool allowInitialFix = true,
  }) {
    this.availableBeacons = availableBeacons;
    this.pair = pair;
    remainingBeacon = single;
    if (pair != null) {
      edge = (
        startId: pair.startBeaconId,
        endId: pair.endBeaconId,
        startMetres: pair.startMetres,
        endMetres: pair.endMetres,
      );
      if (allowInitialFix) metres ??= pair.metres;
      _hasSideEvidence = metres != null;
      method = SimpleTrackingMethod.twoBeacon;
      reason = 'Fresh beacon pair';
      target = (
        metres: pair.metres,
        uncertaintyMetres: math.sqrt(pair.variance),
        confidence: pair.confidence,
        timestampMicros: pair.contributors.values.reduce(math.min),
        supportsArrival: true,
      );
      return;
    }
    if (single != null && availableBeacons == 1) {
      _followSingle(single);
      return;
    }
    if (availableBeacons == 0) _hasSideEvidence = false;
    _hold(
      availableBeacons == 0
          ? 'No fresh usable ranges'
          : 'No usable corridor pair',
    );
  }

  void _followSingle(SingleBeaconRange single) {
    final activeEdge = edge;
    final previous = metres;
    if (activeEdge == null || previous == null) {
      _hold('A beacon pair must establish the edge and position');
      return;
    }
    final start = activeEdge.startMetres;
    final end = activeEdge.endMetres;
    final anchor = single.anchor.along;
    final distance = single.reading.estimate.metres;
    if (!distance.isFinite ||
        distance <= 0 ||
        distance > single.anchor.maximumUsableDistance) {
      _hold('Remaining range is invalid');
      return;
    }
    final uncertainty = math.max(.60, distance * single.anchor.relativeNoise);
    if (!uncertainty.isFinite) {
      _hold('Remaining beacon has invalid range uncertainty');
      return;
    }
    final towardStart = anchor - distance;
    final towardEnd = anchor + distance;
    final lowerFits = towardStart >= start && towardStart <= end;
    final upperFits = towardEnd >= start && towardEnd <= end;
    var historyResolved = false;
    final double candidate;
    if (anchor <= start || anchor >= end) {
      candidate = anchor <= start ? towardEnd : towardStart;
      if ((anchor < start && candidate < start) ||
          (anchor > end && candidate > end)) {
        _hold('Remaining range does not reach the last edge');
        return;
      }
    } else if (lowerFits && upperFits) {
      final lowerGap = (previous - towardStart).abs();
      final upperGap = (previous - towardEnd).abs();
      if (!_hasSideEvidence ||
          previous < start ||
          previous > end ||
          (lowerGap - upperGap).abs() < uncertainty) {
        _hold('Two possible positions on the edge; previous side is unclear');
        return;
      }
      candidate = lowerGap < upperGap ? towardStart : towardEnd;
      historyResolved = true;
    } else if (lowerFits || upperFits) {
      candidate = lowerFits ? towardStart : towardEnd;
    } else {
      _hold('Neither range projection fits the last edge');
      return;
    }

    final bounded = candidate.clamp(start, end);
    final clamped = bounded != candidate;
    final extrapolated = single.reading.estimate.outsideCalibrationRange;
    final alternate = candidate == towardStart ? towardEnd : towardStart;
    final alternateGap = (alternate - alternate.clamp(start, end)).abs();
    method = SimpleTrackingMethod.singleBeacon;
    reason = clamped
        ? 'Range limited to the edge boundary'
        : historyResolved
        ? 'Previous position resolves the two projections'
        : 'Only one direction fits the last edge';
    target = (
      metres: bounded,
      uncertaintyMetres: uncertainty,
      confidence:
          (historyResolved || clamped ? .65 : .90) *
          (extrapolated ? .80 : 1.0) /
          (1 + uncertainty),
      timestampMicros: single.reading.timestampMicros,
      supportsArrival:
          !historyResolved &&
          !clamped &&
          !extrapolated &&
          alternateGap > uncertainty,
    );
    _hasSideEvidence = true;
  }

  void _hold(String why) {
    method = SimpleTrackingMethod.hold;
    reason = why;
    target = null;
    appliedIncrementMetres = 0;
  }

  void resetEdge() {
    edge = null;
    update(availableBeacons: 0);
  }

  void advance() {
    appliedIncrementMetres = 0;
    final next = target?.metres;
    final current = metres;
    if (next == null || current == null) return;
    final delta = next - current;
    final updated = delta.abs() <= maximumStepMetres
        ? next
        : current + delta.sign * maximumStepMetres;
    appliedIncrementMetres = updated - current;
    metres = updated;
  }
}
