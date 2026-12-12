part of 'step_detector.dart';

enum Revision4MotionContext {
  quiet,
  translation,
  wristRotation,
  wristOscillation,
  mixed,
}

enum Revision4CandidateSignal {
  worldVertical,
  horizontalMagnitude,
  linearMagnitude,
  compensatedVertical,
}

typedef Revision4Evidence = ({
  Revision4MotionContext context,
  double? fitExplained,
  double? leverMetres,
  double? leverChange,
  double? dominantAxisShare,
  double? angularRms,
  double gyroCoverage,
  double? angularAccelerationRms,
  double? angularCorrelation,
  double? fastCorrelation,
  double? slowCorrelation,
  double? residualRatio,
  double residualRms,
  double horizontalRms,
});

/// An opt-in detector consuming the same validated, causal IMU join as R2.
final class Revision4StepDetector {
  Revision4StepDetector(this._source);

  static const technicalName =
      'Context-Aware Multi-Axis Adaptive Step Detector with Wrist-Motion Compensation';
  static const _smoothing = .090;
  static const _baseline = .46;
  static const _minimumPeak = .46;
  static const _minimumAmplitude = .85;
  static const _minRefractory = 320000000;
  static const _minimalDip = .16;
  static const _maximumRise = 1120000000;
  static const _minimumRise = 40000000;
  static const _maxAfterPeak = 200000000;
  static const _maximumOpenNanos = 1400000000;
  static const _minimumConfidence = .60;
  static const historyCapacity = 64;
  static const _peakCap = 8.5;

  static const thresholds = <String, Object>{
    'smoothingSeconds': _smoothing,
    'baselineSeconds': _baseline,
    'minimumPeak': _minimumPeak,
    'minimumAmplitude': _minimumAmplitude,
    'minimumReturn': _minimalDip,
    'minimumRiseNanos': _minimumRise,
    'maximumRiseNanos': _maximumRise,
    'minimumRefractoryNanos': _minRefractory,
    'maximumAfterPeakNanos': _maxAfterPeak,
    'maximumCandidateOpenNanos': _maximumOpenNanos,
    'minimumConfidence': _minimumConfidence,
    'maximumPeak': _peakCap,
    'candidateSignal': 'compensatedVertical',
    'historyCapacity': historyCapacity,
    'contextUpdateNanos': _Revision4Context.updateNanos,
    'wristFitSeconds': _Revision4Context.fitSeconds,
    'maxWristLeverMetres': _Revision4Context.maxLever,
    'maxGyroAgeNanos': _Revision4Context.maxGyroAge,
  };

  final Revision4CandidateSignal _source;
  final _context = _Revision4Context();
  _Revision4Peak? _pending;
  int? _lastStep, _valleyTime;
  double? _cadence;
  double _trough = 0, _low = 0, _base = 0, _noise = 0;
  double get signal => _low - _base;
  double get threshold =>
      _pending?.threshold ??
      math.max(_minimumAmplitude, (_noise * 1.55).clamp(0.0, 1.65));

  StepDecision? add({
    required int time,
    required int delta,
    required double vertical,
    required double horizontal,
    required RotationQuaternion? orientation,
    required Vector3? deviceLinear,
    required MotionSample? gyro,
    required int nextId,
  }) {
    final dt = delta * 1e-9;
    final observation = _context.observe(
      time,
      dt,
      vertical,
      horizontal,
      orientation,
      deviceLinear,
      gyro,
    );
    final chosen = switch (_source) {
      Revision4CandidateSignal.worldVertical => vertical,
      Revision4CandidateSignal.horizontalMagnitude => horizontal,
      Revision4CandidateSignal.linearMagnitude => math.sqrt(
        vertical * vertical + horizontal * horizontal,
      ),
      Revision4CandidateSignal.compensatedVertical => observation.up,
    };
    if (_valleyTime == null) {
      _base = _low = chosen;
      _valleyTime = time;
    }
    _low += _gain4(dt, _smoothing) * (chosen - _low);
    _base += _gain4(dt, _baseline) * (_low - _base);
    final value = signal;
    _noise += _gain4(dt, 1.15) * (value.abs().clamp(0.0, 2.5) - _noise);

    final candidate = _pending;
    if (candidate == null) {
      if (value < _trough || time - _valleyTime! > _maximumRise) {
        _trough = math.min(value, 0);
        _valleyTime = time;
      }
      if (value >= _minimumPeak * .69 && value - _trough >= threshold * .57) {
        _pending = _Revision4Peak(
          nextId,
          _valleyTime!,
          _trough,
          threshold,
          time,
          value,
        );
        _pending!.add(time, dt, value, observation.horizontal);
      }
      return null;
    }

    candidate.add(time, dt, value, observation.horizontal);
    final expired = time - candidate.opened >= _maximumOpenNanos;
    final elapsed = time - candidate.peakTime;
    final drop = math.max(_minimalDip, candidate.amplitude * .29);
    if (!expired &&
        (elapsed < 38000000 ||
            (candidate.peak - value < drop && elapsed < _maxAfterPeak))) {
      return null;
    }
    _pending = null;
    _trough = math.min(0, value);
    _valleyTime = time;
    final context = _context.evidence(observation.horizontal);
    if (expired) {
      return candidate.decision(
        time,
        StepReason.duration,
        StepClosure.maximumDuration,
        0,
        context,
        null,
      );
    }
    return _decide(time, candidate, context);
  }

  StepDecision _decide(
    int time,
    _Revision4Peak peak,
    Revision4Evidence context,
  ) {
    final interval = _lastStep == null ? null : peak.peakTime - _lastStep!;
    if (interval != null && interval > 2200000000) _cadence = null;
    final spacing = math.max(
      _minRefractory.toDouble(),
      ((_cadence ?? 0) * .45).clamp(0, 450000000),
    );
    final rise = peak.peakTime - peak.start;
    final balance = -peak.valley / math.max(.001, peak.amplitude);
    final horizontal = peak.horizontalRms;
    final multiAxisSupport = peak.peak >= 1.05 && horizontal >= .45;
    final confidence =
        (.47 +
                .19 * _ramp4(peak.amplitude / peak.threshold, 1, 2.3) +
                .14 *
                    math.max(
                      _ramp4(balance, .07, .34),
                      _ramp4(horizontal, .45, 1.45),
                    ) +
                .13 * _ramp4(peak.peak, .40, 1.30) +
                .07 * _ramp4(peak.positiveSeconds, .04, .14))
            .clamp(0.0, 1.0);
    final angularRate = context.angularRms ?? 0;
    final angularAcceleration = context.angularAccelerationRms ?? 0;
    final stronglyRepeating =
        (context.angularCorrelation ?? 0) >= .72 ||
        (context.fastCorrelation ?? 0) >= .78;
    final independentPulse =
        peak.peak >=
            math.max(
              1.25,
              (angularRate >= 4 ? .44 : .86) * context.residualRms,
            ) &&
        peak.positiveSeconds >= (stronglyRepeating ? .15 : .095) &&
        rise >= 100000000 &&
        (balance >= .14 || multiAxisSupport);
    final strongRotationPulse =
        independentPulse &&
        (context.dominantAxisShare ?? 0) < .92 &&
        (context.residualRatio ?? 0) > .62;
    final (reason, failure) = switch (context.context) {
      _ when interval != null && interval < spacing => (
        StepReason.duplicateImpact,
        StepValidationFailure.duplicateImpact,
      ),
      _ when rise < _minimumRise || rise > _maximumRise => (
        StepReason.waveform,
        StepValidationFailure.valleyToPeakTime,
      ),
      _ when peak.peak < _minimumPeak || peak.amplitude < peak.threshold => (
        StepReason.weakAmplitude,
        StepValidationFailure.insufficientAmplitude,
      ),
      _ when peak.peak > _peakCap => (
        StepReason.accelerationEnergy,
        StepValidationFailure.excessivePeak,
      ),
      _ when peak.positiveSeconds < .055 => (
        StepReason.duration,
        StepValidationFailure.positiveLobeDuration,
      ),
      _ when balance < .12 && !multiAxisSupport => (
        StepReason.waveform,
        StepValidationFailure.lobeBalance,
      ),
      _
          when context.fitExplained == null &&
              angularAcceleration >= 22 &&
              (balance < .17 || peak.peak < .90) =>
        (StepReason.rotationDominant, StepValidationFailure.rotationDominance),
      _
          when peak.peak < .68 &&
              ((angularRate >= 1.2 &&
                      angularAcceleration >= 25 &&
                      peak.peak < .46 * context.residualRms) ||
                  (angularRate >= .36 && (context.fitExplained ?? 0) >= .48)) =>
        (
          StepReason.oscillatoryHandling,
          StepValidationFailure.oscillatoryHandling,
        ),
      Revision4MotionContext.wristRotation when !strongRotationPulse => (
        StepReason.rotationDominant,
        StepValidationFailure.rotationDominance,
      ),
      Revision4MotionContext.wristOscillation when !independentPulse => (
        StepReason.oscillatoryHandling,
        StepValidationFailure.oscillatoryHandling,
      ),
      _ when confidence < _minimumConfidence => (
        StepReason.handlingMotion,
        StepValidationFailure.insufficientConfidence,
      ),
      _ => (StepReason.validatedCycle, null),
    };
    if (failure == null) {
      if (interval != null && interval <= 1700000000 && confidence >= .73) {
        _cadence = _cadence == null
            ? interval.toDouble()
            : .8 * _cadence! + .2 * interval;
      }
      _lastStep = peak.peakTime;
    }
    return peak.decision(
      time,
      reason,
      StepClosure.peakReturn,
      confidence,
      context,
      failure,
    );
  }

  StepDecision? interrupt(int time, StepReason reason, StepClosure closure) {
    final candidate = _pending;
    final outcome = candidate?.decision(time, reason, closure, 0, null, null);
    _pending = null;
    _lastStep = _valleyTime = null;
    _cadence = null;
    _trough = _low = _base = _noise = 0;
    _context.reset();
    return outcome;
  }
}

final class _Revision4Peak {
  _Revision4Peak(
    this.id,
    this.start,
    this.valley,
    this.threshold,
    this.opened,
    this.peak,
  ) : peakTime = opened;
  final int id, start, opened;
  final double valley, threshold;
  int peakTime;
  double peak;
  double positiveSeconds = 0,
      totalSeconds = 0,
      verticalEnergy = 0,
      horizontalEnergy = 0;
  double get amplitude => peak - valley;
  double get horizontalRms => math.sqrt(horizontalEnergy / totalSeconds);

  void add(int time, double dt, double value, double horizontal) {
    if (value > peak) {
      peak = value;
      peakTime = time;
    }
    if (value > 0) positiveSeconds += dt;
    totalSeconds += dt;
    verticalEnergy += value * value * dt;
    horizontalEnergy += horizontal * horizontal * dt;
  }

  StepDecision decision(
    int time,
    StepReason reason,
    StepClosure closure,
    double confidence,
    Revision4Evidence? context,
    StepValidationFailure? failure,
  ) => StepDecision(
    outcome: reason == StepReason.validatedCycle
        ? StepOutcome.accepted
        : StepOutcome.rejected,
    reason: reason,
    timestampNanos: peakTime,
    decisionNanos: math.max(time, peakTime),
    amplitude: amplitude,
    durationNanos: math.max(time, peakTime) - start,
    confidence: confidence,
    verticalRms: math.sqrt(verticalEnergy / totalSeconds),
    horizontalRms: horizontalRms,
    gyroscopeEnergy: context?.angularRms == null
        ? null
        : context!.angularRms! * context.angularRms!,
    threshold: threshold,
    candidateId: id,
    startNanos: start,
    peak: peak,
    valley: valley,
    verticalEnergy: verticalEnergy,
    horizontalEnergy: horizontalEnergy,
    rotationDetected: (context?.angularRms ?? 0) >= 1.2,
    diagnostics: (
      closure: closure,
      failures: failure == null ? const [] : [failure],
      peakNanos: peakTime,
      valleyNanos: start,
      positiveNanos: (positiveSeconds * 1e9).round(),
      lobeBalance: -valley / amplitude,
      verticalEnergyShare: verticalEnergy / (verticalEnergy + horizontalEnergy),
      crestFactor: null,
      gyroCoverage: context?.gyroCoverage ?? 0.0,
      confidence: confidence,
      periodic: null,
    ),
    revision4Evidence: context,
  );
}

/// Maintains context independently of candidate existence or acceptance.
final class _Revision4Context {
  static const updateNanos = 100000000;
  static const maxGyroAge = 40000000;
  static const fitSeconds = .40;
  static const maxLever = .25;
  static const _history = Revision4StepDetector.historyCapacity;
  static const _fastLags = [160, 200, 240, 280, 320, 360];
  static const _slowLags = [420, 500, 600, 720, 880, 1040];

  final _fit = WristMotionFit();
  final _times = Int64List(_history);
  // Vertical followed by three device-frame angular velocities.
  final _historyValues = Float64List(_history * 4);
  final _energy = Float64List(3);
  int _cursor = 0, _length = 0;
  int? _lastGyroTime, _lastUpdate;
  Vector3? _rate, _alpha, _lever;
  double _rawEnergy = 0, _residualEnergy = 0, _alphaEnergy = 0, _coverage = 0;
  double? _explained, _leverMetres, _leverChange, _angularRepeat, _fast, _slow;
  int _axis = 0;

  void reset() {
    _fit.reset();
    _energy.fillRange(0, 3, 0);
    _cursor = _length = _axis = 0;
    _lastGyroTime = _lastUpdate = null;
    _rate = _alpha = _lever = null;
    _rawEnergy = _residualEnergy = _alphaEnergy = _coverage = 0;
    _explained = _leverMetres = _leverChange = _angularRepeat = _fast = _slow =
        null;
  }

  ({double up, double horizontal}) observe(
    int time,
    double dt,
    double vertical,
    double horizontal,
    RotationQuaternion? rotation,
    Vector3? device,
    MotionSample? gyro,
  ) {
    final gain = _gain4(dt, fitSeconds);
    final hasRate =
        gyro != null &&
        gyro.sensor == MotionSensor.gyroscope &&
        gyro.values.length == 3 &&
        gyro.timestampNanos <= time &&
        time - gyro.timestampNanos <= maxGyroAge;
    if (hasRate && gyro.timestampNanos != _lastGyroTime) {
      final old = _rate;
      final age = gyro.timestampNanos - (_lastGyroTime ?? gyro.timestampNanos);
      final values = gyro.values;
      final rate = (x: values[0], y: values[1], z: values[2]);
      _rate = rate;
      _lastGyroTime = gyro.timestampNanos;
      _alpha = old != null && age >= 5000000 && age <= 60000000
          ? (
              x: (rate.x - old.x) * 1e9 / age,
              y: (rate.y - old.y) * 1e9 / age,
              z: (rate.z - old.z) * 1e9 / age,
            )
          : null;
    } else if (!hasRate) {
      _rate = _alpha = null;
      _lastGyroTime = null;
    }
    final w = _rate;
    final alpha = _alpha;
    _energy[0] += gain * ((w?.x ?? 0) * (w?.x ?? 0) - _energy[0]);
    _energy[1] += gain * ((w?.y ?? 0) * (w?.y ?? 0) - _energy[1]);
    _energy[2] += gain * ((w?.z ?? 0) * (w?.z ?? 0) - _energy[2]);
    _coverage += gain * ((w == null ? 0 : 1) - _coverage);
    _alphaEnergy +=
        gain * ((alpha == null ? 0 : _dot4(alpha, alpha)) - _alphaEnergy);

    var up = vertical;
    var across = horizontal;
    final gyroEnergy = _energy[0] + _energy[1] + _energy[2];
    _fit.decay(1 - gain);
    if (device != null && w != null && alpha != null && rotation != null) {
      if (_lever case final lever?
          when (_explained ?? 0) >= .28 && gyroEnergy >= .12) {
        final tangent = _cross4(alpha, lever);
        final radial = _cross4(w, _cross4(w, lever));
        final scale = ((_explained ?? 0) / .65).clamp(0.0, 1.0);
        final offset = (
          x: device.x - scale * (tangent.x + radial.x),
          y: device.y - scale * (tangent.y + radial.y),
          z: device.z - scale * (tangent.z + radial.z),
        );
        final (x: x, y: y, z: z, w: scalar) = rotation;
        up =
            2 * (x * z - y * scalar) * offset.x +
            2 * (y * z + x * scalar) * offset.y +
            (1 - 2 * (x * x + y * y)) * offset.z;
        across = math.sqrt(math.max(0, _dot4(offset, offset) - up * up));
      }
      _fit.add(device, w, alpha, dt);
    }
    _rawEnergy +=
        gain * (vertical * vertical + horizontal * horizontal - _rawEnergy);
    _residualEnergy += gain * (up * up + across * across - _residualEnergy);
    _times[_cursor] = time;
    final index = 4 * _cursor;
    _historyValues[index] = vertical;
    _historyValues[index + 1] = w?.x ?? double.nan;
    _historyValues[index + 2] = w?.y ?? double.nan;
    _historyValues[index + 3] = w?.z ?? double.nan;
    _cursor = (_cursor + 1) % _history;
    _length = math.min(_length + 1, _history);
    if (_lastUpdate == null || time - _lastUpdate! >= updateNanos) {
      _lastUpdate = time;
      _axis = _energy[1] > _energy[0] ? 1 : 0;
      if (_energy[2] > _energy[_axis]) _axis = 2;
      final fit = _fit.duration >= .19 && _coverage >= .58
          ? _fit.solve()
          : null;
      _explained = fit?.explained;
      _leverMetres = fit?.lever;
      final old = _lever;
      _lever = fit != null && fit.lever <= maxLever ? fit.offset : null;
      _leverChange = old == null || _lever == null
          ? null
          : _distance4(old, _lever!) / (fit!.lever + .01);
      _angularRepeat = _correlation(_axis + 1, _fastLags, _slowLags.take(2));
      _fast = _correlation(0, _fastLags);
      _slow = _correlation(0, _slowLags);
    }
    return (up: up, horizontal: across);
  }

  Revision4Evidence evidence(double horizontal) {
    final gyroEnergy = _energy[0] + _energy[1] + _energy[2];
    final rate = _rate == null || _coverage < .42
        ? null
        : math.sqrt(gyroEnergy);
    final share = rate == null || gyroEnergy < .06
        ? null
        : _energy[_axis] / gyroEnergy;
    final ratio = _rawEnergy < .04 || _lever == null
        ? null
        : math.sqrt(_residualEnergy / _rawEnergy);
    final fit = _explained ?? 0;
    final gyroRepeat = _angularRepeat ?? 0;
    final repeat = _fast ?? 0;
    final angularAcceleration = math.sqrt(_alphaEnergy);
    // A narrow angular axis alone says nothing about pedestrian motion.
    // Compare it with the length scale needed to explain the residual.
    final concentratedRotation =
        (share ?? 0) >= .92 &&
        angularAcceleration >= 14 &&
        math.sqrt(_residualEnergy) <= .072 * angularAcceleration;
    final rotating =
        rate != null &&
        rate >= .73 &&
        (concentratedRotation ||
            ((share ?? 0) >= .86 &&
                rate >= 1.15 &&
                ((gyroRepeat >= .61 && (fit >= .20 || repeat >= .59)) ||
                    (fit >= .51 && (_leverChange ?? 1) < .40))));
    final oscillating =
        rate != null &&
        rate >= .28 &&
        _lever != null &&
        ((fit >= .56 && (ratio ?? 1) < .80) ||
            ((_leverChange ?? 1) < .54 &&
                ((fit >= .46 && math.max(repeat, gyroRepeat) >= .65) ||
                    (fit >= .51 &&
                        (angularAcceleration >= 11 || (ratio ?? 1) < .84)))));
    final context = rotating
        ? Revision4MotionContext.wristRotation
        : oscillating
        ? Revision4MotionContext.wristOscillation
        : (rate ?? 0) >= 1.15
        ? Revision4MotionContext.mixed
        : _residualEnergy >= .25
        ? Revision4MotionContext.translation
        : Revision4MotionContext.quiet;
    return (
      context: context,
      fitExplained: _explained,
      leverMetres: _leverMetres,
      leverChange: _leverChange,
      dominantAxisShare: share,
      angularRms: rate,
      gyroCoverage: _coverage,
      angularAccelerationRms: _alpha == null ? null : angularAcceleration,
      angularCorrelation: _angularRepeat,
      fastCorrelation: _fast,
      slowCorrelation: _slow,
      residualRatio: ratio,
      residualRms: math.sqrt(_residualEnergy),
      horizontalRms: horizontal,
    );
  }

  int _index(int offset) => (_cursor - _length + offset) % _history;

  double? _correlation(
    int channel,
    List<int> lags, [
    Iterable<int> extra = const [],
  ]) {
    if (_length < 16) return null;
    double? best;
    for (final lag in lags.followedBy(extra)) {
      var past = 0, count = 0;
      var sx = 0.0, sy = 0.0, xx = 0.0, yy = 0.0, xy = 0.0;
      for (var now = 1; now < _length; now++) {
        final current = _index(now);
        final target = _times[current] - lag * 1000000;
        if (target < _times[_index(0)]) continue;
        while (past + 1 < now &&
            (_times[_index(past + 1)] - target).abs() <=
                (_times[_index(past)] - target).abs()) {
          past++;
        }
        final earlier = _index(past);
        if ((_times[earlier] - target).abs() > 15000000) continue;
        final x = _historyValues[earlier * 4 + channel];
        final y = _historyValues[current * 4 + channel];
        if (!x.isFinite || !y.isFinite) continue;
        count++;
        sx += x;
        sy += y;
        xx += x * x;
        yy += y * y;
        xy += x * y;
      }
      if (count < 8) continue;
      final vx = xx - sx * sx / count, vy = yy - sy * sy / count;
      if (math.min(vx, vy) < .02 * count) continue;
      final value = ((xy - sx * sy / count) / math.sqrt(vx * vy)).clamp(
        -1.0,
        1.0,
      );
      best = best == null ? value : math.max(best, value);
    }
    return best;
  }
}

double _gain4(double dt, double seconds) => 1 - math.exp(-dt / seconds);

double _ramp4(double value, double low, double high) =>
    ((value - low) / (high - low)).clamp(0.0, 1.0);

double _dot4(Vector3 a, Vector3 b) => a.x * b.x + a.y * b.y + a.z * b.z;

Vector3 _cross4(Vector3 a, Vector3 b) => (
  x: a.y * b.z - a.z * b.y,
  y: a.z * b.x - a.x * b.z,
  z: a.x * b.y - a.y * b.x,
);

double _distance4(Vector3 a, Vector3 b) {
  final v = (x: a.x - b.x, y: a.y - b.y, z: a.z - b.z);
  return math.sqrt(_dot4(v, v));
}
