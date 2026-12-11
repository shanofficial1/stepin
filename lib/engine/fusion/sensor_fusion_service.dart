import 'dart:math' as math;

import '../../domain/path_segment.dart';

enum FusionMotion { unknown, stationary, walking }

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
  oldEvent,
  paused,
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
    this.minimumRadioQuality = 0.22,
    this.intervalNoisePerSecond = 0.025,
    this.outageNoisePerSecond = 0.14,
    this.varianceFloor = 0.04,
    this.displayUncertaintyLimitMeters = 2.4,
  });

  final double nisThreshold, stationaryDeadbandMeters, branchSeparationMeters;
  final double branchScoreMargin;
  final double recoveryRadiusMeters, recoveryQuality, minimumRadioQuality;
  final double intervalNoisePerSecond, outageNoisePerSecond, varianceFloor;
  final double displayUncertaintyLimitMeters;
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
  int? _displayTime;
  FusionDirectionPrior? _directionPrior;
  double? _position;
  double? _display;
  final _branches = <_Branch>[];
  _Recovery? _recovery;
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

  FusionMotion motionAt(int now, {required FusionMotion sensorMotion}) {
    final step = _stepTime;
    if (step != null && now - step <= settings.motionHoldNanos) {
      return FusionMotion.walking;
    }
    return sensorMotion;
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
    _position = predictedMetres = null;
    _branches.clear();
    _directionPrior = null;
    _recovery = null;
    _variance = 0;
    predictionVariance = measurementVariance = processVariance = gain =
        innovation = nis = null;
    bleReliability = pdrReliability = 0;
    acceptedMeasurements = rejectedMeasurements = 0;
    held = _display != null;
    decision = FusionDecision.waitingForOrigin;
  }

  void pause() {
    _session = null;
    _branches.clear();
    _recovery = null;
    held = _display != null;
    decision = FusionDecision.paused;
  }

  void tick(int now) {
    if (_session == null || _position == null) return;
    _addElapsedNoise(now);
    if (uncertainty! > settings.displayUncertaintyLimitMeters ||
        (_lastGoodRadio != null &&
            now - _lastGoodRadio! > settings.radioOutageNanos &&
            (_stepTime == null ||
                now - _stepTime! > settings.motionHoldNanos))) {
      held = true;
    }
  }

  void markRadioUnavailable() {
    bleReliability = 0;
    _recovery = null;
  }

  bool predict(FusionDisplacement step) {
    final epoch = _session;
    final t = step.timestampNanos;
    final length = step.lengthMeters;
    if (epoch == null ||
        step.onsetNanos < epoch ||
        t < step.onsetNanos ||
        t <= (_stepTime ?? -1) ||
        step.onsetNanos < (_stateTime ?? -1) ||
        !length.isFinite ||
        length <= 0 ||
        !step.lengthVariance.isFinite ||
        step.lengthVariance < 0 ||
        !_unit(step.stepConfidence) ||
        !_unit(step.directionConfidence)) {
      return false;
    }
    _stepTime = t;
    if (_position == null) return false;
    _addElapsedNoise(t);
    _stateTime = t;
    gain = innovation = nis = null;
    var sign = step.sign;
    final reference = step.directionEvidenceNanos;
    if (!step.orientationReliable ||
        step.directionConfidence < 0.45 ||
        step.stepConfidence < 0.55 ||
        (sign != null && (sign < -1 || sign > 1)) ||
        (reference != null &&
            (reference < epoch ||
                reference >= step.onsetNanos ||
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
    } else if (uncertainty! > settings.displayUncertaintyLimitMeters ||
        pdrReliability < 0.34) {
      held = true;
      decision = FusionDecision.uncertainPrediction;
    } else {
      _publish(_position!, t);
      decision = FusionDecision.predicted;
    }
    return true;
  }

  FusionDecision observe(
    FusionBleMeasurement radio, {
    required int nowNanos,
    FusionMotion motion = FusionMotion.unknown,
  }) {
    final epoch = _session;
    final end = radio.newestNanos;
    final oldest = radio.oldestNanos;
    final priorRound = _usedRadio;
    if (epoch == null ||
        oldest < epoch ||
        end < oldest ||
        end > nowNanos ||
        nowNanos - oldest > settings.radioFreshnessNanos ||
        end < (_stateTime ?? -1)) {
      return decision = FusionDecision.oldEvent;
    }
    if ((priorRound != null &&
            (oldest <= priorRound ||
                end - priorRound < settings.minimumRadioIntervalNanos)) ||
        oldest <= (_directionRadio ?? -1) ||
        oldest < (_stepTime ?? -1)) {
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
      return decision = FusionDecision.weakRadio;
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
    innovation = residual;
    final score = residual * residual / innovationVariance;
    nis = score;
    final recoveringRadio =
        _lastGoodRadio != null &&
        end - _lastGoodRadio! > settings.radioOutageNanos;
    final stationary =
        motionAt(end, sensorMotion: motion) != FusionMotion.walking &&
        _branches.isEmpty;
    if (!recoveringRadio &&
        stationary &&
        residual.abs() <= settings.stationaryDeadbandMeters) {
      _lastGoodRadio = end;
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
        score > settings.nisThreshold ||
        stationary ||
        !hasSeparatedDirection) {
      final recovered = _confirmRecovery(
        radio,
        r,
        stationary || _branches.isNotEmpty ? null : prior,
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
    _position = _bounded(prior + k * residual);
    _variance = _boundedVariance((1 - k) * _variance);
    _stateTime = _lastGoodRadio = end;
    _recovery = null;
    _branches.clear();
    acceptedMeasurements++;
    _publish(_position!, end);
    return decision = resolved
        ? FusionDecision.directionResolved
        : FusionDecision.corrected;
  }

  bool _confirmRecovery(
    FusionBleMeasurement radio,
    double variance,
    double? movingBase,
  ) {
    if (radio.reliability < settings.recoveryQuality) {
      _recovery = null;
      return false;
    }
    final end = radio.newestNanos;
    final sample = radio.metres - (movingBase ?? 0);
    final relative = movingBase != null;
    var candidate = _recovery;
    if (candidate == null ||
        candidate.relative != relative ||
        (sample - candidate.centre).abs() > settings.recoveryRadiusMeters ||
        end - candidate.end > settings.radioFreshnessNanos) {
      candidate = _recovery = _Recovery(sample, end, relative);
    } else {
      candidate.count++;
      candidate.centre += (sample - candidate.centre) / candidate.count;
      candidate.end = end;
    }
    if (candidate.count < settings.recoveryRounds) return false;
    _acceptOrigin((movingBase ?? 0) + candidate.centre, variance, end);
    return true;
  }

  void _acceptOrigin(double metres, double variance, int timestamp) {
    _position = _bounded(metres);
    _variance = _boundedVariance(variance);
    _stateTime = _lastGoodRadio = timestamp;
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
  _Recovery(this.centre, this.end, this.relative);
  double centre;
  int end;
  final bool relative;
  int count = 1;
}
