import 'dart:math' as math;

import '../../domain/path_segment.dart';

enum FusionMotion { unknown, stationary, walking }

const stepPriorityLengthMetres = .50;

typedef StepPrioritySettings = ({
  int validationNanos,
  double disagreementMetres,
  double agreementMetres,
});

enum StepPriorityCorrectionReason {
  originWaiting('Waiting for independent BLE origin observations'),
  originAccepted('Fresh BLE origin established'),
  monitoring('Monitoring BLE agreement with the step position'),
  belowThreshold('BLE agrees within the disagreement threshold'),
  weak('BLE reliability is too low for a position update'),
  insufficientBeacons('Correction needs two usable contributing beacons'),
  dependent(
    'Observation overlaps an earlier round or only repeats its evidence',
  ),
  expired('BLE observation expired or arrived out of order'),
  unavailable('Usable BLE evidence is unavailable'),
  newDisagreement('Disagreement detected, collecting independent BLE rounds'),
  changedDisagreement('Disagreement changed, restarting validation'),
  validating('Disagreement remains consistent, awaiting enough fresh evidence'),
  cooldown('Waiting for the correction cooldown to finish'),
  corrected('Sustained BLE disagreement approved'),
  paused('Acquisition paused');

  const StepPriorityCorrectionReason(this.label);
  final String label;
}

enum FusionDecision {
  waitingForOrigin,
  initialized,
  predicted,
  ambiguousStep,
  uncertainPrediction,
  corrected,
  directionResolved,
  stationaryHold,
  innovationRejected,
  recoveryPending,
  recovered,
  weakRadio,
  dependentRound,
  radioLaggingStep,
  oldEvent,
  paused,
}

enum StepPredictionStatus {
  applied,
  noAlongCorridorMotion,
  corridorBoundary,
  invalidOrDuplicate,
  awaitingBleOrigin,
  pendingRelocation,
  directionUncertain,
  positionUncertain,
}

final class FusionSettings {
  const FusionSettings({
    this.nisThreshold = 3.84,
    this.minimumRadioIntervalNanos = 500000000,
    this.radioCorrelationNanos = 650000000,
    this.radioFreshnessNanos = 2500000000,
    this.radioOutageNanos = 4200000000,
    this.motionHoldNanos = 1700000000,
    this.maximumDirectionAgeNanos = 3000000000,
    this.stationaryDeadbandMeters = 0.38,
    this.branchSeparationMeters = 0.18,
    this.branchScoreMargin = 0.18,
    this.recoveryRadiusMeters = 0.60,
    this.recoveryRounds = 3,
    this.recoveryQuality = 0.38,
    this.originQuality,
    this.minimumRadioQuality = 0.22,
    this.intervalNoisePerSecond = 0.025,
    this.outageNoisePerSecond = 0.14,
    this.varianceFloor = 0.04,
    this.displayUncertaintyLimitMeters = 2.4,
    this.minimumDirectionConfidence = .45,
    this.innovationLimitMeters = double.infinity,
    this.maximumSpeedMetersPerSecond = double.infinity,
    this.recoveryDurationNanos = 0,
    this.recoveryCooldownNanos = 0,
    this.validateOrigin = false,
  });

  final double nisThreshold, stationaryDeadbandMeters, branchSeparationMeters;
  final double branchScoreMargin;
  final double recoveryRadiusMeters, recoveryQuality, minimumRadioQuality;
  final double? originQuality;
  final double intervalNoisePerSecond, outageNoisePerSecond, varianceFloor;
  final double displayUncertaintyLimitMeters;
  final double minimumDirectionConfidence,
      innovationLimitMeters,
      maximumSpeedMetersPerSecond;
  final int recoveryDurationNanos, recoveryCooldownNanos;
  final bool validateOrigin;
  final int minimumRadioIntervalNanos,
      radioCorrelationNanos,
      radioFreshnessNanos;
  final int radioOutageNanos,
      motionHoldNanos,
      maximumDirectionAgeNanos,
      recoveryRounds;
}

typedef FusionBleMeasurement = ({
  double metres,
  double variance,
  double reliability,
  int oldestNanos,
  int newestNanos,
});

/// Direction may come from an earlier radio round. That round remains part of
/// the prediction's provenance and is ineligible for a second correction.
typedef FusionDisplacement = ({
  int timestampNanos,
  int onsetNanos,
  double lengthMeters,
  double lengthVariance,
  double stepConfidence,
  double directionConfidence,
  int? sign,
  int? directionEvidenceNanos,
  bool gyroAvailable,
  bool orientationReliable,
});

typedef _Branch = ({int sign, double metres});
typedef FusionDirectionPrior = ({int sign, int radioNanos, double confidence});

/// One forward-only scalar Gaussian filter, with distinct motion hypotheses
/// while the sign is unobservable. Inputs use the Android elapsed-time clock.
final class SensorFusionService {
  SensorFusionService(this.path, {this.settings = const FusionSettings()});

  final PathSegment path;
  final FusionSettings settings;
  int? _session;
  int? _stepTime;
  int? _stateTime;
  int? _noiseTime;
  int? _usedRadio;
  int? _lastGoodRadio;
  int? _directionRadio;
  int? _lastDisplacedStep, _stepRunStart;
  double? _lastBleMetres, _stepRunBleAnchor;
  int? _lastStepSign;
  StepPredictionStatus? lastStepStatus;
  double? lastStepDelta;
  bool _stationaryPositionHeld = false;
  bool _reacquireAfterLoss = false;
  StepPrioritySettings? _stepPriority;
  _Recovery? _stepCorrection;
  int? _lastStepCorrectionNanos;
  ({int rounds, int span})? _completedStepCorrection;
  StepPriorityCorrectionReason? stepPriorityCorrectionReason;
  double? stepPriorityDisagreement, stepPriorityAppliedCorrection;
  int get stepPriorityValidationRounds =>
      _stepCorrection?.count ?? _completedStepCorrection?.rounds ?? 0;
  int get stepPriorityValidationNanos => _stepCorrection == null
      ? _completedStepCorrection?.span ?? 0
      : _stepCorrection!.end - _stepCorrection!.start;
  bool get stationaryPositionHeld => _stationaryPositionHeld;

  void releaseStationaryHold() => _stationaryPositionHeld = false;
  int? _displayTime;
  FusionDirectionPrior? _directionPrior;
  double? _position;
  double? _display;
  final _branches = <_Branch>[];
  _Recovery? _recovery;
  int? _lastRelocation;
  double _variance = 0;
  double? predictionVariance;
  double? measurementVariance;
  double? processVariance;
  double? gain;
  double? innovation;
  double? nis;
  double pdrReliability = 0;
  double bleReliability = 0;
  double? predictedMetres;
  int acceptedMeasurements = 0;
  int rejectedMeasurements = 0;
  bool held = false;
  FusionDecision decision = FusionDecision.waitingForOrigin;

  double? get positionMetres => _branches.isEmpty ? _position : null;
  double? get displayedMetres => _display;
  SitePoint? get sitePoint =>
      positionMetres == null ? null : path.pointAt(positionMetres!);
  double? get posteriorVariance => _position == null ? null : _variance;
  int? get timestampNanos => _stateTime;
  int? get lastDisplayNanos => _displayTime;
  int? get lastTrustedRadioNanos => _lastGoodRadio;
  double? get pendingCorrectionMetres => _stepCorrection == null
      ? _recovery?.latest
      : _bounded(_position! + _stepCorrection!.centre);
  bool get pendingLargeCorrection =>
      _stepCorrection != null || _recovery?.large == true;
  bool get relocalizing => _session != null && _position == null;
  List<double> get alternatives => [
    for (final branch in _branches) branch.metres,
  ];

  FusionDirectionPrior? directionPriorAt(int onsetNanos) {
    final prior = _directionPrior;
    return prior != null &&
            prior.radioNanos < onsetNanos &&
            onsetNanos - prior.radioNanos <= settings.maximumDirectionAgeNanos
        ? prior
        : null;
  }

  double? get uncertainty {
    if (_position == null) return null;
    var spread = 0.0;
    for (final branch in _branches) {
      spread = math.max(spread, (branch.metres - _position!).abs());
    }
    return math.min(path.lengthMeters, math.sqrt(_variance) + spread);
  }

  double get confidence {
    final error = uncertainty;
    return error == null ? 0 : (held ? 0.4 : 1) / (1 + error);
  }

  bool canInitializeFrom(FusionBleMeasurement radio) =>
      radio.reliability >=
          (settings.originQuality ?? settings.recoveryQuality) &&
      radio.variance > 0 &&
      radio.variance <= _displayVarianceLimit;

  double get _displayVarianceLimit =>
      settings.displayUncertaintyLimitMeters *
      settings.displayUncertaintyLimitMeters;

  FusionMotion motionAt(int now, {required FusionMotion sensorMotion}) {
    final step = _stepTime;
    if (step != null && now - step <= settings.motionHoldNanos) {
      return FusionMotion.walking;
    }
    return sensorMotion;
  }

  void configureStepPriority(StepPrioritySettings? next) {
    if (_stepPriority == next) return;
    if ((_stepPriority == null) != (next == null)) {
      _recovery = null;
      clearStepPrediction();
      releaseStationaryHold();
    }
    _stepPriority = next;
    _resetStepCorrection(
      next == null
          ? null
          : _position == null
          ? StepPriorityCorrectionReason.originWaiting
          : StepPriorityCorrectionReason.monitoring,
    );
  }

  void _resetStepCorrection(StepPriorityCorrectionReason? reason) {
    _stepCorrection = null;
    _completedStepCorrection = null;
    _lastStepCorrectionNanos = null;
    stepPriorityDisagreement = stepPriorityAppliedCorrection = null;
    stepPriorityCorrectionReason = reason;
  }

  /// A new foreground epoch needs its own origin. An old display may remain
  /// marked stale while that origin is acquired.
  void start(int epochNanos, {bool keepDisplay = true}) {
    if (!keepDisplay) {
      _display = null;
      _displayTime = null;
    }
    _session = epochNanos;
    _stepTime = _stateTime = _noiseTime = _usedRadio = _lastGoodRadio =
        _directionRadio = null;
    _lastDisplacedStep = _stepRunStart = _lastStepSign = null;
    _lastBleMetres = _stepRunBleAnchor = lastStepDelta = null;
    lastStepStatus = null;
    releaseStationaryHold();
    _reacquireAfterLoss = false;
    _position = predictedMetres = null;
    _branches.clear();
    _directionPrior = null;
    _recovery = null;
    _resetStepCorrection(
      _stepPriority == null ? null : StepPriorityCorrectionReason.originWaiting,
    );
    _lastRelocation = null;
    _variance = 0;
    predictionVariance = measurementVariance = processVariance = gain =
        innovation = nis = null;
    bleReliability = pdrReliability = 0;
    acceptedMeasurements = rejectedMeasurements = 0;
    held = _display != null;
    decision = FusionDecision.waitingForOrigin;
  }

  void restoreLastKnown(double metres, int now) {
    if (_display != null ||
        _position != null ||
        !metres.isFinite ||
        metres < 0 ||
        metres > path.lengthMeters) {
      return;
    }
    _display = metres;
    _displayTime = now;
    held = true;
  }

  void pause() {
    _session = null;
    _branches.clear();
    _recovery = null;
    _resetStepCorrection(
      _stepPriority == null ? null : StepPriorityCorrectionReason.paused,
    );
    releaseStationaryHold();
    held = _display != null;
    decision = FusionDecision.paused;
  }

  void tick(int now) {
    if (_session == null || _position == null) return;
    _addElapsedNoise(now);
    if (_stepCorrection case final candidate?
        when now - candidate.end > settings.radioFreshnessNanos) {
      _stepCorrection = null;
      stepPriorityCorrectionReason = StepPriorityCorrectionReason.expired;
    }
    if (_lastDisplacedStep case final step?
        when _stepPriority != null && now - step <= settings.motionHoldNanos) {
      return;
    }
    if (uncertainty! > settings.displayUncertaintyLimitMeters ||
        (_lastGoodRadio != null &&
            now - _lastGoodRadio! > settings.radioOutageNanos &&
            (_stepTime == null ||
                now - _stepTime! > settings.motionHoldNanos))) {
      held = true;
      releaseStationaryHold();
    }
  }

  void markRadioUnavailable({bool reacquire = false}) {
    bleReliability = 0;
    _recovery = null;
    if (_stepPriority != null) {
      _stepCorrection = null;
      _completedStepCorrection = null;
      stepPriorityDisagreement = stepPriorityAppliedCorrection = null;
      stepPriorityCorrectionReason = StepPriorityCorrectionReason.unavailable;
    }
    if (reacquire && _position != null) {
      _reacquireAfterLoss = true;
      releaseStationaryHold();
    }
  }

  void clearStepPrediction() {
    if (_branches.isNotEmpty && _display != null) _position = _display;
    _branches.clear();
    _stepTime = _directionRadio = _lastDisplacedStep = _stepRunStart =
        _lastStepSign = null;
    _stepRunBleAnchor = predictedMetres = lastStepDelta = null;
    _directionPrior = null;
    lastStepStatus = null;
  }

  bool predict(
    FusionDisplacement step, {
    bool immediateKnownDirection = false,
  }) {
    lastStepDelta = null;
    final stepPriority = _stepPriority != null;
    final immediate = immediateKnownDirection || stepPriority;
    final epoch = _session;
    final t = step.timestampNanos;
    final previousStep = _stepTime;
    final configuredLength = step.lengthMeters;
    if (epoch == null ||
        step.onsetNanos < epoch ||
        t < step.onsetNanos ||
        t <= (_stepTime ?? -1) ||
        (immediate ? t : step.onsetNanos) < (_stateTime ?? -1) ||
        !configuredLength.isFinite ||
        configuredLength <= 0 ||
        !step.lengthVariance.isFinite ||
        step.lengthVariance < 0 ||
        !_unit(step.stepConfidence) ||
        !_unit(step.directionConfidence)) {
      lastStepStatus = StepPredictionStatus.invalidOrDuplicate;
      return false;
    }
    _stepTime = t;
    if (_position == null || _recovery?.large == true) {
      lastStepStatus = _position == null
          ? StepPredictionStatus.awaitingBleOrigin
          : StepPredictionStatus.pendingRelocation;
      return false;
    }
    final length = stepPriority
        ? stepPriorityLengthMetres
        : math.min(
            configuredLength,
            settings.maximumSpeedMetersPerSecond *
                (t - (previousStep ?? t - settings.minimumRadioIntervalNanos)) *
                1e-9,
          );
    _addElapsedNoise(t);
    _stateTime = t;
    gain = innovation = nis = null;
    var sign = step.sign;
    final reference = step.directionEvidenceNanos;
    if (!step.orientationReliable ||
        step.directionConfidence < settings.minimumDirectionConfidence ||
        (!immediate && step.stepConfidence < 0.55) ||
        (stepPriority && reference == null) ||
        (sign != null && (sign < -1 || sign > 1)) ||
        (reference != null &&
            (reference < epoch ||
                reference >= (immediate ? t : step.onsetNanos) ||
                t - reference > settings.maximumDirectionAgeNanos))) {
      sign = null;
    }
    if (sign != null && reference != null) {
      _directionRadio = math.max(_directionRadio ?? 0, reference);
    }
    pdrReliability =
        step.stepConfidence *
        (sign == null ? 0.35 : step.directionConfidence) *
        (step.gyroAvailable ? 1 : 0.82) *
        (step.orientationReliable ? 1 : 0.5) /
        (1 + math.sqrt(step.lengthVariance));
    final q =
        math.max(settings.varianceFloor / 4, step.lengthVariance) +
        length * length * (1 - pdrReliability) * (sign == null ? 0.40 : 0.30);
    processVariance = q;
    _variance = _boundedVariance(_variance + q);
    predictionVariance = _variance;
    if (stepPriority) {
      _applyStepPriorityPrediction(sign, t);
      return true;
    }
    final previousPosition = _position!;
    // Previously unresolved steps have no committed displacement. The first
    // step with observable direction starts from the last committed position.
    if (immediateKnownDirection && sign != null) _branches.clear();
    if (sign == null && _branches.isEmpty) {
      _branches.addAll([
        for (final direction in [-1, 0, 1])
          (sign: direction, metres: _bounded(_position! + direction * length)),
      ]);
    } else if (_branches.isNotEmpty) {
      for (var i = 0; i < _branches.length; i++) {
        final branch = _branches[i];
        _branches[i] = (
          sign: branch.sign,
          metres: _bounded(branch.metres + (sign ?? branch.sign) * length),
        );
      }
    } else {
      _position = _bounded(_position! + sign! * length);
    }
    predictedMetres = positionMetres;
    if (_branches.isNotEmpty) {
      held = true;
      decision = FusionDecision.ambiguousStep;
      lastStepStatus = StepPredictionStatus.directionUncertain;
    } else if (uncertainty! > settings.displayUncertaintyLimitMeters ||
        (!immediateKnownDirection && pdrReliability < 0.34)) {
      held = true;
      decision = FusionDecision.uncertainPrediction;
      lastStepStatus = StepPredictionStatus.positionUncertain;
    } else {
      _publish(_position!, t);
      lastStepDelta = _position! - previousPosition;
      lastStepStatus = lastStepDelta != 0
          ? StepPredictionStatus.applied
          : sign == 0
          ? StepPredictionStatus.noAlongCorridorMotion
          : StepPredictionStatus.corridorBoundary;
      if (immediateKnownDirection && lastStepDelta != 0) {
        releaseStationaryHold();
        final last = _lastDisplacedStep;
        if (last == null ||
            t - last > settings.motionHoldNanos ||
            sign != _lastStepSign) {
          _stepRunStart = t;
          _stepRunBleAnchor = _lastBleMetres;
        }
        _lastDisplacedStep = t;
        _lastStepSign = sign;
      }
      decision = FusionDecision.predicted;
    }
    return true;
  }

  void _applyStepPriorityPrediction(int? sign, int time) {
    if (sign == null || sign == 0) {
      lastStepStatus = sign == null
          ? StepPredictionStatus.directionUncertain
          : StepPredictionStatus.noAlongCorridorMotion;
      if (sign == 0) lastStepDelta = 0;
      decision = sign == null
          ? FusionDecision.ambiguousStep
          : FusionDecision.stationaryHold;
      return;
    }
    final previous = _position!;
    final next = _bounded(previous + sign * stepPriorityLengthMetres);
    _position = predictedMetres = next;
    lastStepDelta = next - previous;
    lastStepStatus = next == previous
        ? StepPredictionStatus.corridorBoundary
        : StepPredictionStatus.applied;
    if (next != previous) {
      _lastDisplacedStep = time;
      releaseStationaryHold();
      _display = next;
      _displayTime = time;
      held = false;
    }
    decision = FusionDecision.predicted;
  }

  FusionDecision observe(
    FusionBleMeasurement radio, {
    required int nowNanos,
    FusionMotion motion = FusionMotion.unknown,
    bool unfilteredRadio = false,
    bool stationaryPositionHold = false,
    int correctionContributors = 0,
  }) {
    final epoch = _session;
    final end = radio.newestNanos;
    final oldest = radio.oldestNanos;
    final priorRound = _usedRadio;
    final priority = _stepPriority;
    if (priority != null) {
      stepPriorityAppliedCorrection = null;
      _completedStepCorrection = null;
    }
    if (epoch == null ||
        oldest < epoch ||
        end < oldest ||
        end > nowNanos ||
        nowNanos - oldest > settings.radioFreshnessNanos ||
        end < (_stateTime ?? -1)) {
      if (priority != null) {
        stepPriorityCorrectionReason = StepPriorityCorrectionReason.expired;
      }
      return decision = FusionDecision.oldEvent;
    }
    if ((priorRound != null &&
            ((!settings.validateOrigin && oldest <= priorRound) ||
                end - priorRound <
                    (unfilteredRadio
                        ? 1
                        : settings.minimumRadioIntervalNanos))) ||
        (settings.validateOrigin ? end : oldest) <= (_directionRadio ?? -1) ||
        (!settings.validateOrigin && oldest < (_stepTime ?? -1))) {
      if (priority != null) {
        stepPriorityCorrectionReason = StepPriorityCorrectionReason.dependent;
      }
      return decision = FusionDecision.dependentRound;
    }
    gain = innovation = nis = null;
    _usedRadio = end;
    bleReliability = _unit(radio.reliability) ? radio.reliability : 0;
    if (!radio.metres.isFinite ||
        radio.metres < 0 ||
        radio.metres > path.lengthMeters ||
        !radio.variance.isFinite ||
        radio.variance <= 0 ||
        bleReliability < settings.minimumRadioQuality) {
      rejectedMeasurements++;
      _recovery = null;
      if (priority != null) {
        _stepCorrection = null;
        stepPriorityDisagreement = null;
        stepPriorityCorrectionReason = StepPriorityCorrectionReason.weak;
      }
      return decision = FusionDecision.weakRadio;
    }
    if (priority != null) {
      return _observeStepPriority(
        radio,
        priority,
        correctionContributors,
        motion,
      );
    }
    if (!stationaryPositionHold) _reacquireAfterLoss = false;
    final recoveringRadio =
        _reacquireAfterLoss ||
        (_lastGoodRadio != null &&
            end - _lastGoodRadio! > settings.radioOutageNanos);
    if (stationaryPositionHold &&
        _position != null &&
        _display != null &&
        !held &&
        !recoveringRadio &&
        _recovery?.large != true &&
        _branches.isEmpty) {
      final currentMotion = motionAt(end, sensorMotion: motion);
      if (currentMotion == FusionMotion.stationary ||
          (_stationaryPositionHeld && currentMotion != FusionMotion.walking)) {
        _stationaryPositionHeld = true;
        _lastGoodRadio = end;
        _recovery = null;
        _addElapsedNoise(end);
        final deadband = settings.stationaryDeadbandMeters;
        _variance = math.min(_variance, radio.variance + deadband * deadband);
        return decision = FusionDecision.stationaryHold;
      }
    }
    releaseStationaryHold();
    final anchor = _stepRunBleAnchor;
    final lastDisplacement = _lastDisplacedStep;
    final predicted = _position;
    if (anchor != null &&
        lastDisplacement != null &&
        predicted != null &&
        (radio.metres - anchor).abs() <= settings.stationaryDeadbandMeters &&
        (radio.metres - predicted) * _lastStepSign! < 0 &&
        (end - _stepRunStart! < 1200000000 ||
            (oldest <= lastDisplacement &&
                end - lastDisplacement < 250000000))) {
      return decision = FusionDecision.radioLaggingStep;
    }
    if (unfilteredRadio) {
      if (!canInitializeFrom(radio)) return decision = FusionDecision.weakRadio;
      final initial = _position == null;
      measurementVariance = radio.variance;
      _acceptOrigin(radio.metres, radio.variance, end);
      return decision = initial
          ? FusionDecision.initialized
          : FusionDecision.corrected;
    }
    final correlation = priorRound == null
        ? 1.0
        : 1 +
              2 *
                  math.exp(
                    -(end - priorRound) / settings.radioCorrelationNanos,
                  );
    final r = _boundedVariance(radio.variance * correlation);
    measurementVariance = r;
    if (_position == null) {
      if (settings.validateOrigin) {
        if (!canInitializeFrom(radio)) {
          _recovery = null;
          return decision = FusionDecision.weakRadio;
        }
        // These rounds confirm the place. There is no earlier estimated state
        // to correct, and repeated packets do not reduce this model's variance.
        if (!_confirmRecovery(radio, radio.variance, null, initial: true)) {
          return decision = FusionDecision.recoveryPending;
        }
        return decision = FusionDecision.initialized;
      }
      _acceptOrigin(radio.metres, r, end);
      return decision = FusionDecision.initialized;
    }
    _addElapsedNoise(end);
    predictionVariance = _variance;
    final innovationVariance = _variance + r;
    var prior = _position!;
    var hasSeparatedDirection = _branches.isEmpty;
    var branchScoreGap = 0.0;
    if (_branches.isNotEmpty) {
      prior = _branches.first.metres;
      for (final branch in _branches) {
        if ((radio.metres - branch.metres).abs() <
            (radio.metres - prior).abs()) {
          prior = branch.metres;
        }
      }
      final best = (radio.metres - prior).abs();
      var next = double.infinity;
      for (final branch in _branches) {
        if ((branch.metres - prior).abs() > 1e-8) {
          next = math.min(next, (radio.metres - branch.metres).abs());
        }
      }
      branchScoreGap = (next * next - best * best) / innovationVariance;
      hasSeparatedDirection =
          next - best >= settings.branchSeparationMeters &&
          branchScoreGap >= settings.branchScoreMargin;
    }
    final residual = radio.metres - prior;
    final largeChange =
        residual.abs() > settings.innovationLimitMeters ||
        (_display != null &&
            (radio.metres - _display!).abs() > settings.innovationLimitMeters &&
            !hasSeparatedDirection);
    innovation = residual;
    final score = residual * residual / innovationVariance;
    nis = score;
    final stationary =
        (motionAt(end, sensorMotion: motion) != FusionMotion.walking ||
            (settings.validateOrigin &&
                motion == FusionMotion.stationary &&
                (lastDisplacement == null ||
                    end - lastDisplacement > settings.motionHoldNanos))) &&
        _branches.isEmpty;
    if (!recoveringRadio &&
        stationary &&
        residual.abs() <= settings.stationaryDeadbandMeters) {
      _lastGoodRadio = end;
      _lastBleMetres = radio.metres;
      _recovery = null;
      final deadband = settings.stationaryDeadbandMeters;
      _variance = math.min(_variance, r + deadband * deadband);
      if (held &&
          _variance <=
              settings.displayUncertaintyLimitMeters *
                  settings.displayUncertaintyLimitMeters) {
        _publish(_position!, end);
      }
      return decision = FusionDecision.stationaryHold;
    }

    if (recoveringRadio ||
        largeChange ||
        score > settings.nisThreshold ||
        stationary ||
        !hasSeparatedDirection) {
      final recovered = _confirmRecovery(
        radio,
        r,
        stationary || _branches.isNotEmpty ? null : prior,
        large: largeChange || (settings.validateOrigin && recoveringRadio),
      );
      if (recovered) return decision = FusionDecision.recovered;
      rejectedMeasurements++;
      if (score > settings.nisThreshold && (_recovery?.count ?? 0) <= 1) {
        return decision = FusionDecision.innovationRejected;
      }
      return decision = !hasSeparatedDirection
          ? FusionDecision.ambiguousStep
          : FusionDecision.recoveryPending;
    }
    final resolved = _branches.isNotEmpty;
    if (resolved) {
      int? sign;
      var matching = 0;
      for (final branch in _branches) {
        if ((branch.metres - prior).abs() <= 1e-8) {
          sign = branch.sign;
          matching++;
        }
      }
      _directionPrior = matching == 1
          ? (
              sign: sign!,
              radioNanos: end,
              confidence:
                  (0.54 + 0.26 * math.min(1.0, branchScoreGap)) *
                  (0.8 + 0.2 * bleReliability),
            )
          : null;
    }
    // One residual and gain select/correct the radio-compatible branch.
    final k = _variance / innovationVariance;
    gain = k;
    final corrected = prior + k * residual;
    final elapsed = math.max(0, end - (_displayTime ?? end)) * 1e-9;
    final maxTravel = settings.maximumSpeedMetersPerSecond.isFinite
        ? settings.maximumSpeedMetersPerSecond * elapsed
        : double.infinity;
    _position = _bounded(
      _display == null
          ? corrected
          : corrected.clamp(_display! - maxTravel, _display! + maxTravel),
    );
    _variance = _boundedVariance((1 - k) * _variance);
    _stateTime = _lastGoodRadio = end;
    _lastBleMetres = radio.metres;
    _recovery = null;
    _branches.clear();
    acceptedMeasurements++;
    _publish(_position!, end);
    return decision = resolved
        ? FusionDecision.directionResolved
        : FusionDecision.corrected;
  }

  FusionDecision _observeStepPriority(
    FusionBleMeasurement radio,
    StepPrioritySettings priority,
    int contributors,
    FusionMotion motion,
  ) {
    final end = radio.newestNanos;
    final position = _position;
    if (position == null) {
      if (!canInitializeFrom(radio)) {
        _recovery = null;
        stepPriorityCorrectionReason = StepPriorityCorrectionReason.weak;
        return decision = FusionDecision.weakRadio;
      }
      if (_recovery case final pending? when radio.oldestNanos <= pending.end) {
        stepPriorityCorrectionReason = StepPriorityCorrectionReason.dependent;
        return decision = FusionDecision.dependentRound;
      }
      final established = _confirmRecovery(
        radio,
        radio.variance,
        null,
        initial: true,
      );
      stepPriorityCorrectionReason = established
          ? StepPriorityCorrectionReason.originAccepted
          : StepPriorityCorrectionReason.originWaiting;
      return decision = established
          ? FusionDecision.initialized
          : FusionDecision.recoveryPending;
    }

    final residual = radio.metres - position;
    stepPriorityDisagreement = innovation = residual;
    measurementVariance = radio.variance;
    _addElapsedNoise(end);
    final lastStep = _lastDisplacedStep;
    _stationaryPositionHeld =
        motion != FusionMotion.walking &&
        (lastStep == null || end - lastStep > settings.motionHoldNanos);
    if (residual.abs() < priority.disagreementMetres) {
      _stepCorrection = null;
      stepPriorityCorrectionReason =
          StepPriorityCorrectionReason.belowThreshold;
      if (canInitializeFrom(radio)) {
        _lastGoodRadio = end;
        _variance = math.min(_variance, radio.variance + residual * residual);
        // Leave the position and the latest published step timestamp intact.
        if (_variance <= _displayVarianceLimit) held = false;
      }
      return decision = FusionDecision.stationaryHold;
    }
    if (!canInitializeFrom(radio) ||
        radio.reliability < settings.recoveryQuality) {
      _stepCorrection = null;
      stepPriorityCorrectionReason = StepPriorityCorrectionReason.weak;
      return decision = FusionDecision.weakRadio;
    }
    if (contributors < 2) {
      _stepCorrection = null;
      stepPriorityCorrectionReason =
          StepPriorityCorrectionReason.insufficientBeacons;
      return decision = FusionDecision.weakRadio;
    }
    if (_lastStepCorrectionNanos case final prior?
        when end - prior < settings.recoveryCooldownNanos) {
      stepPriorityCorrectionReason = StepPriorityCorrectionReason.cooldown;
      return decision = FusionDecision.recoveryPending;
    }
    _lastGoodRadio = end;
    var candidate = _stepCorrection;
    if (candidate != null && radio.oldestNanos <= candidate.end) {
      stepPriorityCorrectionReason = StepPriorityCorrectionReason.dependent;
      return decision = FusionDecision.dependentRound;
    }
    if (candidate == null ||
        end - candidate.end > settings.radioFreshnessNanos ||
        residual.sign != candidate.centre.sign ||
        (residual - candidate.first).abs() > priority.agreementMetres ||
        (residual - candidate.centre).abs() > priority.agreementMetres) {
      stepPriorityCorrectionReason = candidate == null
          ? StepPriorityCorrectionReason.newDisagreement
          : StepPriorityCorrectionReason.changedDisagreement;
      _stepCorrection = _Recovery(residual, end, true, true, radio.metres);
      return decision = FusionDecision.recoveryPending;
    }

    candidate.count++;
    candidate.centre += (residual - candidate.centre) / candidate.count;
    candidate.end = end;
    if (candidate.count < math.max(3, settings.recoveryRounds) ||
        end - candidate.start < priority.validationNanos) {
      stepPriorityCorrectionReason = StepPriorityCorrectionReason.validating;
      return decision = FusionDecision.recoveryPending;
    }
    final target = _bounded(position + candidate.centre);
    _completedStepCorrection = (
      rounds: candidate.count,
      span: end - candidate.start,
    );
    stepPriorityAppliedCorrection = target - position;
    stepPriorityCorrectionReason = StepPriorityCorrectionReason.corrected;
    _lastStepCorrectionNanos = end;
    _stepCorrection = null;
    releaseStationaryHold();
    _acceptOrigin(target, radio.variance, end);
    return decision = FusionDecision.recovered;
  }

  bool _confirmRecovery(
    FusionBleMeasurement radio,
    double variance,
    double? movingBase, {
    bool initial = false,
    bool large = false,
  }) {
    final end = radio.newestNanos;
    if ((!initial && radio.reliability < settings.recoveryQuality) ||
        (large &&
            _lastRelocation != null &&
            end - _lastRelocation! < settings.recoveryCooldownNanos)) {
      _recovery = null;
      return false;
    }
    if (large && _display != null) held = true;
    if (large) movingBase = null;
    final sample = radio.metres - (movingBase ?? 0);
    final relative = movingBase != null;
    var candidate = _recovery;
    if (candidate == null ||
        candidate.relative != relative ||
        (sample - candidate.centre).abs() > settings.recoveryRadiusMeters ||
        candidate.large != large ||
        end - candidate.end > settings.radioFreshnessNanos) {
      candidate = _recovery = _Recovery(
        sample,
        end,
        relative,
        large,
        radio.metres,
      );
    } else {
      candidate.count++;
      candidate.centre += (sample - candidate.centre) / candidate.count;
      candidate.end = end;
      candidate.latest = radio.metres;
    }
    if (candidate.count < settings.recoveryRounds ||
        (initial || large) &&
            end - candidate.start < settings.recoveryDurationNanos) {
      return false;
    }
    var target = (movingBase ?? 0) + candidate.centre;
    if (initial &&
        _display != null &&
        (target - _display!).abs() <= settings.stationaryDeadbandMeters) {
      target = _display!;
    }
    if (initial || large) _lastRelocation = end;
    measurementVariance = variance;
    _acceptOrigin(target, variance, end);
    return true;
  }

  void _acceptOrigin(double metres, double variance, int timestamp) {
    _position = _bounded(metres);
    _variance = _boundedVariance(variance);
    _stateTime = _lastGoodRadio = timestamp;
    _reacquireAfterLoss = false;
    _lastBleMetres = metres;
    _noiseTime = math.max(_noiseTime ?? timestamp, timestamp);
    _branches.clear();
    _directionPrior = null;
    _recovery = null;
    acceptedMeasurements++;
    _publish(_position!, timestamp);
  }

  void _publish(double metres, int timestamp) {
    if (uncertainty! > settings.displayUncertaintyLimitMeters) {
      held = true;
      return;
    }
    _display = metres;
    _displayTime = timestamp;
    held = false;
  }

  void _addElapsedNoise(int now) {
    final previous = _noiseTime;
    if (previous == null || now <= previous) return;
    final gapStart = math.max(
      previous,
      (_lastGoodRadio ?? now) + settings.radioFreshnessNanos,
    );
    final q =
        (now - previous) * 1e-9 * settings.intervalNoisePerSecond +
        math.max(0, now - gapStart) * 1e-9 * settings.outageNoisePerSecond;
    _variance = _boundedVariance(_variance + q);
    _noiseTime = now;
  }

  bool _unit(double value) => value.isFinite && value >= 0 && value <= 1;
  double _bounded(double metres) => metres.clamp(0.0, path.lengthMeters);
  double _boundedVariance(double value) => value.clamp(
    settings.varianceFloor,
    math.max(9.0, path.lengthMeters * path.lengthMeters),
  );
}

final class _Recovery {
  _Recovery(this.centre, this.end, this.relative, this.large, this.latest)
    : start = end,
      first = centre;
  double centre;
  double latest;
  int end;
  final int start;
  final double first;
  final bool relative, large;
  int count = 1;
}
