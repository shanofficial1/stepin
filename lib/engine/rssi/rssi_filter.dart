import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

/// Initial engineering settings. Tune against recorded advertisements.
final class RssiFilterSettings {
  RssiFilterSettings({
    this.windowSize = 5,
    this.hampelThreshold = 3,
    this.noiseFloorDb = 2,
    this.emaTimeConstant = const Duration(milliseconds: 500),
    this.sustainedChangeSamples = 3,
    this.freshnessWindow = const Duration(seconds: 5),
    this.rollingMedian = false,
    this.maximumDbPerSecond,
    this.deadbandDb = 0,
    this.minimumShiftTime = Duration.zero,
  }) {
    if (windowSize < 3 || windowSize > 31) {
      throw ArgumentError.value(
        windowSize,
        'windowSize',
        'Use 3 to 31 samples',
      );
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
    final limit = maximumDbPerSecond;
    if ((limit != null && (!limit.isFinite || limit <= 0)) ||
        !deadbandDb.isFinite ||
        deadbandDb < 0 ||
        minimumShiftTime.isNegative) {
      throw ArgumentError('Invalid RSSI response settings');
    }
  }

  final int windowSize;
  final double hampelThreshold;
  final double noiseFloorDb;
  final Duration emaTimeConstant;
  final int sustainedChangeSamples;
  final Duration freshnessWindow;
  final bool rollingMedian;
  final double? maximumDbPerSecond;
  final double deadbandDb;
  final Duration minimumShiftTime;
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
  late final _scratch = Float64List(settings.windowSize);
  int? _shiftSince;
  int? _lastSeenMicros;
  FilteredRssi? _filtered;
  double? _rawMean;
  double _rawVariance = 0;

  double get varianceDbSquared => _rawVariance;
  List<int> get history => [for (final sample in _baseline) sample.rssiDbm];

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
    _shiftSince = null;
    _lastSeenMicros = null;
    _filtered = null;
    _rawMean = null;
    _rawVariance = 0;
  }

  RssiSampleResult add(
    int rssiDbm,
    int timestampMicros, {
    bool moving = false,
  }) {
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
      final median = _median(_baseline);
      final mad = _median(_baseline, centre: median);
      final scale = math.max(settings.noiseFloorDb, 1.4826 * mad);
      final thresholdDb = settings.hampelThreshold * scale;
      if ((rssiDbm - median).abs() > thresholdDb) {
        return _considerShift(sample, median, thresholdDb, moving);
      }
    }

    _pending.clear();
    _shiftSince = null;
    if (_baseline.length == settings.windowSize) _baseline.removeFirst();
    _baseline.addLast(sample);
    final target = settings.rollingMedian && _baseline.length >= 3
        ? _median(_baseline)
        : rssiDbm.toDouble();
    _update(target, timestampMicros, moving);
    return RssiSampleResult.accepted;
  }

  void _update(double target, int timestampMicros, bool moving) {
    final previous = _filtered;
    var smoothed = target;
    if (previous != null) {
      final elapsedMicros = timestampMicros - previous.timestampMicros;
      final timeConstant =
          settings.emaTimeConstant.inMicroseconds * (moving ? .52 : 1);
      final alpha = 1 - math.exp(-elapsedMicros / timeConstant);
      final delta = target - previous.rssiDbm;
      final deadband = settings.deadbandDb * (moving ? .35 : 1);
      var change = delta.abs() <= deadband ? 0.0 : alpha * delta;
      if (settings.maximumDbPerSecond case final rate?) {
        final ceiling = rate * elapsedMicros * 1e-6;
        change = change.clamp(-ceiling, ceiling);
      }
      smoothed = previous.rssiDbm + change;
    }
    _filtered = (rssiDbm: smoothed, timestampMicros: timestampMicros);
  }

  RssiSampleResult _considerShift(
    _Sample sample,
    double median,
    double thresholdDb,
    bool moving,
  ) {
    // Require consecutive outliers on the same side and close to one another.
    if (_pending.any(
      (point) =>
          (point.rssiDbm > median) != (sample.rssiDbm > median) ||
          (point.rssiDbm - sample.rssiDbm).abs() >
              (settings.rollingMedian ? math.min(4, thresholdDb) : thresholdDb),
    )) {
      _pending.clear();
      _shiftSince = null;
    }
    _shiftSince ??= sample.timestampMicros;
    if (_pending.length == settings.windowSize) _pending.removeAt(0);
    _pending.add(sample);
    if (_pending.length < settings.sustainedChangeSamples ||
        sample.timestampMicros - _shiftSince! <
            settings.minimumShiftTime.inMicroseconds) {
      return RssiSampleResult.outlier;
    }

    _baseline
      ..clear()
      ..addAll(_pending);
    final target = _median(_pending);
    if (settings.maximumDbPerSecond == null) {
      _filtered = (rssiDbm: target, timestampMicros: sample.timestampMicros);
    } else {
      _update(target, sample.timestampMicros, moving);
    }
    _pending.clear();
    _shiftSince = null;
    return RssiSampleResult.accepted;
  }

  double _median(Iterable<_Sample> samples, {double? centre}) {
    var length = 0;
    for (final sample in samples) {
      final value = centre == null
          ? sample.rssiDbm.toDouble()
          : (sample.rssiDbm - centre).abs();
      var i = length++;
      while (i > 0 && _scratch[i - 1] > value) {
        _scratch[i] = _scratch[i - 1];
        i--;
      }
      _scratch[i] = value;
    }
    final middle = length ~/ 2;
    return length.isOdd
        ? _scratch[middle]
        : (_scratch[middle - 1] + _scratch[middle]) / 2;
  }
}
