import 'dart:math' as math;

import 'corridor_localizer.dart';

typedef CorridorFix = ({double positionMeters, int timestampMicros});

enum CorridorFixDecision { evidenceHeld, accepted, jumpPending, jumpConfirmed }

final class CorridorTrackingState {
  const CorridorTrackingState({
    required this.estimate,
    required this.decision,
    this.fix,
    this.confirmations = 0,
  });

  final CorridorEstimate estimate;
  final CorridorFixDecision decision;
  final CorridorFix? fix;
  final int confirmations;

  bool get isHeld =>
      fix != null &&
      (decision == CorridorFixDecision.evidenceHeld ||
          decision == CorridorFixDecision.jumpPending);
}

/// Retains the latest reliable fix and requires nonoverlapping sample rounds.
final class CorridorFixGate {
  CorridorFixGate({
    this.jumpMeters = 3,
    this.confirmationRadiusMeters = 1,
    this.requiredConfirmations = 3,
  }) {
    if (!jumpMeters.isFinite || jumpMeters <= 0) {
      throw ArgumentError.value(jumpMeters, 'jumpMeters');
    }
    if (!confirmationRadiusMeters.isFinite || confirmationRadiusMeters <= 0) {
      throw ArgumentError.value(
        confirmationRadiusMeters,
        'confirmationRadiusMeters',
      );
    }
    if (requiredConfirmations < 2) {
      throw ArgumentError.value(requiredConfirmations, 'requiredConfirmations');
    }
  }

  final double jumpMeters;
  final double confirmationRadiusMeters;
  final int requiredConfirmations;
  CorridorFix? _fix;
  double? _pendingMeters;
  int _lastRoundMicros = 0;
  int _confirmations = 0;

  void reset() {
    _fix = null;
    _lastRoundMicros = 0;
    _clearPending();
  }

  CorridorTrackingState update(
    CorridorEstimate estimate, {
    required int nowMicros,
    required Duration freshnessWindow,
    bool acceptImmediately = false,
  }) {
    final position = estimate.positionMeters;
    if (estimate.status != CorridorEstimateStatus.reliable ||
        position == null ||
        !position.isFinite ||
        estimate.contributors.isEmpty) {
      _clearPending();
      return CorridorTrackingState(
        estimate: estimate,
        decision: CorridorFixDecision.evidenceHeld,
        fix: _fix,
      );
    }

    var oldest = nowMicros;
    var newest = 0;
    for (final timestamp in estimate.contributors.values) {
      oldest = math.min(oldest, timestamp);
      newest = math.max(newest, timestamp);
    }
    final previous = _fix;
    if (acceptImmediately ||
        previous == null ||
        (position - previous.positionMeters).abs() <= jumpMeters) {
      return _accept(estimate, position, newest, CorridorFixDecision.accepted);
    }

    final pending = _pendingMeters;
    if (pending == null ||
        (position - pending).abs() > confirmationRadiusMeters ||
        nowMicros - _lastRoundMicros >= freshnessWindow.inMicroseconds) {
      _pendingMeters = position;
      _lastRoundMicros = newest;
      _confirmations = 1;
    } else if (oldest > _lastRoundMicros) {
      _lastRoundMicros = newest;
      _confirmations++;
    }
    if (_confirmations >= requiredConfirmations) {
      return _accept(
        estimate,
        position,
        newest,
        CorridorFixDecision.jumpConfirmed,
      );
    }
    return CorridorTrackingState(
      estimate: estimate,
      decision: CorridorFixDecision.jumpPending,
      fix: previous,
      confirmations: _confirmations,
    );
  }

  CorridorTrackingState _accept(
    CorridorEstimate estimate,
    double position,
    int timestampMicros,
    CorridorFixDecision decision,
  ) {
    // Expiring one contributor must not make the published fix time go back.
    _fix = (
      positionMeters: position,
      timestampMicros: math.max(timestampMicros, _fix?.timestampMicros ?? 0),
    );
    _clearPending();
    return CorridorTrackingState(
      estimate: estimate,
      decision: decision,
      fix: _fix,
    );
  }

  void _clearPending() {
    _pendingMeters = null;
    _confirmations = 0;
  }
}
