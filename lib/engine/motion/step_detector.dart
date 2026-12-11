import 'dart:math' as math;

import 'motion_processor.dart';
import 'step_detector_config.dart';

enum StepMotionState { unavailable, stationary, candidate, walking, handling }

enum StepOutcome { accepted, rejected }

enum StepReason {
  validatedCycle,
  periodicCycle,
  incompleteCycle,
  sensorGap,
  weakAmplitude,
  duration,
  waveform,
  accelerationEnergy,
  offAxisMotion,
  handlingMotion,
  duplicateImpact,
  weakTranslation,
  rotationDominant,
  irregularWaveform,
}

class StepDecision {
  const StepDecision({
    required this.outcome,
    required this.reason,
    required this.timestampNanos,
    required this.decisionNanos,
    required this.amplitude,
    required this.durationNanos,
    required this.confidence,
    required this.verticalRms,
    required this.gyroscopeEnergy,
    required this.threshold,
    this.horizontalRms,
    this.candidateId = 0,
    this.startNanos,
    this.peak,
    this.valley,
    this.verticalEnergy,
    this.horizontalEnergy,
    this.angularSweep,
    this.orientationChange,
    this.rotationCoupling,
    this.waveformVariation,
    this.rotationDetected = false,
  });

  final StepOutcome outcome;
  final StepReason reason;
  final int timestampNanos;
  final int decisionNanos;
  final double amplitude;
  final int durationNanos;
  final double confidence;
  final double verticalRms;
  final double? horizontalRms;

  /// Time-weighted mean squared angular speed in (rad/s)², when observed.
  final double? gyroscopeEnergy;
  final double threshold;
  final int candidateId;
  final int? startNanos;
  final double? peak, valley, verticalEnergy, horizontalEnergy;
  final double? angularSweep,
      orientationChange,
      rotationCoupling,
      waveformVariation;
  final bool rotationDetected;

  int get latencyNanos => decisionNanos - timestampNanos;
}

/// A causal peak-valley detector. One instance owns one uninterrupted stream.
class StepDetector {
  StepDetector({this.config = const StepDetectorConfig()});

  final StepDetectorConfig config;
  _Cycle? _cycle;
  int? _lastInput;
  int? _lastUsable;
  int? _lastExcursion;
  double _filtered = 0;
  double _baseline = 0;
  double _noise = 0;
  double? _trustedAmplitude;
  double? _cadenceNanos;
  double? _rotationEnergy;
  int? _lastStep;
  int _accepted = 0;
  int _rejected = 0;
  int _detected = 0;
  StepDecision? _latest;

  int get acceptedCount => _accepted;
  int get rejectedCount => _rejected;
  int get detectedCount => _detected;
  int get pendingCount => _cycle == null ? 0 : 1;
  int? get pendingId => _cycle?.id;
  double? get filteredAcceleration =>
      _lastUsable == null ? null : _filtered - _baseline;
  StepDecision? get latest => _latest;

  /// Aligned acceleration has been considered through this time without an
  /// open cycle covering it. Radio brackets can wait for this boundary.
  int? get resolvedThroughNanos {
    final cycle = _cycle;
    return cycle == null ? _lastUsable : cycle.start - 1;
  }

  double get amplitude => _cycle?.amplitude ?? _latest?.amplitude ?? 0;
  double? get gyroscopeEnergy => _rotationEnergy;
  double get adaptiveThreshold => _cycle?.threshold ?? _adaptiveThreshold;

  double get _adaptiveThreshold {
    final trusted = _trustedAmplitude;
    final gait = trusted == null
        ? config.initialAmplitude
        : trusted * config.targetAmplitudeFraction;
    return math
        .max(gait, config.minimumAmplitude + _noise * config.noiseGain)
        .clamp(config.minimumAmplitude, config.maximumAdaptiveAmplitude);
  }

  StepMotionState stateAt(int timestampNanos) {
    final last = _lastUsable;
    if (last == null || timestampNanos - last > config.inputGapNanos) {
      return StepMotionState.unavailable;
    }
    if (_cycle != null) return StepMotionState.candidate;
    final evidence = _lastExcursion;
    if (evidence == null ||
        timestampNanos - evidence > config.motionHoldNanos) {
      return StepMotionState.stationary;
    }
    return _latest?.outcome == StepOutcome.accepted
        ? StepMotionState.walking
        : StepMotionState.handling;
  }

  /// Acceleration is in m/s² and squared angular speed is in (rad/s)².
  /// Pass null acceleration when the orientation is unavailable or stale.
  StepDecision? add(
    int timestampNanos, {
    required double? vertical,
    required double? horizontal,
    double? angularSpeedSquared,
    RotationQuaternion? orientation,
  }) {
    final previous = _lastInput;
    if (timestampNanos < 0 ||
        (previous != null && timestampNanos <= previous)) {
      return null;
    }
    _lastInput = timestampNanos;
    if (vertical == null ||
        horizontal == null ||
        !vertical.isFinite ||
        !horizontal.isFinite ||
        horizontal < 0 ||
        vertical.abs() > config.maximumAccelerationInput ||
        horizontal > config.maximumAccelerationInput) {
      return _break(timestampNanos, StepReason.sensorGap);
    }
    final old = _lastUsable;
    if (old == null || timestampNanos - old > config.inputGapNanos) {
      final interrupted = _break(timestampNanos, StepReason.sensorGap);
      _lastUsable = timestampNanos;
      return interrupted;
    }
    _lastUsable = timestampNanos;
    final lastStep = _lastStep;
    if (lastStep != null &&
        timestampNanos - lastStep > config.gaitRetentionNanos) {
      _lastStep = null;
      _trustedAmplitude = _cadenceNanos = null;
    }
    final delta = timestampNanos - old;
    final seconds = delta * 1e-9;
    final gyro = angularSpeedSquared;
    final validGyro =
        gyro != null &&
            gyro.isFinite &&
            gyro >= 0 &&
            gyro <= config.maximumSquaredRotationInput
        ? gyro
        : null;
    final priorGyro = _rotationEnergy;
    _rotationEnergy = priorGyro == null || validGyro == null
        ? validGyro
        : priorGyro +
              _gain(seconds, config.gyroscopeEnergySeconds) *
                  (validGyro - priorGyro);
    _filtered +=
        _gain(seconds, config.smoothingSeconds) * (vertical - _filtered);
    _baseline +=
        _gain(seconds, config.baselineSeconds) *
        (_filtered.clamp(-config.baselineLimit, config.baselineLimit) -
            _baseline);
    final signal = _filtered - _baseline;
    final threshold = adaptiveThreshold;
    final excursion = signal.abs();
    if (_cycle == null && excursion <= config.quietExcursion) {
      _noise += _gain(seconds, config.noiseSeconds) * (excursion - _noise);
    }
    if (excursion >= threshold * config.onsetFraction) {
      _lastExcursion = timestampNanos;
      _cycle ??= _Cycle(++_detected, timestampNanos, threshold);
    }
    final cycle = _cycle;
    if (cycle == null) return null;
    cycle.add(
      timestampNanos,
      delta,
      signal,
      horizontal,
      validGyro,
      config.onsetFraction,
      orientation,
    );
    if (timestampNanos - cycle.start > config.maximumCycleNanos) {
      return _resolve(timestampNanos, StepReason.duration);
    }
    if (cycle.peak >= cycle.threshold * config.peakFraction &&
        signal <= cycle.peak * config.returnFraction) {
      return _validate(cycle, timestampNanos);
    }
    if (timestampNanos - _lastExcursion! > config.candidateQuietNanos) {
      return _resolve(timestampNanos, StepReason.incompleteCycle);
    }
    return null;
  }

  /// Stop or end of a recording. An unfinished cycle remains a rejection.
  StepDecision? finish(int timestampNanos) =>
      _break(timestampNanos, StepReason.incompleteCycle);

  StepDecision? _break(int time, StepReason reason) {
    final cycle = _cycle;
    final decision = cycle == null
        ? null
        : _resolve(math.max(cycle.last, time), reason);
    _lastUsable = null;
    _lastExcursion = null;
    _lastStep = null;
    _filtered = _baseline = _noise = 0;
    _trustedAmplitude = _cadenceNanos = null;
    _rotationEnergy = null;
    return decision;
  }

  StepDecision _validate(_Cycle cycle, int time) {
    final duration = time - cycle.start;
    final amplitude = cycle.amplitude;
    final balance = math.min(cycle.peak, -cycle.valley) / amplitude;
    final rms = cycle.verticalRms;
    final share =
        cycle.verticalEnergy / (cycle.verticalEnergy + cycle.horizontalEnergy);
    final interval = _lastStep == null ? null : cycle.peakTime - _lastStep!;
    final gyro = cycle.gyroscopeEnergy;
    final hasGyro = _hasGyro(cycle);
    final rotation = hasGyro
        ? _fraction(
            math.sqrt(gyro!),
            config.rotationRmsStart,
            config.rotationRmsHigh,
          )
        : 0.0;
    final cadence = _cadenceNanos;
    final periodic =
        interval != null &&
        interval >= config.refractoryNanos &&
        interval <= config.cadenceMaxNanos &&
        cadence != null &&
        (interval - cadence).abs() <= cadence * config.cadenceTolerance;
    final confidence =
        (StepDetectorConfig.baseScore +
                StepDetectorConfig.amplitudeWeight *
                    _fraction(amplitude, cycle.threshold, 2 * cycle.threshold) +
                StepDetectorConfig.lobeWeight *
                    _fraction(balance, config.minimumLobeBalance, 0.5) +
                StepDetectorConfig.verticalWeight *
                    _fraction(share, config.minimumVerticalEnergyShare, 1) +
                (periodic ? StepDetectorConfig.periodicityWeight : 0.0) -
                (hasGyro
                    ? StepDetectorConfig.handlingPenalty *
                          rotation *
                          (1 - share)
                    : StepDetectorConfig.missingGyroscopePenalty))
            .clamp(0.0, 1.0);

    if (interval != null && interval < config.refractoryNanos) {
      return _resolve(time, StepReason.duplicateImpact);
    }
    if (duration < config.minimumCycleNanos) {
      return _resolve(time, StepReason.duration);
    }
    if (amplitude < cycle.threshold) {
      return _resolve(time, StepReason.weakAmplitude);
    }
    final rise = cycle.peakTime - cycle.valleyTime;
    if (rise < config.minimumRiseNanos ||
        rise > config.maximumRiseNanos ||
        cycle.positiveTime < config.minimumPositiveNanos ||
        balance < config.minimumLobeBalance) {
      return _resolve(time, StepReason.waveform);
    }
    if (rms < config.minimumVerticalRms ||
        rms > config.maximumVerticalRms ||
        math.max(cycle.peak, -cycle.valley) > config.maximumCrestFactor * rms) {
      return _resolve(time, StepReason.accelerationEnergy);
    }
    if (share < config.minimumVerticalEnergyShare) {
      return _resolve(time, StepReason.offAxisMotion);
    }
    if (config.enableHandlingValidation) {
      final rotating = _rotationDetected(cycle);
      final coupled =
          _hasGyro(cycle) &&
          (cycle.rotationCoupling ?? 0) >= config.rotationCouplingThreshold;
      if (rotating &&
          rms < config.maximumRotationDominantRms &&
          (share < config.rotationAmbiguousVerticalShare || coupled)) {
        return _resolve(time, StepReason.rotationDominant, confidence);
      }
      if (rms < config.weakTranslationRms &&
          share < config.weakTranslationShare) {
        return _resolve(time, StepReason.weakTranslation, confidence);
      }
      if (cycle.waveformVariation > config.maximumWaveformVariation) {
        return _resolve(time, StepReason.irregularWaveform, confidence);
      }
    }
    if (confidence < config.minimumConfidence) {
      return _resolve(time, StepReason.handlingMotion, confidence);
    }

    _lastStep = cycle.peakTime;
    if (interval == null || interval > config.cadenceMaxNanos) {
      _cadenceNanos = null;
    } else {
      _cadenceNanos = _adapt(cadence, interval.toDouble());
    }
    if (hasGyro && confidence >= config.trustedConfidence) {
      _trustedAmplitude = _adapt(_trustedAmplitude, amplitude);
    }
    return _resolve(
      time,
      periodic ? StepReason.periodicCycle : StepReason.validatedCycle,
      confidence,
      StepOutcome.accepted,
    );
  }

  StepDecision _resolve(
    int time,
    StepReason reason, [
    double confidence = 0,
    StepOutcome outcome = StepOutcome.rejected,
  ]) {
    final cycle = _cycle!;
    _cycle = null;
    if (outcome == StepOutcome.accepted) {
      _accepted++;
    } else {
      _rejected++;
    }
    return _latest = StepDecision(
      outcome: outcome,
      reason: reason,
      timestampNanos: cycle.peak > 0 ? cycle.peakTime : cycle.valleyTime,
      decisionNanos: time,
      amplitude: cycle.amplitude,
      durationNanos: cycle.last - cycle.start,
      confidence: confidence,
      verticalRms: cycle.verticalRms,
      horizontalRms: math.sqrt(cycle.horizontalEnergy / cycle.integratedTime),
      gyroscopeEnergy: cycle.gyroscopeEnergy,
      threshold: cycle.threshold,
      candidateId: cycle.id,
      startNanos: cycle.start,
      peak: cycle.peak,
      valley: cycle.valley,
      verticalEnergy: cycle.verticalEnergy * 1e-9,
      horizontalEnergy: cycle.horizontalEnergy * 1e-9,
      angularSweep: cycle.gyroTime == 0 ? null : cycle.angularSweep * 1e-9,
      orientationChange: cycle.orientationChange,
      rotationCoupling: cycle.rotationCoupling,
      waveformVariation: cycle.waveformVariation,
      rotationDetected: _rotationDetected(cycle),
    );
  }

  bool _hasGyro(_Cycle cycle) =>
      cycle.gyroTime > 0 &&
      cycle.gyroTime >= cycle.integratedTime * config.gyroscopeCoverage;

  bool _rotationDetected(_Cycle cycle) =>
      (_hasGyro(cycle) &&
          cycle.angularSweep * 1e-9 >= config.minimumRotationSweepRadians &&
          math.sqrt(cycle.gyroscopeEnergy!) >= config.minimumRotationRms) ||
      (cycle.orientationChange ?? 0) >= config.minimumRotationSweepRadians;

  double _adapt(double? prior, double next) =>
      prior == null ? next : prior + config.adaptationGain * (next - prior);
}

class _Cycle {
  _Cycle(this.id, this.start, this.threshold)
    : last = start,
      valleyTime = start,
      peakTime = start;

  final int start;
  final int id;
  final double threshold;
  int last;
  int valleyTime;
  int peakTime;
  double valley = 0;
  double peak = 0;
  int positiveTime = 0;
  int integratedTime = 0;
  int gyroTime = 0;
  double verticalEnergy = 0;
  double horizontalEnergy = 0;
  double rotationIntegral = 0;
  double angularSweep = 0;
  double _horizontalIntegral = 0;
  double _coObservedHorizontalEnergy = 0;
  double _coObservedProduct = 0;
  double _variation = 0;
  double? _lastSignal;
  RotationQuaternion? _firstOrientation;
  double _minimumOrientationDot = 1;
  double? get orientationChange =>
      _firstOrientation == null ? null : 2 * math.acos(_minimumOrientationDot);

  double get amplitude => peak - valley;
  double get verticalRms => math.sqrt(verticalEnergy / integratedTime);
  double? get gyroscopeEnergy =>
      gyroTime == 0 ? null : rotationIntegral / gyroTime;
  double get waveformVariation => amplitude == 0 ? 0 : _variation / amplitude;
  double? get rotationCoupling {
    if (gyroTime == 0) return null;
    final gyroVariance =
        rotationIntegral - angularSweep * angularSweep / gyroTime;
    final horizontalVariance =
        _coObservedHorizontalEnergy -
        _horizontalIntegral * _horizontalIntegral / gyroTime;
    if (gyroVariance <= 1e-6 || horizontalVariance <= 1e-6) return null;
    return ((_coObservedProduct -
                angularSweep * _horizontalIntegral / gyroTime) /
            math.sqrt(gyroVariance * horizontalVariance))
        .clamp(-1.0, 1.0);
  }

  void add(
    int time,
    int dt,
    double signal,
    double horizontal,
    double? gyro,
    double onsetFraction,
    RotationQuaternion? orientation,
  ) {
    final priorSignal = _lastSignal;
    if (priorSignal != null) _variation += (signal - priorSignal).abs();
    _lastSignal = signal;
    if (orientation != null) {
      final first = _firstOrientation ??= orientation;
      final dot =
          first.x * orientation.x +
          first.y * orientation.y +
          first.z * orientation.z +
          first.w * orientation.w;
      _minimumOrientationDot = math.min(
        _minimumOrientationDot,
        dot.abs().clamp(0.0, 1.0),
      );
    }
    last = time;
    if (signal < valley) {
      valley = signal;
      valleyTime = time;
    }
    if (signal > peak) {
      peak = signal;
      peakTime = time;
    }
    if (signal >= threshold * onsetFraction) positiveTime += dt;
    integratedTime += dt;
    verticalEnergy += signal * signal * dt;
    horizontalEnergy += horizontal * horizontal * dt;
    if (gyro != null && gyro.isFinite && gyro >= 0) {
      final speed = math.sqrt(gyro);
      rotationIntegral += gyro * dt;
      angularSweep += speed * dt;
      _horizontalIntegral += horizontal * dt;
      _coObservedHorizontalEnergy += horizontal * horizontal * dt;
      _coObservedProduct += horizontal * speed * dt;
      gyroTime += dt;
    }
  }
}

double _gain(double seconds, double timeConstant) =>
    seconds / (timeConstant + seconds);
double _fraction(double value, double low, double high) =>
    ((value - low) / (high - low)).clamp(0.0, 1.0);
