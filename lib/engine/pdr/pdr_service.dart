import 'dart:collection';
import 'dart:math' as math;

import '../../domain/path_segment.dart';
import '../motion/step_detector.dart';
import 'movement_direction_estimator.dart';
import 'step_length_estimator.dart';

final class PdrSettings {
  const PdrSettings({
    this.minimumBleContributors = 2,
    this.maximumRadioResidualSigma = 2.7,
    this.maximumRoundSpanNanos = 700000000,
    this.fixFreshnessNanos = 2500000000,
    this.referenceGapNanos = 1000000000,
    this.maximumPendingNanos = 4500000000,
    this.initialUncertaintyMeters = 0.6,
    this.stepUncertaintyFraction = 0.25,
    this.radioGapVariancePerSecond = 0.10,
    this.calibrationConfidence = 0.78,
    this.calibrationDirectionConfidence = 0.58,
    this.calibrationGyroscopeEnergy = 2.25,
    this.calibrationHorizontalRms = 0.16,
    this.calibrationEndpointMarginMeters = 0.30,
    this.calibrationGapMeters = 0.25,
  });

  final int minimumBleContributors;
  final double maximumRadioResidualSigma;
  final int maximumRoundSpanNanos;
  final int fixFreshnessNanos;
  final int referenceGapNanos;
  final int maximumPendingNanos;
  final double initialUncertaintyMeters;
  final double stepUncertaintyFraction;
  final double radioGapVariancePerSecond;
  final double calibrationConfidence;
  final double calibrationDirectionConfidence;
  final double calibrationGyroscopeEnergy;
  final double calibrationHorizontalRms;
  final double calibrationEndpointMarginMeters;
  final double calibrationGapMeters;
}

/// Each round exposes both ends of its contributor time span so a new estimate
/// built from mostly old packets cannot masquerade as independent evidence.
typedef PdrBleFix = ({
  double positionMeters,
  int oldestNanos,
  int newestNanos,
  int contributors,
  double residualSigma,
});

typedef _PendingStep = ({
  StepDecision event,
  StepLength length,
  int startNanos,
});

/// A step-only diagnostic predictor. The first usable fix establishes its
/// origin. Later BLE rounds resolve signed step batches without reanchoring it.
final class PdrService {
  PdrService(
    this.path, {
    StepLengthEstimator? lengthEstimator,
    MovementDirectionEstimator? directionEstimator,
    this.settings = const PdrSettings(),
  }) : lengthEstimator = lengthEstimator ?? StepLengthEstimator(),
       directionEstimator =
           directionEstimator ?? const MovementDirectionEstimator(),
       _pathLength = path.lengthMeters;

  final PathSegment path;
  final StepLengthEstimator lengthEstimator;
  final MovementDirectionEstimator directionEstimator;
  final PdrSettings settings;
  final double _pathLength;
  final _fixes = ListQueue<PdrBleFix>();
  final _pending = ListQueue<_PendingStep>();
  static const _fixLimit = 32;
  static const _stepLimit = 24;

  int? _start;
  int? _lastStep;
  int? _lastStepDecision;
  int? _lastRound;
  int? _consumedUntil;
  int? _resolvedMotionThrough;
  int? _lastComparedRound;
  double? _position;
  double? _originMeters;
  double _variance = 0;
  double _unresolved = 0;
  double _pendingMeters = 0;
  double _distance = 0;
  int _count = 0;
  StepLength? _latestLength;
  _CalibrationRun? _calibration;
  DirectionDecision _direction = MovementDirectionEstimator.unknown(
    DirectionReason.waitingForFix,
  );

  int get acceptedSteps => _count;
  double? get latestLengthMeters => _latestLength?.meters;
  int? get directionEvidenceNanos => _consumedUntil;
  double? get averageLengthMeters => _count == 0 ? null : _distance / _count;
  double get totalWalkingMeters => _distance;
  double? get positionMeters => _position;
  double? get longitudinalDisplacementMeters =>
      _position == null ? null : _position! - _originMeters!;
  SitePoint? get sitePoint =>
      _position == null ? null : path.pointAt(_position!);
  PdrBleFix? get latestBle => _fixes.isEmpty ? null : _fixes.last;
  double get coefficient => lengthEstimator.coefficient;

  void start(int timestampNanos, {bool synchronizeWithMotion = false}) {
    reset();
    _start = timestampNanos;
    if (synchronizeWithMotion) _resolvedMotionThrough = timestampNanos - 1;
  }

  /// Advances the motion boundary used by live callers. Any resulting update
  /// applies validated queued steps whose radio bracket can now be evaluated.
  bool confirmMotionThrough(int timestampNanos) {
    final previous = _resolvedMotionThrough;
    if (_start == null || previous == null || timestampNanos <= previous) {
      return false;
    }
    _resolvedMotionThrough = timestampNanos;
    if (_pending.isEmpty ||
        _fixes.isEmpty ||
        _fixes.last.newestNanos <= previous) {
      return false;
    }
    final count = _pending.length;
    _resolve(timestampNanos);
    return _pending.length < count;
  }

  /// Keep the stopped trial visible. A new start clears all clock history.
  void pause() {
    _start = null;
    _losePending();
    _calibration = null;
  }

  void reset() {
    _start = _lastStep = _lastStepDecision = _lastRound = _consumedUntil = null;
    _resolvedMotionThrough = _lastComparedRound = null;
    _position = null;
    _originMeters = null;
    _fixes.clear();
    _pending.clear();
    _variance =
        settings.initialUncertaintyMeters * settings.initialUncertaintyMeters;
    _unresolved = _pendingMeters = _distance = 0;
    _count = 0;
    _latestLength = null;
    _calibration = null;
    lengthEstimator.reset();
    _direction = MovementDirectionEstimator.unknown(
      DirectionReason.waitingForFix,
    );
  }

  double? uncertaintyAt(int timestampNanos) {
    if (_position == null) return null;
    return math.min(
      _pathLength,
      math.sqrt(_variance + _radioGapVarianceAt(timestampNanos)) +
          _unresolved +
          _pendingMeters,
    );
  }

  double _radioGapVarianceAt(int time) {
    final last = _lastRound ?? time;
    final silence = math.max(0, time - last - settings.fixFreshnessNanos);
    return silence * 1e-9 * settings.radioGapVariancePerSecond;
  }

  DirectionDecision directionAt(int timestampNanos) {
    if (_direction.direction == MovementDirection.unknown) return _direction;
    if (timestampNanos - _lastRound! > settings.fixFreshnessNanos) {
      return MovementDirectionEstimator.unknown(
        DirectionReason.waitingForBracket,
      );
    }
    if (timestampNanos - _lastStepDecision! > settings.fixFreshnessNanos) {
      return MovementDirectionEstimator.unknown(DirectionReason.waitingForStep);
    }
    return _direction;
  }

  void markBleUnreliable() {
    if (_start == null) return;
    _fixes.clear();
    _losePending();
    _calibration = null;
    _direction = MovementDirectionEstimator.unknown(
      DirectionReason.unreliableBle,
    );
  }

  /// Returns true for fresh independent evidence, even if direction stays open.
  bool addBle(PdrBleFix fix, {required int nowNanos}) {
    final start = _start;
    if (start == null ||
        fix.oldestNanos < start ||
        fix.newestNanos < fix.oldestNanos ||
        fix.newestNanos > nowNanos ||
        nowNanos - fix.newestNanos > settings.fixFreshnessNanos ||
        fix.newestNanos - fix.oldestNanos > settings.maximumRoundSpanNanos ||
        !fix.positionMeters.isFinite ||
        fix.positionMeters < 0 ||
        fix.positionMeters > _pathLength) {
      return false;
    }
    if (fix.contributors < settings.minimumBleContributors ||
        !fix.residualSigma.isFinite ||
        fix.residualSigma < 0 ||
        fix.residualSigma > settings.maximumRadioResidualSigma) {
      markBleUnreliable();
      return false;
    }
    if (_lastRound case final previous? when fix.oldestNanos <= previous) {
      return false;
    }
    _expire(nowNanos);
    final gapVariance = _radioGapVarianceAt(fix.newestNanos);
    if (gapVariance > 0) {
      _variance += gapVariance;
      _fixes.clear();
      _losePending();
      _calibration = null;
      _direction = MovementDirectionEstimator.unknown(
        DirectionReason.unreliableBle,
      );
    }
    _lastRound = fix.newestNanos;
    if (_fixes.length == _fixLimit) _fixes.removeFirst();
    _fixes.addLast(fix);
    if (_position == null) {
      _position = _originMeters = fix.positionMeters;
      _direction = MovementDirectionEstimator.unknown(
        DirectionReason.waitingForStep,
      );
    }
    _resolve(nowNanos);
    return true;
  }

  /// Duplicate, rejected and previous-session events cannot change any totals.
  bool addStep(StepDecision step) {
    final session = _start;
    final start = step.startNanos ?? step.decisionNanos - step.durationNanos;
    if (session == null ||
        start < session ||
        step.durationNanos <= 0 ||
        step.timestampNanos < start ||
        step.timestampNanos > step.decisionNanos ||
        step.timestampNanos <= (_lastStep ?? -1) ||
        step.decisionNanos <= (_lastStepDecision ?? -1) ||
        !step.confidence.isFinite ||
        step.confidence < 0 ||
        step.confidence > 1) {
      return false;
    }
    final length = lengthEstimator.estimate(step);
    if (length == null) return false;
    _count++;
    _distance += length.meters;
    _latestLength = length;
    _lastStep = step.timestampNanos;
    _lastStepDecision = step.decisionNanos;
    if (_position == null) return true;
    _expire(step.decisionNanos);
    if (_pending.length == _stepLimit) _losePending();
    _pending.addLast((event: step, length: length, startNanos: start));
    _lastComparedRound = null;
    _pendingMeters += length.meters;
    _direction = MovementDirectionEstimator.unknown(
      DirectionReason.waitingForBracket,
    );
    _resolve(math.max(step.decisionNanos, _lastRound ?? 0));
    return true;
  }

  void _expire(int now) {
    if (_pending.isNotEmpty &&
        now - _pending.first.startNanos > settings.maximumPendingNanos) {
      _losePending();
      _calibration = null;
    }
  }

  void _losePending() {
    _unresolved = math.min(_pathLength, _unresolved + _pendingMeters);
    _pending.clear();
    _pendingMeters = 0;
    _lastComparedRound = null;
  }

  void _resolve(int now) {
    if (_pending.isEmpty || _fixes.length < 2) return;
    final first = _pending.first;
    final last = _pending.last.event;
    PdrBleFix? before;
    PdrBleFix? after;
    final resolvedThrough = _resolvedMotionThrough ?? now;
    for (final fix in _fixes) {
      if (fix.newestNanos > resolvedThrough) break;
      if (fix.newestNanos <= first.startNanos &&
          fix.newestNanos >= (_consumedUntil ?? 0)) {
        before = fix;
      }
      if (fix.oldestNanos >= last.decisionNanos &&
          fix.newestNanos - last.decisionNanos <= settings.referenceGapNanos) {
        after = fix;
      }
    }
    if (before == null ||
        first.startNanos - before.newestNanos > settings.referenceGapNanos ||
        after == null ||
        now - after.newestNanos > settings.fixFreshnessNanos ||
        _lastComparedRound == after.newestNanos) {
      return;
    }
    _lastComparedRound = after.newestNanos;

    var confidence = 0.0;
    var horizontal = 0.0;
    var gyro = 0.0;
    var pairedGyro = 0;
    var pairedHorizontal = 0;
    var factors = 0.0;
    var trainable = true;
    for (final step in _pending) {
      final event = step.event;
      final angular = event.gyroscopeEnergy;
      final lateral = event.horizontalRms;
      confidence += event.confidence;
      factors += step.length.weinbergFactor;
      if (angular != null && angular.isFinite && angular >= 0) {
        gyro += angular;
        pairedGyro++;
      }
      if (lateral != null && lateral.isFinite && lateral >= 0) {
        horizontal += lateral;
        pairedHorizontal++;
      }
      trainable =
          trainable &&
          !step.length.limited &&
          event.confidence >= settings.calibrationConfidence &&
          angular != null &&
          angular.isFinite &&
          angular >= 0 &&
          angular <= settings.calibrationGyroscopeEnergy &&
          lateral != null &&
          lateral.isFinite &&
          lateral >= settings.calibrationHorizontalRms;
    }
    final steps = _pending.length;
    _direction = directionEstimator.estimate(
      pathLengthMeters: _pathLength,
      beforeMeters: before.positionMeters,
      afterMeters: after.positionMeters,
      walkingMeters: _pendingMeters,
      stepCount: steps,
      meanStepConfidence: confidence / steps,
      horizontalRms: pairedHorizontal == steps ? horizontal / steps : null,
      gyroscopeEnergy: pairedGyro == steps ? gyro / steps : null,
    );
    final sign = switch (_direction.direction) {
      MovementDirection.towardStart => -1,
      MovementDirection.towardEnd => 1,
      MovementDirection.noAlongCorridorMovement => 0,
      MovementDirection.unknown => null,
    };
    if (sign == null) {
      _calibration = null;
      return;
    }
    final predicted = _position! + sign * _pendingMeters;
    _position = predicted.clamp(0.0, _pathLength);
    final error = _pendingMeters * settings.stepUncertaintyFraction;
    _variance = math.min(_pathLength * _pathLength, _variance + error * error);
    _consumedUntil = after.newestNanos;
    if (trainable &&
        sign != 0 &&
        _direction.confidence >= settings.calibrationDirectionConfidence &&
        predicted == _position &&
        _awayFromBoundary(before.positionMeters) &&
        _awayFromBoundary(before.positionMeters + sign * _pendingMeters) &&
        _awayFromBoundary(after.positionMeters)) {
      _train(sign, before, after, steps, factors);
    } else {
      _calibration = null;
    }
    _pending.clear();
    _pendingMeters = 0;
  }

  bool _awayFromBoundary(double position) =>
      position >= settings.calibrationEndpointMarginMeters &&
      _pathLength - position >= settings.calibrationEndpointMarginMeters;

  void _train(
    int sign,
    PdrBleFix before,
    PdrBleFix after,
    int steps,
    double factors,
  ) {
    var run = _calibration;
    if (run == null ||
        sign != run.sign ||
        before.newestNanos - run.end.newestNanos > settings.referenceGapNanos ||
        (before.positionMeters - run.end.positionMeters).abs() >
            settings.calibrationGapMeters) {
      run = _calibration = _CalibrationRun(sign, after);
    }
    run.end = after;
    run.steps += steps;
    run.factors += factors;
    run.displacement += sign * (after.positionMeters - before.positionMeters);
    if (run.steps >= lengthEstimator.settings.minimumCalibrationSteps) {
      lengthEstimator.adaptFromReliableDisplacement(
        stepCount: run.steps,
        sumWeinbergFactors: run.factors,
        displacementMeters: run.displacement,
      );
      _calibration = null;
    }
  }
}

final class _CalibrationRun {
  _CalibrationRun(this.sign, this.end);
  final int sign;
  PdrBleFix end;
  int steps = 0;
  double factors = 0;
  double displacement = 0;
}
