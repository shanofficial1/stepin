import 'dart:math' as math;
import 'dart:typed_data';

import 'motion_processor.dart';

/// Experimental motion evidence for a vertical peak-valley candidate.
typedef Revision3Evidence = ({
  double? rotationExplained,
  double? leverMetres,
  double rotationFitCoverage,
  double? fastCorrelation,
  double? slowCorrelation,
  double? angularRms,
  double horizontalRms,
  double verticalShare,
  double confidence,
  Revision3Handling? handling,
});

enum Revision3Handling { wristRotation, shortOscillation }

final class Revision3StepClassifier {
  static const technicalName =
      'Adaptive peak–valley detection with multi-axis translation scoring and wrist-motion regression';
  static const minimumConfidence = 0.65;
  static const minimumRotationExplained = 0.64;
  static const minimumOscillationExplained = 0.50;
  static const maximumLeverMetres = 0.30;
  static const minimumFitCoverage = 0.55;
  static const angularRmsForRotation = 1.2;
  static const minimumAngularSweep = 0.32;
  static const fastCycleNanos = 350000000;
  static const maximumVariation = 2.7;
  static const _historySize = 64;
  static const _historyNanos = 850000000;
  static const _correlationTolerance = 14000000;
  static const _minimumPairs = 8;
  static const _fastLags = [260000000, 290000000, 320000000, 350000000];
  static const _slowLags = [400000000, 470000000, 550000000, 620000000];
  static const _minimumFastCorrelation = 0.85;

  static Map<String, Object> get thresholds => {
    'minimumConfidence': minimumConfidence,
    'minimumRotationExplained': minimumRotationExplained,
    'minimumOscillationExplained': minimumOscillationExplained,
    'maximumLeverMetres': maximumLeverMetres,
    'minimumFitCoverage': minimumFitCoverage,
    'angularRmsForRotation': angularRmsForRotation,
    'minimumAngularSweep': minimumAngularSweep,
    'fastCycleNanos': fastCycleNanos,
    'maximumVariation': maximumVariation,
    'historyNanos': _historyNanos,
    'fastLagsNanos': _fastLags,
    'slowLagsNanos': _slowLags,
    'minimumFastCorrelation': _minimumFastCorrelation,
  };

  final _times = Int64List(_historySize);
  final _vertical = Float64List(_historySize);
  final _rotation = WristMotionFit();
  int _cursor = 0, _length = 0;
  int? _gyroNanos;
  Vector3? _angularRate, _angularAcceleration;

  void reset() {
    _length = _cursor = 0;
    _gyroNanos = null;
    _angularRate = _angularAcceleration = null;
    _rotation.reset();
  }

  void observe(int time, double filteredVertical, MotionSample? gyro) {
    _times[_cursor] = time;
    _vertical[_cursor] = filteredVertical;
    _cursor = (_cursor + 1) % _historySize;
    _length = math.min(_historySize, _length + 1);
    if (gyro == null ||
        gyro.timestampNanos > time ||
        time - gyro.timestampNanos > 40000000) {
      _gyroNanos = null;
      _angularRate = _angularAcceleration = null;
      return;
    }
    final previousNanos = _gyroNanos;
    if (previousNanos == gyro.timestampNanos) return;
    final values = gyro.values;
    final rate = (x: values[0], y: values[1], z: values[2]);
    final old = _angularRate;
    final dt = previousNanos == null ? 0 : gyro.timestampNanos - previousNanos;
    _gyroNanos = gyro.timestampNanos;
    _angularRate = rate;
    _angularAcceleration = old != null && dt >= 5000000 && dt <= 60000000
        ? (
            x: (rate.x - old.x) * 1e9 / dt,
            y: (rate.y - old.y) * 1e9 / dt,
            z: (rate.z - old.z) * 1e9 / dt,
          )
        : null;
  }

  void startCandidate() => _rotation.reset();

  void addCandidateSample(Vector3? deviceLinear, int delta) {
    final rate = _angularRate;
    final angularAcceleration = _angularAcceleration;
    if (deviceLinear == null || rate == null || angularAcceleration == null) {
      return;
    }
    _rotation.add(deviceLinear, rate, angularAcceleration, delta * 1e-9);
  }

  Revision3Evidence classify({
    required int time,
    required int durationNanos,
    required double integratedSeconds,
    required double amplitude,
    required double threshold,
    required double balance,
    required double verticalShare,
    required double horizontalRms,
    required double waveformVariation,
    required double? angularRms,
    required double angularSweep,
  }) {
    final coverage = integratedSeconds > 0
        ? _rotation.duration / integratedSeconds
        : 0.0;
    final fit = coverage >= minimumFitCoverage ? _rotation.solve() : null;
    double? fast, slow;
    Revision3Handling? handling;
    if (fit != null && fit.lever <= maximumLeverMetres) {
      if (fit.explained >= minimumRotationExplained &&
          angularRms != null &&
          angularRms >= angularRmsForRotation &&
          angularSweep >= minimumAngularSweep) {
        handling = Revision3Handling.wristRotation;
      } else if (fit.explained >= minimumOscillationExplained &&
          durationNanos <= fastCycleNanos) {
        fast = _bestCorrelation(time, _fastLags);
        slow = _bestCorrelation(time, _slowLags);
        // A slow lag can be a multiple of the same short period. Report both
        // bands, and pair fast repetition with a short, wrist-explained cycle.
        if (fit.explained >= minimumRotationExplained ||
            (fast != null && fast >= _minimumFastCorrelation)) {
          handling = Revision3Handling.shortOscillation;
        }
      }
    }
    final strength = _ramp(amplitude / threshold, 1.0, 1.9);
    final shape = _ramp(balance, 0.12, 0.45);
    final horizontalSupport =
        _ramp(horizontalRms, 0.4, 1.4) * _ramp(balance, 0.12, 0.30);
    final axisSupport = math.max(
      _ramp(verticalShare, 0.10, 0.65),
      horizontalSupport,
    );
    final compactShape = 1 - _ramp(waveformVariation, 2.0, maximumVariation);
    final residualSupport = fit == null || fit.lever > maximumLeverMetres
        ? 0.0
        : 1 - fit.explained;
    final confidence =
        (0.48 +
                0.14 * strength +
                0.16 * shape +
                0.12 * axisSupport +
                0.05 * compactShape +
                0.05 * residualSupport)
            .clamp(0.0, 1.0);
    return (
      rotationExplained: fit?.explained,
      leverMetres: fit?.lever,
      rotationFitCoverage: coverage.clamp(0.0, 1.0),
      fastCorrelation: fast,
      slowCorrelation: slow,
      angularRms: angularRms,
      horizontalRms: horizontalRms,
      verticalShare: verticalShare,
      confidence: confidence,
      handling: handling,
    );
  }

  int _index(int offset) => (_cursor - _length + offset) % _historySize;

  double? _bestCorrelation(int now, List<int> lags) {
    var start = 0;
    while (start < _length && _times[_index(start)] < now - _historyNanos) {
      start++;
    }
    if (_length - start < _minimumPairs * 2) return null;
    double? best;
    for (final lag in lags) {
      var previous = start;
      var count = 0;
      var sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0;
      for (var current = start + 1; current < _length; current++) {
        final index = _index(current);
        final target = _times[index] - lag;
        if (target < _times[_index(start)]) continue;
        while (previous + 1 < current &&
            (_times[_index(previous + 1)] - target).abs() <=
                (_times[_index(previous)] - target).abs()) {
          previous++;
        }
        final match = _index(previous);
        if ((_times[match] - target).abs() > _correlationTolerance) continue;
        final x = _vertical[match], y = _vertical[index];
        count++;
        sx += x;
        sy += y;
        sxx += x * x;
        syy += y * y;
        sxy += x * y;
      }
      if (count < _minimumPairs) continue;
      final vx = sxx - sx * sx / count, vy = syy - sy * sy / count;
      if (math.min(vx, vy) < 0.02 * count) continue;
      final correlation = ((sxy - sx * sy / count) / math.sqrt(vx * vy)).clamp(
        -1.0,
        1.0,
      );
      best = best == null ? correlation : math.max(best, correlation);
    }
    return best;
  }
}

double _ramp(double x, double low, double high) =>
    ((x - low) / (high - low)).clamp(0.0, 1.0);

/// Time-weighted sufficient statistics for a centered 3-axis ridge fit.
final class WristMotionFit {
  final _basis = Float64List(9);
  final _basisSum = Float64List(9);
  final _gram = Float64List(9);
  final _rhs = Float64List(3);
  final _targetSum = Float64List(3);
  double duration = 0, _energy = 0;
  int _samples = 0;

  void reset() {
    _basisSum.fillRange(0, 9, 0);
    _gram.fillRange(0, 9, 0);
    _rhs.fillRange(0, 3, 0);
    _targetSum.fillRange(0, 3, 0);
    duration = _energy = 0;
    _samples = 0;
  }

  /// Age the accumulated statistics for a causal rolling fit.
  void decay(double factor) {
    duration *= factor;
    _energy *= factor;
    for (var i = 0; i < 9; i++) {
      _basisSum[i] *= factor;
      _gram[i] *= factor;
    }
    for (var i = 0; i < 3; i++) {
      _rhs[i] *= factor;
      _targetSum[i] *= factor;
    }
  }

  void add(Vector3 a, Vector3 w, Vector3 alpha, double dt) {
    final (x: x, y: y, z: z) = w;
    _basis[0] = -y * y - z * z;
    _basis[1] = x * y - alpha.z;
    _basis[2] = x * z + alpha.y;
    _basis[3] = x * y + alpha.z;
    _basis[4] = -x * x - z * z;
    _basis[5] = y * z - alpha.x;
    _basis[6] = x * z - alpha.y;
    _basis[7] = y * z + alpha.x;
    _basis[8] = -x * x - y * y;
    final (ax, ay, az) = (a.x, a.y, a.z);
    duration += dt;
    _samples++;
    _energy += (ax * ax + ay * ay + az * az) * dt;
    _targetSum[0] += ax * dt;
    _targetSum[1] += ay * dt;
    _targetSum[2] += az * dt;
    for (var i = 0; i < 9; i++) {
      _basisSum[i] += _basis[i] * dt;
    }
    for (var i = 0; i < 3; i++) {
      _rhs[i] +=
          (_basis[i] * ax + _basis[i + 3] * ay + _basis[i + 6] * az) * dt;
      for (var j = i; j < 3; j++) {
        _gram[3 * i + j] +=
            (_basis[i] * _basis[j] +
                _basis[i + 3] * _basis[j + 3] +
                _basis[i + 6] * _basis[j + 6]) *
            dt;
      }
    }
  }

  ({double explained, double lever, Vector3 offset})? solve() {
    if (_samples < 6) return null;
    double gram(int i, int j) =>
        _gram[3 * i + j] -
        (_basisSum[i] * _basisSum[j] +
                _basisSum[i + 3] * _basisSum[j + 3] +
                _basisSum[i + 6] * _basisSum[j + 6]) /
            duration;
    double rhs(int i) =>
        _rhs[i] -
        (_basisSum[i] * _targetSum[0] +
                _basisSum[i + 3] * _targetSum[1] +
                _basisSum[i + 6] * _targetSum[2]) /
            duration;
    final energy =
        _energy -
        (_targetSum[0] * _targetSum[0] +
                _targetSum[1] * _targetSum[1] +
                _targetSum[2] * _targetSum[2]) /
            duration;
    final a = gram(0, 0), b = gram(0, 1), c = gram(0, 2);
    final d = gram(1, 1), e = gram(1, 2), f = gram(2, 2);
    final trace = a + d + f;
    if (trace <= 1e-8 || energy <= 0.04 * duration) return null;
    final ridge = 0.06 * trace;
    final l00 = math.sqrt(a + ridge), l10 = b / l00, l20 = c / l00;
    final l11 = math.sqrt(d + ridge - l10 * l10), l21 = (e - l20 * l10) / l11;
    final l22 = math.sqrt(f + ridge - l20 * l20 - l21 * l21);
    final u = rhs(0), v = rhs(1), w = rhs(2);
    final y0 = u / l00,
        y1 = (v - l10 * y0) / l11,
        y2 = (w - l20 * y0 - l21 * y1) / l22;
    final z = y2 / l22,
        y = (y1 - l21 * z) / l11,
        x = (y0 - l10 * y - l20 * z) / l00;
    final lengthSquared = x * x + y * y + z * z;
    if (!lengthSquared.isFinite) return null;
    final explained = (u * x + v * y + w * z + ridge * lengthSquared) / energy;
    return (
      explained: explained.clamp(0.0, 1.0),
      lever: math.sqrt(lengthSquared),
      offset: (x: x, y: y, z: z),
    );
  }
}
