import 'dart:math' as math;

import '../../config/positioning_options.dart';
import '../../config/site_config.dart';
import '../rssi/log_distance_ranging.dart';

typedef NearestTwoFix = ({
  double metres,
  double variance,
  double confidence,
  double rangeDisagreementMetres,
  double rangeResidualInNoiseUnits,
  Map<String, int> contributors,
  PositionEstimationMode method,
  String startBeaconId,
  String endBeaconId,
  double startMetres,
  double endMetres,
  String closestBeaconId,
  String measuredClosestBeaconId,
  double segmentLengthMetres,
  bool rangeClamped,
  bool provisional,
  List<String> beyondSegmentBeaconIds,
});

typedef BeaconCorridorAnchor = ({
  double along,
  double relativeNoise,
  double maximumUsableDistance,
});
typedef _Range = ({
  String id,
  BeaconDistance reading,
  BeaconCorridorAnchor anchor,
});

/// Each consumer (raw estimates or the reliability-weighted pipeline) keeps
/// its own history. Packet timestamps, not estimator call counts, drive votes.
final class BeaconPairSelection {
  static const distanceMarginMetres = .35;
  (String, String)? _pair, _challenger;
  int? _challengeLastMicros;
  String? _closest;
  PositionEstimationMode? _method;

  void reset() {
    _pair = _challenger = null;
    _challengeLastMicros = null;
    _closest = null;
    _method = null;
  }

  (_Range, _Range) _select(
    (_Range, _Range) candidate,
    Map<String, _Range> available,
    PositionEstimationMode method,
    int freshnessMicros,
  ) {
    if (method != _method) reset();
    _method = method;
    final key = _key(candidate);
    final first = available[_pair?.$1];
    final second = available[_pair?.$2];
    if (first == null || second == null || key == _pair) {
      return _accept(candidate, key);
    }
    final incumbent = _compare(first, second) <= 0
        ? (first, second)
        : (second, first);
    final departing = [first, second].where(
      (range) => range.id != candidate.$1.id && range.id != candidate.$2.id,
    );
    final arriving = [
      candidate.$1,
      candidate.$2,
    ].where((range) => range.id != first.id && range.id != second.id);
    final improvement =
        departing.map(_metres).reduce(math.max) -
        arriving.map(_metres).reduce(math.max);
    if (improvement < distanceMarginMetres) {
      _challenger = null;
      _challengeLastMicros = null;
      return incumbent;
    }
    final stamps = [
      first,
      second,
      candidate.$1,
      candidate.$2,
    ].map((range) => range.reading.timestampMicros);
    final newest = stamps.reduce(math.max);
    final lastChallenge = _challengeLastMicros;
    if (_challenger != key ||
        lastChallenge == null ||
        newest - lastChallenge >= freshnessMicros) {
      _challenger = key;
      _challengeLastMicros = newest;
    } else if (stamps.reduce(math.min) > lastChallenge) {
      return _accept(candidate, key);
    }
    return incumbent;
  }

  (_Range, _Range) _accept((_Range, _Range) pair, (String, String) key) {
    _pair = key;
    _challenger = null;
    _challengeLastMicros = null;
    return pair;
  }

  _Range _closestFor(_Range first, _Range second) {
    if (_closest == second.id &&
        _metres(second) - _metres(first) < distanceMarginMetres) {
      return second;
    }
    _closest = first.id;
    return first;
  }

  static (String, String) _key((_Range, _Range) pair) =>
      pair.$1.id.compareTo(pair.$2.id) < 0
      ? (pair.$1.id, pair.$2.id)
      : (pair.$2.id, pair.$1.id);
}

final class NearestTwoBeaconEstimator {
  NearestTwoBeaconEstimator(SiteConfig site) {
    final path = site.corridor;
    final ux = (path.end.x - path.start.x) / path.lengthMeters;
    final uy = (path.end.y - path.start.y) / path.lengthMeters;
    for (final beacon in site.beacons) {
      final calibration = beacon.calibration;
      final model = LogDistanceRanging.fromCalibration(calibration);
      if (!beacon.enabled || model == null) continue;
      final along =
          (beacon.position.x - path.start.x) * ux +
          (beacon.position.y - path.start.y) * uy;
      if (!along.isFinite ||
          along < -1e-9 ||
          along > path.lengthMeters + 1e-9) {
        continue;
      }
      _anchors[beacon.id] = (
        along: along.clamp(0.0, path.lengthMeters),
        maximumUsableDistance: model.maximumUsableDistance,
        relativeNoise:
            math.ln10 *
            math.max(2, calibration!.rssiNoiseDb) /
            (10 * calibration.pathLossExponent),
      );
    }
  }

  final _anchors = <String, BeaconCorridorAnchor>{};

  BeaconCorridorAnchor? anchorFor(String id) => _anchors[id];

  NearestTwoFix? estimate(
    Map<String, BeaconDistance> distances, {
    required int nowMicros,
    required Duration freshness,
    PositionEstimationMode method = PositionEstimationMode.nearestTwo,
    BeaconPairSelection? selection,
  }) {
    final available = <String, _Range>{};
    for (final entry in distances.entries) {
      final range = entry.value;
      final metres = range.estimate.metres;
      final stamp = range.timestampMicros;
      final anchor = _anchors[entry.key];
      if (anchor == null ||
          !metres.isFinite ||
          metres <= 0 ||
          metres > anchor.maximumUsableDistance ||
          stamp < 0 ||
          stamp > nowMicros ||
          nowMicros - stamp >= freshness.inMicroseconds) {
        continue;
      }
      available[entry.key] = (id: entry.key, reading: range, anchor: anchor);
    }
    final ordered = available.values.toList()..sort(_compare);
    final shortest = ordered.firstOrNull;
    final next = shortest == null
        ? null
        : ordered
              .skip(1)
              .where(
                (range) =>
                    (range.anchor.along - shortest.anchor.along).abs() > 1e-6,
              )
              .firstOrNull;
    if (shortest == null || next == null) {
      selection?.reset();
      return null;
    }
    final candidate = (shortest, next);
    final (first, second) =
        selection?._select(
          candidate,
          available,
          method,
          freshness.inMicroseconds,
        ) ??
        candidate;
    final closest = method == PositionEstimationMode.nearestBeacon
        ? selection?._closestFor(first, second) ?? first
        : first;
    final (lower, upper) = first.anchor.along < second.anchor.along
        ? (first, second)
        : (second, first);
    final a = lower.anchor;
    final b = upper.anchor;
    final dA = _metres(lower);
    final dB = _metres(upper);
    final span = b.along - a.along;
    final sum = dA + dB;
    if (!sum.isFinite) return null;
    final fraction = dA / sum;
    final otherFraction = dB / sum;
    final useClosest = method == PositionEstimationMode.nearestBeacon;
    final offset = math.min(_metres(closest), span);
    final unclampedPosition = useClosest
        ? (closest.id == lower.id ? a.along + offset : b.along - offset)
        : a.along + fraction * span;
    final metres = unclampedPosition.clamp(a.along, b.along);
    final rangeClamped = useClosest && _metres(closest) > span;
    final leverage = span * fraction * otherFraction;
    final disagreement = (sum - span).abs();
    final aNoise = fraction * a.relativeNoise;
    final bNoise = otherFraction * b.relativeNoise;
    final extrapolated =
        first.reading.estimate.outsideCalibrationRange ||
        second.reading.estimate.outsideCalibrationRange;
    // First-order uncertainty propagation plus a penalty when the measured
    // ranges do not close on the segment. These are quality estimates only.
    // Closure is only a soft cue for RSSI slant ranges. Cap its contribution to
    // variance so disagreement alone cannot discard a well-observed pair.
    final spread = .35 * math.min(disagreement, 2.4);
    final ratioVariance =
        leverage *
        leverage *
        (a.relativeNoise * a.relativeNoise + b.relativeNoise * b.relativeNoise);
    final nearestSigma = offset * closest.anchor.relativeNoise;
    final rangeVariance = useClosest
        ? nearestSigma * nearestSigma
        : ratioVariance;
    final variance =
        math.max(.09, rangeVariance + spread * spread) *
        (extrapolated ? 1.5 : 1);
    if (!variance.isFinite) return null;
    final closureConfidence = 1 - .20 * (disagreement / span).clamp(0.0, 1.0);
    return (
      metres: metres,
      variance: variance,
      confidence:
          (rangeClamped ? .8 : 1.0) *
          (extrapolated ? .8 : 1.0) *
          closureConfidence /
          (1 + math.sqrt(variance)),
      rangeDisagreementMetres: disagreement,
      rangeResidualInNoiseUnits:
          (disagreement / sum) / math.sqrt(aNoise * aNoise + bNoise * bNoise),
      contributors: {
        first.id: first.reading.timestampMicros,
        second.id: second.reading.timestampMicros,
      },
      method: method,
      startBeaconId: lower.id,
      endBeaconId: upper.id,
      startMetres: a.along,
      endMetres: b.along,
      closestBeaconId: closest.id,
      measuredClosestBeaconId: first.id,
      segmentLengthMetres: span,
      rangeClamped: rangeClamped,
      provisional:
          extrapolated ||
          rangeClamped ||
          disagreement > math.max(.6, .15 * span),
      beyondSegmentBeaconIds: [
        if (dA > span) lower.id,
        if (dB > span) upper.id,
      ],
    );
  }
}

double _metres(_Range range) => range.reading.estimate.metres;

int _compare(_Range a, _Range b) {
  final order = _metres(a).compareTo(_metres(b));
  if (order != 0) return order;
  final along = a.anchor.along.compareTo(b.anchor.along);
  return along == 0 ? a.id.compareTo(b.id) : along;
}
