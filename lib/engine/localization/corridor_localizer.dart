import 'dart:math' as math;
import 'dart:typed_data';

import '../../config/positioning_options.dart';
import '../../config/site_config.dart';
import '../rssi/log_distance_ranging.dart';
import '../rssi/rssi_filter.dart';
import 'nearest_two_beacon_estimator.dart';

/// Provisional settings for the offline RSSI baseline.
final class CorridorEstimatorSettings {
  CorridorEstimatorSettings({
    this.candidateSpacingMeters = 0.1,
    this.fallbackPhoneHeightMeters = 1.25,
    this.noiseFloorDb = 2,
    this.huberDelta = 1.5,
    this.similarCostMargin = 1,
    this.modeSeparationMeters = 1,
    this.maxCompatibleSpanMeters = 3,
    this.maxMultiBeaconSpanMeters,
    this.maxMeanLoss = 4,
  }) {
    for (final (name, value) in [
      ('candidateSpacingMeters', candidateSpacingMeters),
      ('fallbackPhoneHeightMeters', fallbackPhoneHeightMeters),
      ('noiseFloorDb', noiseFloorDb),
      ('huberDelta', huberDelta),
      ('similarCostMargin', similarCostMargin),
      ('modeSeparationMeters', modeSeparationMeters),
      ('maxCompatibleSpanMeters', maxCompatibleSpanMeters),
      if (maxMultiBeaconSpanMeters case final span?)
        ('maxMultiBeaconSpanMeters', span),
      ('maxMeanLoss', maxMeanLoss),
    ]) {
      if (!value.isFinite || value <= 0) {
        throw ArgumentError.value(
          value,
          name,
          'Expected a positive finite value',
        );
      }
    }
  }

  final double candidateSpacingMeters;
  final double fallbackPhoneHeightMeters;
  final double noiseFloorDb;
  final double huberDelta;
  final double similarCostMargin;
  final double modeSeparationMeters;
  final double maxCompatibleSpanMeters;
  final double? maxMultiBeaconSpanMeters;
  final double maxMeanLoss;
}

enum CorridorEstimateStatus {
  noFreshEvidence,
  poorFit,
  ambiguous,
  weakEvidence,
  reliable,
}

final class CorridorEstimate {
  const CorridorEstimate({
    required this.status,
    this.positionMeters,
    this.alternativeMeters,
    this.contributors = const {},
    this.maxResidualInNoiseUnits,
    this.compatibleSpanMeters,
    this.nearestTwo,
  });

  final CorridorEstimateStatus status;
  final double? positionMeters;
  final double? alternativeMeters;

  /// Largest residual at the chosen grid cell divided by that beacon's noise scale.
  final double? maxResidualInNoiseUnits;
  final double? compatibleSpanMeters;
  final NearestTwoFix? nearestTwo;

  /// Fit residual in the selected estimator's approximate observation noise.
  double? get pdrResidualInNoiseUnits =>
      maxResidualInNoiseUnits ?? nearestTwo?.rangeResidualInNoiseUnits;

  /// Boot-relative microseconds keyed by beacons in range at the best cell.
  final Map<String, int> contributors;
}

abstract interface class CorridorEstimator {
  double get phoneHeightMeters;
  bool get usesFallbackHeight;

  CorridorEstimate estimate(
    Map<String, FilteredRssi> readings, {
    required int nowMicros,
    required Duration freshnessWindow,
  });
}

/// Scores a bounded global grid with a Huber loss in RSSI space.
final class CorridorLocalizer implements CorridorEstimator {
  CorridorLocalizer(SiteConfig site, {CorridorEstimatorSettings? settings})
    : settings = settings ?? CorridorEstimatorSettings(),
      nearestTwoEstimator = NearestTwoBeaconEstimator(site),
      _length = site.corridor.lengthMeters {
    final height = site.phoneHeight?.meanMeters;
    if (height != null && height.isFinite && height > 0) {
      phoneHeightMeters = height;
      usesFallbackHeight = false;
    } else {
      phoneHeightMeters = this.settings.fallbackPhoneHeightMeters;
      usesFallbackHeight = true;
    }
    final requestedSegments = _length / this.settings.candidateSpacingMeters;
    final segments = math.max(
      1,
      math.min(requestedSegments, _maxSegments).ceil(),
    );
    _scores = Float64List(segments + 1);
    final points = [
      for (var i = 0; i <= segments; i++) site.corridor.pointAt(_metresAt(i)),
    ];
    for (final beacon in site.beacons) {
      if (!beacon.enabled) continue;
      final calibration = beacon.calibration;
      final model = LogDistanceRanging.fromCalibration(calibration);
      if (calibration == null || model == null) continue;
      final prediction = _BeaconPrediction(
        points.length,
        math.max(calibration.rssiNoiseDb, this.settings.noiseFloorDb),
        model,
      );
      var inRange = false;
      var usable = true;
      final dz = beacon.verticalSeparationFrom(phoneHeightMeters);
      for (var i = 0; i < points.length; i++) {
        final dx = points[i].x - beacon.position.x;
        final dy = points[i].y - beacon.position.y;
        final distance = math.sqrt(dx * dx + dy * dy + dz * dz);
        if (!distance.isFinite) {
          usable = false;
          break;
        }
        final band = distance < model.minimumModelDistance
            ? -1
            : (distance > model.maximumModelDistance ? 1 : 0);
        final predicted = model.predictRssiDbm(
          distance.clamp(
            model.minimumModelDistance,
            model.maximumModelDistance,
          ),
        );
        if (predicted == null) {
          usable = false;
          break;
        }
        prediction.rssi[i] = predicted;
        prediction.band[i] = band;
        if (band == 0) inRange = true;
      }
      if (usable && inRange) _predictions[beacon.id] = prediction;
    }
  }

  static const _maxSegments = 4096;
  final CorridorEstimatorSettings settings;
  final NearestTwoBeaconEstimator nearestTwoEstimator;
  final double _length;
  @override
  late final double phoneHeightMeters;
  @override
  late final bool usesFallbackHeight;
  late final Float64List _scores;
  final _predictions = <String, _BeaconPrediction>{};

  double _metresAt(int index) => _length * (index / (_scores.length - 1));

  CorridorEstimate estimateNearestTwo(
    Map<String, BeaconDistance> readings, {
    required int nowMicros,
    required Duration freshnessWindow,
    PositionEstimationMode method = PositionEstimationMode.nearestTwo,
    BeaconPairSelection? selection,
  }) {
    final fix = nearestTwoEstimator.estimate(
      readings,
      nowMicros: nowMicros,
      freshness: freshnessWindow,
      method: method,
      selection: selection,
    );
    if (fix == null) {
      return CorridorEstimate(
        status: readings.isEmpty
            ? CorridorEstimateStatus.noFreshEvidence
            : CorridorEstimateStatus.weakEvidence,
      );
    }
    return CorridorEstimate(
      status: CorridorEstimateStatus.reliable,
      positionMeters: fix.metres,
      contributors: fix.contributors,
      nearestTwo: fix,
    );
  }

  @override
  CorridorEstimate estimate(
    Map<String, FilteredRssi> readings, {
    required int nowMicros,
    required Duration freshnessWindow,
  }) => estimateWeighted(
    readings,
    nowMicros: nowMicros,
    freshnessWindow: freshnessWindow,
  );

  CorridorEstimate estimateWeighted(
    Map<String, FilteredRssi> readings, {
    required int nowMicros,
    required Duration freshnessWindow,
    Map<String, double> weights = const {},
  }) {
    final used = <(String, FilteredRssi, _BeaconPrediction, double)>[];
    var totalWeight = 0.0;
    for (final entry in readings.entries) {
      final reading = entry.value;
      final prediction = _predictions[entry.key];
      final weight = weights[entry.key] ?? 1.0;
      if (prediction == null ||
          !weight.isFinite ||
          weight <= 0 ||
          !prediction.model.isUsableRssi(reading.rssiDbm) ||
          reading.rssiDbm > 126 ||
          reading.timestampMicros < 0 ||
          reading.timestampMicros > nowMicros ||
          nowMicros - reading.timestampMicros >=
              freshnessWindow.inMicroseconds) {
        continue;
      }
      used.add((entry.key, reading, prediction, weight));
      totalWeight += weight;
    }
    if (used.isEmpty) {
      return const CorridorEstimate(
        status: CorridorEstimateStatus.noFreshEvidence,
      );
    }

    _scores.fillRange(0, _scores.length, 0);
    for (final (_, reading, prediction, weight) in used) {
      for (var i = 0; i < _scores.length; i++) {
        var residual = reading.rssiDbm - prediction.rssi[i];
        // Outside the fitted interval, only the calibrated boundary supplies
        // a one-sided constraint. It supplies no in-range support for a fix.
        final band = prediction.band[i];
        if (band < 0) residual = math.min(0, residual);
        if (band > 0) residual = math.max(0, residual);
        _scores[i] += weight * _huber(residual.abs() / prediction.noiseDb);
      }
    }

    var best = 0;
    for (var i = 1; i < _scores.length; i++) {
      if (_scores[i] < _scores[best]) best = i;
    }
    final bestScore = _scores[best];
    final metres = _metresAt(best);
    var maxResidual = 0.0;
    for (final (_, reading, prediction, weight) in used) {
      var residual = reading.rssiDbm - prediction.rssi[best];
      if (prediction.band[best] < 0) residual = math.min(0, residual);
      if (prediction.band[best] > 0) residual = math.max(0, residual);
      maxResidual = math.max(
        maxResidual,
        math.sqrt(weight) * residual.abs() / prediction.noiseDb,
      );
    }
    final contributors = Map<String, int>.unmodifiable({
      for (final (id, reading, prediction, _) in used)
        if (prediction.band[best] == 0) id: reading.timestampMicros,
    });

    CorridorEstimate result(
      CorridorEstimateStatus status, {
      int? alternate,
      double? span,
    }) => CorridorEstimate(
      status: status,
      positionMeters: metres,
      alternativeMeters: alternate == null ? null : _metresAt(alternate),
      contributors: contributors,
      maxResidualInNoiseUnits: maxResidual,
      compatibleSpanMeters: span,
    );

    if (!bestScore.isFinite || bestScore / totalWeight > settings.maxMeanLoss) {
      return result(CorridorEstimateStatus.poorFit);
    }

    var compatibleStart = best;
    var compatibleEnd = best;
    int? alternative;
    for (var i = 0; i < _scores.length; i++) {
      final score = _scores[i];
      if (score > bestScore + settings.similarCostMargin) continue;
      compatibleStart = math.min(compatibleStart, i);
      compatibleEnd = math.max(compatibleEnd, i);
      if (i == best ||
          (_metresAt(i) - metres).abs() < settings.modeSeparationMeters ||
          !_isLocalMinimum(i)) {
        continue;
      }
      if (alternative == null || score < _scores[alternative]) {
        alternative = i;
      }
    }
    final span = _metresAt(compatibleEnd) - _metresAt(compatibleStart);
    if (alternative != null) {
      return result(
        CorridorEstimateStatus.ambiguous,
        alternate: alternative,
        span: span,
      );
    }
    final maximumSpan = contributors.length > 1
        ? settings.maxMultiBeaconSpanMeters ?? settings.maxCompatibleSpanMeters
        : settings.maxCompatibleSpanMeters;
    if (contributors.isEmpty || span > maximumSpan) {
      return result(CorridorEstimateStatus.weakEvidence, span: span);
    }
    return result(CorridorEstimateStatus.reliable, span: span);
  }

  bool _isLocalMinimum(int index) {
    final score = _scores[index];
    final left = index == 0 ? double.infinity : _scores[index - 1];
    final right = index == _scores.length - 1
        ? double.infinity
        : _scores[index + 1];
    return score <= left && score <= right && (score < left || score < right);
  }

  double _huber(double error) {
    final delta = settings.huberDelta;
    return error <= delta ? 0.5 * error * error : delta * (error - 0.5 * delta);
  }
}

final class _BeaconPrediction {
  _BeaconPrediction(int length, this.noiseDb, this.model)
    : rssi = Float64List(length),
      band = Int8List(length);

  final Float64List rssi;
  final Int8List band;
  final double noiseDb;
  final LogDistanceRanging model;
}
