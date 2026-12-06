import 'dart:collection';
import 'dart:math' as math;

/// Initial engineering settings. Tune against recorded advertisements.
final class RssiFilterSettings {
  RssiFilterSettings({
    this.windowSize = 5,
    this.hampelThreshold = 3,
    this.noiseFloorDb = 2,
    this.emaTimeConstant = const Duration(milliseconds: 500),
    this.sustainedChangeSamples = 3,
    this.freshnessWindow = const Duration(seconds: 5),
  }) {
    if (windowSize < 3) {
      throw ArgumentError.value(windowSize, 'windowSize', 'Must be at least 3');
    }
    if (sustainedChangeSamples < 2 || sustainedChangeSamples > windowSize) {
      throw ArgumentError.value(
        sustainedChangeSamples,
        'sustainedChangeSamples',
        'Must be between 2 and windowSize',
      );
    }
    if (!hampelThreshold.isFinite || hampelThreshold <= 0) {
      throw ArgumentError.value(hampelThreshold, 'hampelThreshold');
    }
    if (!noiseFloorDb.isFinite || noiseFloorDb <= 0) {
      throw ArgumentError.value(noiseFloorDb, 'noiseFloorDb');
    }
    if (emaTimeConstant <= Duration.zero) {
      throw ArgumentError.value(emaTimeConstant, 'emaTimeConstant');
    }
    if (freshnessWindow <= Duration.zero) {
      throw ArgumentError.value(freshnessWindow, 'freshnessWindow');
    }
  }

  final int windowSize;
  final double hampelThreshold;
  final double noiseFloorDb;
  final Duration emaTimeConstant;
  final int sustainedChangeSamples;
  final Duration freshnessWindow;
}

enum RssiSampleResult { accepted, outlier, invalid }

typedef FilteredRssi = ({double rssiDbm, int timestampMicros});
typedef _Sample = ({int rssiDbm, int timestampMicros});

/// Causal Hampel rejection followed by a time-aware EMA for one beacon.
final class RssiFilter {
  RssiFilter(this.settings);

  final RssiFilterSettings settings;
  final _baseline = ListQueue<_Sample>();
  final _pending = <_Sample>[];
  int? _lastSeenMicros;
  FilteredRssi? _filtered;
  double? _rawMean;
  double _rawVariance = 0;

  double get varianceDbSquared => _rawVariance;

  FilteredRssi? valueAt(int timestampMicros) {
    final filtered = _filtered;
    if (filtered == null ||
        timestampMicros - filtered.timestampMicros >= _freshnessMicros) {
      return null;
    }
    return filtered;
  }

  int get _freshnessMicros => settings.freshnessWindow.inMicroseconds;

  void reset() {
    _baseline.clear();
    _pending.clear();
    _lastSeenMicros = null;
    _filtered = null;
    _rawMean = null;
    _rawVariance = 0;
  }

  RssiSampleResult add(int rssiDbm, int timestampMicros) {
    final lastSeen = _lastSeenMicros;
    if (rssiDbm < -127 ||
        rssiDbm > 126 ||
        timestampMicros < 0 ||
        (lastSeen != null && timestampMicros <= lastSeen)) {
      return RssiSampleResult.invalid;
    }

    // An expired baseline must not gate the first observation after a gap.
    if (valueAt(timestampMicros) == null) reset();
    final mean = _rawMean;
    final previousRaw = _lastSeenMicros;
    if (mean != null && previousRaw != null) {
      final alpha =
          1 -
          math.exp(
            -(timestampMicros - previousRaw) /
                settings.freshnessWindow.inMicroseconds,
          );
      final difference = rssiDbm - mean;
      _rawMean = mean + alpha * difference;
      _rawVariance =
          (1 - alpha) * (_rawVariance + alpha * difference * difference);
    } else {
      _rawMean = rssiDbm.toDouble();
    }
    _lastSeenMicros = timestampMicros;
    while (_baseline.isNotEmpty &&
        timestampMicros - _baseline.first.timestampMicros >= _freshnessMicros) {
      _baseline.removeFirst();
    }

    final sample = (rssiDbm: rssiDbm, timestampMicros: timestampMicros);
    if (_baseline.length >= 3) {
      final median = _median([for (final point in _baseline) point.rssiDbm]);
      final mad = _median([
        for (final point in _baseline) (point.rssiDbm - median).abs(),
      ]);
      final scale = math.max(settings.noiseFloorDb, 1.4826 * mad);
      final thresholdDb = settings.hampelThreshold * scale;
      if ((rssiDbm - median).abs() > thresholdDb) {
        return _considerShift(sample, median, thresholdDb);
      }
    }

    _pending.clear();
    if (_baseline.length == settings.windowSize) _baseline.removeFirst();
    _baseline.addLast(sample);
    final previous = _filtered;
    var smoothed = rssiDbm.toDouble();
    if (previous != null) {
      final elapsedMicros = timestampMicros - previous.timestampMicros;
      final alpha =
          1 -
          math.exp(-elapsedMicros / settings.emaTimeConstant.inMicroseconds);
      smoothed = previous.rssiDbm + alpha * (rssiDbm - previous.rssiDbm);
    }
    _filtered = (rssiDbm: smoothed, timestampMicros: timestampMicros);
    return RssiSampleResult.accepted;
  }

  RssiSampleResult _considerShift(
    _Sample sample,
    double median,
    double thresholdDb,
  ) {
    // Require consecutive outliers on the same side and close to one another.
    if (_pending.any(
      (point) =>
          (point.rssiDbm > median) != (sample.rssiDbm > median) ||
          (point.rssiDbm - sample.rssiDbm).abs() > thresholdDb,
    )) {
      _pending.clear();
    }
    _pending.add(sample);
    if (_pending.length < settings.sustainedChangeSamples) {
      return RssiSampleResult.outlier;
    }

    _baseline
      ..clear()
      ..addAll(_pending);
    _filtered = (
      rssiDbm: _median([for (final point in _pending) point.rssiDbm]),
      timestampMicros: sample.timestampMicros,
    );
    _pending.clear();
    return RssiSampleResult.accepted;
  }
}

double _median(List<num> samples) {
  samples.sort();
  final middle = samples.length ~/ 2;
  return samples.length.isOdd
      ? samples[middle].toDouble()
      : (samples[middle - 1] + samples[middle]) / 2;
}
