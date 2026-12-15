import 'rssi_filter.dart';

/// Stores one latest raw target. Tick times control motion and packet times
/// control freshness and independent evidence in the position estimator.
final class IncrementRssiFilter {
  IncrementRssiFilter({
    required this.limitDb,
    required this.interval,
    required this.freshness,
  });

  final double limitDb;
  final Duration interval, freshness;
  FilteredRssi? _target, _value;
  int? _lastTick;
  double? lastIncrement;

  FilteredRssi? offer(int rssi, int timestampMicros) {
    final target = (rssiDbm: rssi.toDouble(), timestampMicros: timestampMicros);
    final previous = _target;
    if (previous != null && timestampMicros <= previous.timestampMicros) {
      return null;
    }
    final reinitialize =
        previous == null ||
        timestampMicros - previous.timestampMicros >= freshness.inMicroseconds;
    _target = target;
    if (!reinitialize) return null;
    _lastTick = timestampMicros;
    lastIncrement = null;
    return _value = target;
  }

  FilteredRssi? valueAt(int now) {
    final target = _target;
    return target != null &&
            now - target.timestampMicros < freshness.inMicroseconds
        ? _value
        : null;
  }

  FilteredRssi? tick(int now) {
    final target = _target;
    final before = valueAt(now);
    if (target == null ||
        before == null ||
        now < target.timestampMicros ||
        now - _lastTick! < interval.inMicroseconds) {
      return null;
    }
    final period = interval.inMicroseconds;
    _lastTick = _lastTick! + ((now - _lastTick!) ~/ period) * period;
    final delta = (target.rssiDbm - before.rssiDbm).clamp(-limitDb, limitDb);
    if (delta == 0 && target.timestampMicros == before.timestampMicros) {
      return null;
    }
    lastIncrement = delta;
    return _value = (
      rssiDbm: before.rssiDbm + delta,
      timestampMicros: target.timestampMicros,
    );
  }
}
