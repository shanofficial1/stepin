import 'dart:math' as math;
import 'dart:typed_data';

import 'motion_processor.dart';
import 'revision3_step_classifier.dart';
import 'step_detector_config.dart';

part 'revision4_step_detector.dart';

enum StepMotionState { unavailable, stationary, candidate, walking, handling }

enum StepOutcome { accepted, rejected }

enum StepInputStage { discarded, invalid, priming, gap, filtered }

enum StepClosure {
  peakReturn,
  maximumDuration,
  quietTimeout,
  sensorGap,
  trialEnd,
}

enum StepAblation {
  adaptiveThreshold,
  minimumAmplitude,
  minimumDuration,
  valleyToPeak,
  lobeBalance,
  verticalEnergyShare,
  gyroscopeConfidence,
  rotationDominance,
  weakTranslation,
  waveformVariation,
  confidenceThreshold,
  gyroPropagation,
  sensorAge,
}

enum StepValidationFailure {
  duplicateImpact,
  minimumDuration,
  insufficientAmplitude,
  valleyToPeakOrder,
  valleyToPeakTime,
  positiveLobeDuration,
  lobeBalance,
  insufficientVerticalRms,
  excessiveVerticalRms,
  excessivePeak,
  excessiveCrestFactor,
  insufficientVerticalEnergyShare,
  rotationDominance,
  weakTranslation,
  waveformVariation,
  insufficientConfidence,
  oscillatoryHandling,
}

typedef StepCandidateDiagnostics = ({
  StepClosure closure,
  List<StepValidationFailure> failures,
  int? peakNanos,
  int? valleyNanos,
  int positiveNanos,
  double? lobeBalance,
  double? verticalEnergyShare,
  double? crestFactor,
  double gyroCoverage,
  double? confidence,
  bool? periodic,
});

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
  oscillatoryHandling,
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
    this.diagnostics,
    this.revision3Evidence,
    this.revision4Evidence,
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
  final StepCandidateDiagnostics? diagnostics;
  final Revision3Evidence? revision3Evidence;
  final Revision4Evidence? revision4Evidence;

  int get latencyNanos => decisionNanos - timestampNanos;
}

/// A causal peak-valley detector. One instance owns one uninterrupted stream.
class StepDetector {
  StepDetector({
    this.config = const StepDetectorConfig(),
    this.collectDiagnostics = false,
    this.ablation,
    bool experimentalRevision3 = false,
    bool experimentalRevision4 = false,
    Revision4CandidateSignal revision4Signal =
        Revision4CandidateSignal.compensatedVertical,
  }) : assert(ablation == null || collectDiagnostics),
       assert(!experimentalRevision3 || !experimentalRevision4),
       _revision4 = experimentalRevision4
           ? Revision4StepDetector(revision4Signal)
           : null,
       _revision3 = experimentalRevision3 ? Revision3StepClassifier() : null;

  final StepDetectorConfig config;
  final bool collectDiagnostics;
  final StepAblation? ablation;
  final Revision3StepClassifier? _revision3;
  final Revision4StepDetector? _revision4;
  bool get experimentalRevision3 => _revision3 != null;
  bool get experimentalRevision4 => _revision4 != null;
  StepInputStage? inputStage;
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
  int get pendingCount => pendingId == null ? 0 : 1;
  int? get pendingId => _revision4?._pending?.id ?? _cycle?.id;
  double? get filteredAcceleration =>
      _lastUsable == null ? null : _revision4?.signal ?? _filtered - _baseline;
  StepDecision? get latest => _latest;

  /// Aligned acceleration has been considered through this time without an
  /// open cycle covering it. Radio brackets can wait for this boundary.
  int? get resolvedThroughNanos {
    if (_revision4?._pending case final pending?) return pending.start - 1;
    final cycle = _cycle;
    return cycle == null ? _lastUsable : cycle.start - 1;
  }

  double get amplitude =>
      _revision4?._pending?.amplitude ??
      _cycle?.amplitude ??
      _latest?.amplitude ??
      0;
  double? get gyroscopeEnergy => _rotationEnergy;
  double get adaptiveThreshold =>
      _revision4?.threshold ?? _cycle?.threshold ?? _adaptiveThreshold;

  double get _adaptiveThreshold {
    if (ablation == StepAblation.adaptiveThreshold) {
      return config.initialAmplitude;
    }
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
    if (pendingId != null) return StepMotionState.candidate;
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
    Vector3? deviceLinear,
    MotionSample? gyroscope,
  }) {
    final previous = _lastInput;
    if (timestampNanos < 0 ||
        (previous != null && timestampNanos <= previous)) {
      if (collectDiagnostics) inputStage = StepInputStage.discarded;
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
      if (collectDiagnostics) inputStage = StepInputStage.invalid;
      return _break(timestampNanos, StepReason.sensorGap);
    }
    final old = _lastUsable;
    if (old == null || timestampNanos - old > config.inputGapNanos) {
      if (collectDiagnostics) {
        inputStage = old == null ? StepInputStage.priming : StepInputStage.gap;
      }
      final interrupted = _break(timestampNanos, StepReason.sensorGap);
      _lastUsable = timestampNanos;
      return interrupted;
    }
    if (collectDiagnostics) inputStage = StepInputStage.filtered;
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
    if (_revision4 case final revision?) {
      final previousId = revision._pending?.id;
      final outcome = revision.add(
        time: timestampNanos,
        delta: delta,
        vertical: vertical,
        horizontal: horizontal,
        orientation: orientation,
        deviceLinear: deviceLinear,
        gyro: validGyro == null ? null : gyroscope,
        nextId: _detected + 1,
      );
      if (revision._pending != null || outcome != null) {
        _lastExcursion = timestampNanos;
      }
      if (previousId == null && revision._pending != null) _detected++;
      return _recordExperimental(outcome);
    }
    _filtered +=
        _gain(seconds, config.smoothingSeconds) * (vertical - _filtered);
    _baseline +=
        _gain(seconds, config.baselineSeconds) *
        (_filtered.clamp(-config.baselineLimit, config.baselineLimit) -
            _baseline);
    final signal = _filtered - _baseline;
    final experimental = _revision3;
    experimental?.observe(
      timestampNanos,
      signal,
      validGyro == null ? null : gyroscope,
    );
    final threshold = adaptiveThreshold;
    final excursion = signal.abs();
    if (_cycle == null && excursion <= config.quietExcursion) {
      _noise += _gain(seconds, config.noiseSeconds) * (excursion - _noise);
    }
    if (excursion >= threshold * config.onsetFraction) {
      _lastExcursion = timestampNanos;
      if (_cycle == null) {
        _cycle = _Cycle(++_detected, timestampNanos, threshold);
        experimental?.startCandidate();
      }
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
    experimental?.addCandidateSample(deviceLinear, delta);
    if (timestampNanos - cycle.start > config.maximumCycleNanos) {
      return _resolve(
        timestampNanos,
        StepReason.duration,
        StepClosure.maximumDuration,
      );
    }
    if (cycle.peak >= cycle.threshold * config.peakFraction &&
        signal <= cycle.peak * config.returnFraction) {
      return _validate(cycle, timestampNanos);
    }
    if (timestampNanos - _lastExcursion! > config.candidateQuietNanos) {
      return _resolve(
        timestampNanos,
        StepReason.incompleteCycle,
        StepClosure.quietTimeout,
      );
    }
    return null;
  }

  /// Stop or end of a recording. An unfinished cycle remains a rejection.
  StepDecision? finish(int timestampNanos) => _break(
    timestampNanos,
    StepReason.incompleteCycle,
    closure: StepClosure.trialEnd,
  );

  StepDecision? _break(
    int time,
    StepReason reason, {
    StepClosure closure = StepClosure.sensorGap,
  }) {
    final cycle = _cycle;
    final decision = _revision4 != null
        ? _recordExperimental(_revision4.interrupt(time, reason, closure))
        : cycle == null
        ? null
        : _resolve(math.max(cycle.last, time), reason, closure);
    _lastUsable = null;
    _lastExcursion = null;
    _lastStep = null;
    _filtered = _baseline = _noise = 0;
    _trustedAmplitude = _cadenceNanos = null;
    _rotationEnergy = null;
    _revision3?.reset();
    return decision;
  }

  StepDecision? _recordExperimental(StepDecision? decision) {
    if (decision == null) return null;
    if (decision.outcome == StepOutcome.accepted) {
      _accepted++;
    } else {
      _rejected++;
    }
    return _latest = decision;
  }

  StepDecision _validate(_Cycle cycle, int time) {
    final duration = time - cycle.start;
    final amplitude = cycle.amplitude;
    final balance = math.min(cycle.peak, -cycle.valley) / amplitude;
    final rms = cycle.verticalRms;
    final share =
        cycle.verticalEnergy / (cycle.verticalEnergy + cycle.horizontalEnergy);
    final interval = _lastStep == null ? null : cycle.peakTime - _lastStep!;
    if (_revision3 case final classifier?) {
      return _validateRevision3(
        cycle,
        time,
        classifier,
        amplitude,
        balance,
        rms,
        share,
        interval,
      );
    }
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
                (ablation == StepAblation.gyroscopeConfidence
                    ? 0.0
                    : hasGyro
                    ? StepDetectorConfig.handlingPenalty *
                          rotation *
                          (1 - share)
                    : StepDetectorConfig.missingGyroscopePenalty))
            .clamp(0.0, 1.0);

    final failures = collectDiagnostics ? <StepValidationFailure>[] : null;
    StepReason? rejection;
    // Record the original priority while retaining coincident diagnostic failures.
    void check(
      bool failed,
      StepValidationFailure failure,
      StepReason reason, [
      StepAblation? omitted,
    ]) {
      if (!failed) return;
      failures?.add(failure);
      if (omitted == null || omitted != ablation) rejection ??= reason;
    }

    check(
      interval != null && interval < config.refractoryNanos,
      StepValidationFailure.duplicateImpact,
      StepReason.duplicateImpact,
    );
    check(
      duration < config.minimumCycleNanos,
      StepValidationFailure.minimumDuration,
      StepReason.duration,
      StepAblation.minimumDuration,
    );
    check(
      amplitude < cycle.threshold,
      StepValidationFailure.insufficientAmplitude,
      StepReason.weakAmplitude,
      StepAblation.minimumAmplitude,
    );
    final rise = cycle.peakTime - cycle.valleyTime;
    check(
      rise < config.minimumRiseNanos || rise > config.maximumRiseNanos,
      rise <= 0
          ? StepValidationFailure.valleyToPeakOrder
          : StepValidationFailure.valleyToPeakTime,
      StepReason.waveform,
      StepAblation.valleyToPeak,
    );
    check(
      cycle.positiveTime < config.minimumPositiveNanos,
      StepValidationFailure.positiveLobeDuration,
      StepReason.waveform,
    );
    check(
      balance < config.minimumLobeBalance,
      StepValidationFailure.lobeBalance,
      StepReason.waveform,
      StepAblation.lobeBalance,
    );
    check(
      rms < config.minimumVerticalRms,
      StepValidationFailure.insufficientVerticalRms,
      StepReason.accelerationEnergy,
    );
    check(
      rms > config.maximumVerticalRms,
      StepValidationFailure.excessiveVerticalRms,
      StepReason.accelerationEnergy,
    );
    check(
      math.max(cycle.peak, -cycle.valley) > config.maximumCrestFactor * rms,
      StepValidationFailure.excessiveCrestFactor,
      StepReason.accelerationEnergy,
    );
    check(
      share < config.minimumVerticalEnergyShare,
      StepValidationFailure.insufficientVerticalEnergyShare,
      StepReason.offAxisMotion,
      StepAblation.verticalEnergyShare,
    );
    if (rejection case final reason? when !collectDiagnostics) {
      return _resolve(time, reason, StepClosure.peakReturn);
    }
    if (config.enableHandlingValidation) {
      final rotating = _rotationDetected(cycle);
      final coupled =
          _hasGyro(cycle) &&
          (cycle.rotationCoupling ?? 0) >= config.rotationCouplingThreshold;
      check(
        rotating &&
            rms < config.maximumRotationDominantRms &&
            (share < config.rotationAmbiguousVerticalShare || coupled),
        StepValidationFailure.rotationDominance,
        StepReason.rotationDominant,
        StepAblation.rotationDominance,
      );
      check(
        rms < config.weakTranslationRms && share < config.weakTranslationShare,
        StepValidationFailure.weakTranslation,
        StepReason.weakTranslation,
        StepAblation.weakTranslation,
      );
      check(
        cycle.waveformVariation > config.maximumWaveformVariation,
        StepValidationFailure.waveformVariation,
        StepReason.irregularWaveform,
        StepAblation.waveformVariation,
      );
    }
    check(
      confidence < config.minimumConfidence,
      StepValidationFailure.insufficientConfidence,
      StepReason.handlingMotion,
      StepAblation.confidenceThreshold,
    );
    if (rejection case final reason?) {
      final reportedConfidence = switch (reason) {
        StepReason.rotationDominant ||
        StepReason.weakTranslation ||
        StepReason.irregularWaveform ||
        StepReason.handlingMotion => confidence,
        _ => 0.0,
      };
      return _resolve(
        time,
        reason,
        StepClosure.peakReturn,
        confidence: reportedConfidence,
        validationConfidence: confidence,
        failures: failures,
        periodic: periodic,
      );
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
      StepClosure.peakReturn,
      confidence: confidence,
      validationConfidence: confidence,
      failures: failures,
      periodic: periodic,
      outcome: StepOutcome.accepted,
    );
  }

  StepDecision _validateRevision3(
    _Cycle cycle,
    int time,
    Revision3StepClassifier classifier,
    double amplitude,
    double balance,
    double rms,
    double share,
    int? interval,
  ) {
    StepDecision reject(StepReason reason, StepValidationFailure failure) =>
        _resolve(
          time,
          reason,
          StepClosure.peakReturn,
          failures: collectDiagnostics ? [failure] : null,
        );
    if (interval != null && interval < config.refractoryNanos) {
      return reject(
        StepReason.duplicateImpact,
        StepValidationFailure.duplicateImpact,
      );
    }
    final duration = time - cycle.start;
    if (duration < config.minimumCycleNanos) {
      return reject(StepReason.duration, StepValidationFailure.minimumDuration);
    }
    if (amplitude < cycle.threshold) {
      return reject(
        StepReason.weakAmplitude,
        StepValidationFailure.insufficientAmplitude,
      );
    }
    final rise = cycle.peakTime - cycle.valleyTime;
    if (rise < config.minimumRiseNanos || rise > config.maximumRiseNanos) {
      return reject(
        StepReason.waveform,
        rise <= 0
            ? StepValidationFailure.valleyToPeakOrder
            : StepValidationFailure.valleyToPeakTime,
      );
    }
    if (cycle.positiveTime < config.minimumPositiveNanos) {
      return reject(
        StepReason.waveform,
        StepValidationFailure.positiveLobeDuration,
      );
    }
    if (balance < config.minimumLobeBalance) {
      return reject(StepReason.waveform, StepValidationFailure.lobeBalance);
    }
    if (rms < config.minimumVerticalRms) {
      return reject(
        StepReason.accelerationEnergy,
        StepValidationFailure.insufficientVerticalRms,
      );
    }
    if (rms > config.maximumVerticalRms) {
      return reject(
        StepReason.accelerationEnergy,
        StepValidationFailure.excessiveVerticalRms,
      );
    }
    if (math.max(cycle.peak, -cycle.valley) > config.maximumCrestFactor * rms) {
      return reject(
        StepReason.accelerationEnergy,
        StepValidationFailure.excessiveCrestFactor,
      );
    }
    if (cycle.waveformVariation > Revision3StepClassifier.maximumVariation) {
      return reject(
        StepReason.irregularWaveform,
        StepValidationFailure.waveformVariation,
      );
    }
    final evidence = classifier.classify(
      time: time,
      durationNanos: duration,
      integratedSeconds: cycle.integratedTime * 1e-9,
      amplitude: amplitude,
      threshold: cycle.threshold,
      balance: balance,
      verticalShare: share,
      horizontalRms: math.sqrt(cycle.horizontalEnergy / cycle.integratedTime),
      waveformVariation: cycle.waveformVariation,
      angularRms: _hasGyro(cycle) ? math.sqrt(cycle.gyroscopeEnergy!) : null,
      angularSweep: cycle.angularSweep * 1e-9,
    );
    final reason = switch (evidence.handling) {
      Revision3Handling.wristRotation => StepReason.rotationDominant,
      Revision3Handling.shortOscillation => StepReason.oscillatoryHandling,
      null =>
        evidence.confidence < Revision3StepClassifier.minimumConfidence
            ? StepReason.handlingMotion
            : StepReason.validatedCycle,
    };
    final accepted = reason == StepReason.validatedCycle;
    if (accepted) {
      _lastStep = cycle.peakTime;
      if (_hasGyro(cycle) && evidence.confidence >= config.trustedConfidence) {
        _trustedAmplitude = _adapt(_trustedAmplitude, amplitude);
      }
    }
    final failure = switch (reason) {
      StepReason.rotationDominant => StepValidationFailure.rotationDominance,
      StepReason.oscillatoryHandling =>
        StepValidationFailure.oscillatoryHandling,
      StepReason.handlingMotion => StepValidationFailure.insufficientConfidence,
      _ => null,
    };
    return _resolve(
      time,
      reason,
      StepClosure.peakReturn,
      confidence: evidence.confidence,
      validationConfidence: evidence.confidence,
      periodic: false,
      outcome: accepted ? StepOutcome.accepted : StepOutcome.rejected,
      failures: collectDiagnostics && failure != null ? [failure] : null,
      revision3Evidence: evidence,
    );
  }

  StepDecision _resolve(
    int time,
    StepReason reason,
    StepClosure closure, {
    double confidence = 0,
    StepOutcome outcome = StepOutcome.rejected,
    List<StepValidationFailure>? failures,
    double? validationConfidence,
    bool? periodic,
    Revision3Evidence? revision3Evidence,
  }) {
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
      revision3Evidence: revision3Evidence,
      diagnostics: collectDiagnostics
          ? (
              closure: closure,
              failures: List.unmodifiable(
                failures ?? const <StepValidationFailure>[],
              ),
              peakNanos: cycle.peak > 0 ? cycle.peakTime : null,
              valleyNanos: cycle.valley < 0 ? cycle.valleyTime : null,
              positiveNanos: cycle.positiveTime,
              lobeBalance: cycle.amplitude > 0
                  ? math.min(cycle.peak, -cycle.valley) / cycle.amplitude
                  : null,
              verticalEnergyShare:
                  cycle.verticalEnergy + cycle.horizontalEnergy > 0
                  ? cycle.verticalEnergy /
                        (cycle.verticalEnergy + cycle.horizontalEnergy)
                  : null,
              crestFactor: cycle.verticalRms > 0
                  ? math.max(cycle.peak, -cycle.valley) / cycle.verticalRms
                  : null,
              gyroCoverage: cycle.gyroTime / cycle.integratedTime,
              confidence: validationConfidence,
              periodic: periodic,
            )
          : null,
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
