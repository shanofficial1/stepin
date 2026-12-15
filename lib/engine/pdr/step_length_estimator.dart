import 'dart:math' as math;

import '../motion/step_detector.dart';

final class StepLengthSettings {
  const StepLengthSettings({
    this.initialCoefficient = 0.41,
    this.minimumMeters = 0.24,
    this.maximumMeters = 1.20,
    this.adaptationRate = 0.15,
    this.minimumCalibrationSteps = 4,
    this.minimumCoefficient = 0.20,
    this.maximumCoefficient = 0.85,
    this.minimumReferenceRatio = 0.70,
    this.maximumReferenceRatio = 1.40,
    this.fixedMeters,
  });

  final double initialCoefficient;
  final double minimumMeters;
  final double maximumMeters;
  final double adaptationRate;
  final int minimumCalibrationSteps;
  final double minimumCoefficient;
  final double maximumCoefficient;
  final double minimumReferenceRatio;
  final double maximumReferenceRatio;
  final double? fixedMeters;
}

typedef StepLength = ({double meters, double weinbergFactor, bool limited});

/// One coefficient per tracking session. The caller validates the reference
/// displacement and supplies only disjoint, straight, well-observed motion.
final class StepLengthEstimator {
  StepLengthEstimator({this.settings = const StepLengthSettings()})
    : _coefficient = settings.initialCoefficient {
    if ([
          settings.minimumMeters,
          settings.maximumMeters,
          settings.initialCoefficient,
          settings.minimumCoefficient,
          settings.maximumCoefficient,
          settings.minimumReferenceRatio,
          settings.maximumReferenceRatio,
        ].any((value) => !value.isFinite || value <= 0) ||
        settings.maximumMeters < settings.minimumMeters ||
        !settings.adaptationRate.isFinite ||
        settings.adaptationRate < 0 ||
        settings.adaptationRate > 1 ||
        settings.minimumCalibrationSteps < 2 ||
        settings.minimumCoefficient > _coefficient ||
        settings.maximumCoefficient < _coefficient ||
        settings.minimumReferenceRatio > 1 ||
        settings.maximumReferenceRatio < 1) {
      throw ArgumentError('Invalid step length settings');
    }
  }

  final StepLengthSettings settings;
  double _coefficient;
  double get coefficient => _coefficient;

  StepLength? estimate(StepDecision step) {
    final amplitude = step.amplitude;
    if (step.outcome != StepOutcome.accepted ||
        !amplitude.isFinite ||
        amplitude <= 0) {
      return null;
    }
    final factor = math.sqrt(math.sqrt(amplitude));
    final meters = settings.fixedMeters ?? _coefficient * factor;
    final bounded = meters.clamp(
      settings.minimumMeters,
      settings.maximumMeters,
    );
    return (
      meters: bounded,
      weinbergFactor: factor,
      limited: bounded != meters,
    );
  }

  bool adaptFromReliableDisplacement({
    required int stepCount,
    required double sumWeinbergFactors,
    required double displacementMeters,
  }) {
    if (settings.fixedMeters != null ||
        settings.adaptationRate == 0 ||
        stepCount < settings.minimumCalibrationSteps ||
        !sumWeinbergFactors.isFinite ||
        sumWeinbergFactors <= 0 ||
        !displacementMeters.isFinite ||
        displacementMeters <= 0) {
      return false;
    }
    final measured = displacementMeters / sumWeinbergFactors;
    final ratio = measured / _coefficient;
    if (ratio < settings.minimumReferenceRatio ||
        ratio > settings.maximumReferenceRatio) {
      return false;
    }
    final target = measured.clamp(
      settings.minimumCoefficient,
      settings.maximumCoefficient,
    );
    _coefficient += settings.adaptationRate * (target - _coefficient);
    return true;
  }

  void reset() => _coefficient = settings.initialCoefficient;
}
