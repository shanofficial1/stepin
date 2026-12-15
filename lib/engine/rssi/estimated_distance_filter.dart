import 'log_distance_ranging.dart';

/// Limits one beacon's calibrated range without changing its RSSI or packet age.
final class EstimatedDistanceFilter {
  EstimatedDistanceFilter({
    required this.limitMetres,
    required this.interval,
    required this.freshness,
  });

  final double limitMetres;
  final Duration interval, freshness;
  BeaconDistance? _target, _value;
  int? _lastTick;
  double? lastChangeMetres;

  void reset() {
    _target = _value = null;
    _lastTick = null;
    lastChangeMetres = null;
  }

  void offer(BeaconDistance reading) {
    final metres = reading.estimate.metres;
    final old = _target;
    if (!metres.isFinite ||
        metres <= 0 ||
        reading.timestampMicros < 0 ||
        (old != null && reading.timestampMicros < old.timestampMicros)) {
      return;
    }
    _target = reading;
    if (old == null ||
        reading.timestampMicros - old.timestampMicros >=
            freshness.inMicroseconds) {
      _lastTick = reading.timestampMicros;
      lastChangeMetres = null;
      _value = reading;
    }
  }

  BeaconDistance? valueAt(int now) {
    final value = _value;
    return value != null &&
            now - value.timestampMicros < freshness.inMicroseconds
        ? value
        : null;
  }

  bool tick(int now) {
    final target = _target;
    final current = _value;
    final last = _lastTick;
    final period = interval.inMicroseconds;
    if (target == null ||
        current == null ||
        last == null ||
        now < target.timestampMicros ||
        now - target.timestampMicros >= freshness.inMicroseconds ||
        now - last < period) {
      return false;
    }
    _lastTick = last + ((now - last) ~/ period) * period;
    final gap = target.estimate.metres - current.estimate.metres;
    final delta = gap.clamp(-limitMetres, limitMetres);
    final metres = gap.abs() <= limitMetres
        ? target.estimate.metres
        : current.estimate.metres + delta;
    lastChangeMetres = delta;
    if (current.estimate.metres == metres &&
        current.timestampMicros == target.timestampMicros &&
        current.estimate.outsideCalibrationRange ==
            target.estimate.outsideCalibrationRange) {
      return false;
    }
    _value = (
      estimate: (
        metres: metres,
        outsideCalibrationRange: target.estimate.outsideCalibrationRange,
      ),
      timestampMicros: target.timestampMicros,
    );
    return true;
  }
}
