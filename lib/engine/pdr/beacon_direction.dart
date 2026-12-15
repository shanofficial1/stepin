import 'dart:math' as math;

import '../../config/site_config.dart';

enum CorridorDirection { towardB1, towardB3, stationary, uncertain }

typedef BeaconRange = ({double distance, double weight, int timestampNanos});
typedef CorridorDirectionEvidence = ({
  CorridorDirection direction,
  double confidence,
  int timestampNanos,
});

/// Signs are inferred from the corridor fit and corroborated by range changes.
/// A beacon near the crossing point simply has little directional leverage.
final class BeaconDirection {
  BeaconDirection(
    SiteConfig site, {
    required this.deadband,
    required double phoneHeight,
  }) {
    final path = site.corridor;
    final ux = (path.end.x - path.start.x) / path.lengthMeters;
    final uy = (path.end.y - path.start.y) / path.lengthMeters;
    for (final beacon in site.beacons.where((b) => b.enabled)) {
      final dx = beacon.position.x - path.start.x,
          dy = beacon.position.y - path.start.y;
      final lateral = ux * dy - uy * dx;
      final height = beacon.verticalSeparationFrom(phoneHeight);
      _anchors[beacon.id] = (
        along: ux * dx + uy * dy,
        offsetSquared: lateral * lateral + height * height,
      );
    }
  }

  final double deadband;
  final _anchors = <String, ({double along, double offsetSquared})>{};
  _Observation? _anchor;
  CorridorDirectionEvidence? _evidence;
  CorridorDirection? _contender;
  var _votes = 0;

  void reset() {
    _anchor = null;
    _evidence = null;
    _contender = null;
    _votes = 0;
  }

  CorridorDirectionEvidence? at(int time, {bool forStep = false}) {
    final evidence = _evidence;
    if (evidence == null ||
        time < evidence.timestampNanos ||
        (forStep && time == evidence.timestampNanos) ||
        time - evidence.timestampNanos > 2800000000 ||
        (_contender != null && _contender != evidence.direction)) {
      return null;
    }
    return evidence;
  }

  void observe(double metres, int time, Map<String, BeaconRange> ranges) {
    if (ranges.length < 2 || time <= (_anchor?.time ?? -1)) return;
    final next = (metres: metres, time: time, ranges: ranges);
    final base = _anchor;
    if (base == null || time - base.time > 4200000000) {
      _anchor = next;
      _contender = null;
      _votes = 0;
      return;
    }
    final age = time - base.time;
    if (age < 650000000) return;
    final displacement = metres - base.metres;
    var support = 0, opposition = 0, stable = 0;
    var strength = 0.0;
    for (final entry in ranges.entries) {
      final before = base.ranges[entry.key];
      final geometry = _anchors[entry.key];
      final after = entry.value;
      if (before == null ||
          geometry == null ||
          after.timestampNanos <= before.timestampNanos) {
        continue;
      }
      final change = after.distance - before.distance;
      final expected = _range(geometry, metres) - _range(geometry, base.metres);
      final threshold = math.max(
        .13,
        .035 * math.min(before.distance, after.distance),
      );
      if (change.abs() <= threshold) stable++;
      if (expected.abs() < .09 || change.abs() < threshold) continue;
      if (expected.sign == change.sign) {
        support++;
        strength += math.min(before.weight, after.weight);
      } else {
        opposition++;
      }
    }

    final CorridorDirection? verdict;
    final double confidence;
    if (displacement.abs() >= deadband &&
        support >= 2 &&
        support > opposition) {
      verdict = displacement > 0
          ? CorridorDirection.towardB3
          : CorridorDirection.towardB1;
      confidence = (.60 + .26 * strength / support - .06 * opposition).clamp(
        0.0,
        .9,
      );
    } else if (displacement.abs() <= deadband * .60 &&
        stable >= 2 &&
        opposition == 0) {
      verdict = CorridorDirection.stationary;
      confidence = .78;
    } else {
      // Preserve the baseline briefly so slowly accumulating motion has time to emerge.
      if (age >= 1900000000) {
        _anchor = next;
        _contender = null;
        _votes = 0;
      }
      return;
    }
    _anchor = next;
    if (verdict == _contender) {
      _votes++;
    } else {
      _contender = verdict;
      _votes = 1;
    }
    if (_votes >= 2 ||
        (verdict != CorridorDirection.stationary &&
            _evidence?.direction == null &&
            opposition == 0)) {
      _evidence = (
        direction: verdict,
        confidence: confidence,
        timestampNanos: time,
      );
      _contender = null;
      _votes = 0;
    }
  }

  static double _range(
    ({double along, double offsetSquared}) anchor,
    double position,
  ) {
    final d = position - anchor.along;
    return math.sqrt(d * d + anchor.offsetSquared);
  }
}

typedef _Observation = ({
  double metres,
  int time,
  Map<String, BeaconRange> ranges,
});
