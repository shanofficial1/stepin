import 'dart:math' as math;

enum MovementDirection {
  towardStart,
  towardEnd,
  noAlongCorridorMovement,
  unknown,
}

enum DirectionReason {
  waitingForFix,
  waitingForStep,
  waitingForBracket,
  unreliableBle,
  competingHypotheses,
  inconsistentBle,
  alongCorridorDisplacement,
  noAlongDisplacement,
}

typedef DirectionDecision = ({
  MovementDirection direction,
  double confidence,
  DirectionReason reason,
});

final class DirectionSettings {
  const DirectionSettings({
    this.bleDisplacementScaleMeters = 0.26,
    this.minimumScoreMargin = 0.75,
    this.maximumResidualScore = 2.0,
    this.stationaryBandMeters = 0.20,
    this.minimumStationarySteps = 2,
    this.lowHorizontalRms = 0.22,
    this.highGyroscopeEnergy = 6.25,
    this.motionPenaltyScale = 0.35,
  });

  final double bleDisplacementScaleMeters;
  final double minimumScoreMargin;
  final double maximumResidualScore;
  final double stationaryBandMeters;
  final int minimumStationarySteps;
  final double lowHorizontalRms;
  final double highGyroscopeEnergy;
  final double motionPenaltyScale;
}

/// BLE provides the sign. Orientation-corrected motion and angular energy
/// determine how distinctly the radio must separate the three alternatives.
final class MovementDirectionEstimator {
  const MovementDirectionEstimator({this.settings = const DirectionSettings()});

  final DirectionSettings settings;

  static DirectionDecision unknown(DirectionReason reason) =>
      (direction: MovementDirection.unknown, confidence: 0, reason: reason);

  DirectionDecision estimate({
    required double pathLengthMeters,
    required double beforeMeters,
    required double afterMeters,
    required double walkingMeters,
    required int stepCount,
    required double meanStepConfidence,
    required double? horizontalRms,
    required double? gyroscopeEnergy,
  }) {
    if (!pathLengthMeters.isFinite ||
        pathLengthMeters <= 0 ||
        !beforeMeters.isFinite ||
        beforeMeters < 0 ||
        beforeMeters > pathLengthMeters ||
        !afterMeters.isFinite ||
        afterMeters < 0 ||
        afterMeters > pathLengthMeters ||
        !walkingMeters.isFinite ||
        walkingMeters <= 0 ||
        stepCount < 1 ||
        !meanStepConfidence.isFinite) {
      return unknown(DirectionReason.inconsistentBle);
    }
    final littleHorizontalMotion =
        horizontalRms == null || !horizontalRms.isFinite
        ? 0.5
        : (1 - horizontalRms / settings.lowHorizontalRms).clamp(0.0, 1.0);
    final rotation = gyroscopeEnergy == null || !gyroscopeEnergy.isFinite
        ? 0.5
        : (gyroscopeEnergy / settings.highGyroscopeEnergy).clamp(0.0, 1.0);
    final scale =
        settings.bleDisplacementScaleMeters *
        (1 +
            settings.motionPenaltyScale *
                (littleHorizontalMotion +
                    rotation +
                    (1 - meanStepConfidence.clamp(0.0, 1.0))));
    final towardStart = (beforeMeters - walkingMeters).clamp(
      0.0,
      pathLengthMeters,
    );
    final towardEnd = (beforeMeters + walkingMeters).clamp(
      0.0,
      pathLengthMeters,
    );
    final startResidual = (afterMeters - towardStart).abs();
    final endResidual = (afterMeters - towardEnd).abs();
    final stillResidual = (afterMeters - beforeMeters).abs();
    final best = math.min(stillResidual, math.min(startResidual, endResidual));
    if (best / scale > settings.maximumResidualScore) {
      return unknown(DirectionReason.inconsistentBle);
    }

    final winner = best == stillResidual
        ? MovementDirection.noAlongCorridorMovement
        : best == startResidual
        ? MovementDirection.towardStart
        : MovementDirection.towardEnd;
    final runnerUp = switch (winner) {
      MovementDirection.towardStart => math.min(stillResidual, endResidual),
      MovementDirection.towardEnd => math.min(stillResidual, startResidual),
      _ => math.min(startResidual, endResidual),
    };
    final margin = (runnerUp - best) / scale;
    final still = winner == MovementDirection.noAlongCorridorMovement;
    if (margin < settings.minimumScoreMargin ||
        (still &&
            (stepCount < settings.minimumStationarySteps ||
                stillResidual > settings.stationaryBandMeters)) ||
        (!still && stillResidual <= settings.stationaryBandMeters)) {
      return unknown(DirectionReason.competingHypotheses);
    }
    return (
      direction: winner,
      confidence: margin / (1 + margin),
      reason: still
          ? DirectionReason.noAlongDisplacement
          : DirectionReason.alongCorridorDisplacement,
    );
  }
}
