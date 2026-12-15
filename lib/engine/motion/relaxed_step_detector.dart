import 'dart:math' as math;

import 'motion_processor.dart';
import 'step_detector.dart';

/// A shared peak–valley recognizer for vertical and horizontal transients.
/// The refractory period belongs to the step, so the axes cannot both emit it.
final class RelaxedAdaptiveStepDetector extends StepDetector {
  static const name = 'Relaxed Adaptive Step Detector';
  static const _minimumAmplitude = 1.18;
  static const _refractory = 330000000;
  static const _maximumDuration = 780000000;

  int? _input, _valid, _lastPeak;
  _Pulse? _pulse;
  StepDecision? _decision;
  var _accepted = 0, _rejected = 0, _generated = 0;
  double _noise = 0, _verticalBase = 0, _horizontalBase = 0;
  double _vertical = 0, _horizontal = 0, _valleyV = 0, _valleyH = 0;
  bool _ready = true;

  @override
  int get acceptedCount => _accepted;
  @override
  int get rejectedCount => _rejected;
  @override
  int get detectedCount => _generated;
  @override
  int? get pendingId => _pulse == null ? null : _generated;
  @override
  StepDecision? get latest => _decision;
  @override
  double get adaptiveThreshold => _minimumAmplitude + 1.1 * _noise;
  @override
  double? get filteredAcceleration => _valid == null ? null : _vertical;
  @override
  double get amplitude => _pulse?.amplitude ?? _decision?.amplitude ?? 0;
  @override
  int? get resolvedThroughNanos => _pulse == null ? _valid : _pulse!.start - 1;

  @override
  StepMotionState stateAt(int timestampNanos) {
    if (_valid == null || timestampNanos - _valid! > config.inputGapNanos) {
      return StepMotionState.unavailable;
    }
    if (_pulse != null) return StepMotionState.candidate;
    return _lastPeak != null &&
            timestampNanos - _lastPeak! <= config.motionHoldNanos
        ? StepMotionState.walking
        : StepMotionState.stationary;
  }

  @override
  StepDecision? add(
    int timestampNanos, {
    required double? vertical,
    required double? horizontal,
    double? angularSpeedSquared,
    RotationQuaternion? orientation,
    Vector3? deviceLinear,
    MotionSample? gyroscope,
  }) {
    final time = timestampNanos;
    if (time < 0 || time <= (_input ?? -1)) return null;
    _input = time;
    final prior = _valid;
    if (vertical == null ||
        horizontal == null ||
        !vertical.isFinite ||
        !horizontal.isFinite ||
        vertical.abs() > 100 ||
        horizontal < 0 ||
        horizontal > 100) {
      _valid = null;
      return _close(time, StepReason.sensorGap);
    }
    _valid = time;
    if (prior == null || time - prior > config.inputGapNanos) {
      final interrupted = _close(time, StepReason.sensorGap);
      _verticalBase = vertical;
      _horizontalBase = horizontal;
      _vertical = _horizontal = _valleyV = _valleyH = 0;
      _noise = 0;
      _ready = true;
      return interrupted;
    }
    final dt = (time - prior) * 1e-9;
    final baseGain = dt / (.65 + dt);
    final smooth = dt / (.075 + dt);
    _verticalBase += baseGain * (vertical - _verticalBase);
    _horizontalBase += baseGain * (horizontal - _horizontalBase);
    _vertical += smooth * (vertical - _verticalBase - _vertical);
    _horizontal +=
        smooth * (.70 * (horizontal - _horizontalBase) - _horizontal);
    final threshold = adaptiveThreshold;
    final pending = _pulse;
    if (pending == null) {
      final excursion = math.max(_vertical.abs(), _horizontal.abs());
      _noise += dt / (1.2 + dt) * (math.min(.30, excursion) - _noise);
      _valleyV = math.min(_vertical, math.min(0, _valleyV + .85 * dt));
      _valleyH = math.min(_horizontal, math.min(0, _valleyH + .85 * dt));
      if (_vertical <= threshold * .30 && _horizontal <= threshold * .30) {
        _ready = true;
      }
      if (!_ready || time - (_lastPeak ?? -_refractory) < _refractory) {
        return null;
      }
      final across =
          _horizontal + .65 * -_valleyH > _vertical + .65 * -_valleyV;
      final value = across ? _horizontal : _vertical;
      final valley = across ? _valleyH : _valleyV;
      if (value < math.max(.19, threshold * .40) ||
          value - valley < threshold * .55) {
        return null;
      }
      _pulse = _Pulse(time, across, value, valley, threshold, _vertical.abs());
      _generated++;
      return null;
    }

    final value = pending.across ? _horizontal : _vertical;
    pending.verticalPeak = math.max(pending.verticalPeak, _vertical.abs());
    if (value > pending.peak) {
      pending.peak = value;
      pending.peakTime = time;
    }
    pending.trailingValley = math.min(pending.trailingValley, value);
    final elapsed = time - pending.start;
    if (elapsed > _maximumDuration) {
      return _close(time, StepReason.incompleteCycle);
    }
    if (elapsed >= 85000000 && value <= pending.peak * .42) {
      if (pending.valley > -.12 &&
          pending.trailingValley > -.22 &&
          time - pending.peakTime < 200000000) {
        return null;
      }
      if (pending.amplitude < pending.threshold ||
          pending.peak < .31 ||
          (pending.valley > -.12 && pending.trailingValley > -.22) ||
          (pending.across &&
              pending.verticalPeak < .39 &&
              pending.amplitude < 1.12 * pending.threshold)) {
        return _close(time, StepReason.weakAmplitude);
      }
      _lastPeak = pending.peakTime;
      return _close(time, StepReason.validatedCycle, angularSpeedSquared);
    }
    return null;
  }

  StepDecision? _close(int time, StepReason reason, [double? gyro]) {
    final pulse = _pulse;
    if (pulse == null) return null;
    _pulse = null;
    _ready = false;
    final accepted = reason == StepReason.validatedCycle;
    if (accepted) {
      _accepted++;
    } else {
      _rejected++;
    }
    return _decision = StepDecision(
      outcome: accepted ? StepOutcome.accepted : StepOutcome.rejected,
      reason: reason,
      timestampNanos: pulse.peakTime,
      decisionNanos: time,
      startNanos: pulse.start,
      candidateId: _generated,
      amplitude: pulse.amplitude,
      durationNanos: time - pulse.start,
      confidence: accepted ? .8 : 0,
      verticalRms: _vertical.abs(),
      horizontalRms: _horizontal.abs(),
      gyroscopeEnergy: gyro,
      threshold: pulse.threshold,
      peak: pulse.peak,
      valley: math.min(pulse.valley, pulse.trailingValley),
    );
  }

  @override
  StepDecision? finish(int timestampNanos) =>
      _close(timestampNanos, StepReason.incompleteCycle);
}

final class _Pulse {
  _Pulse(
    this.start,
    this.across,
    this.peak,
    this.valley,
    this.threshold,
    this.verticalPeak,
  ) : peakTime = start;
  final int start;
  final bool across;
  final double valley, threshold;
  int peakTime;
  double peak;
  double verticalPeak;
  double trailingValley = 0;
  double get amplitude => peak - math.min(valley, trailingValley);
}
