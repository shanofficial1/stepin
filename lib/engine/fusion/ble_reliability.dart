import 'dart:math' as math;

import '../../config/positioning_options.dart';
import '../../config/site_config.dart';
import '../localization/corridor_localizer.dart';
import '../localization/nearest_two_beacon_estimator.dart';
import '../rssi/log_distance_ranging.dart';
import '../rssi/rssi_filter.dart';
import 'sensor_fusion_service.dart';

typedef BeaconReliability = ({
  bool available,
  double weight,
  double? residualDb,
  double? varianceDbSquared,
  bool extrapolated,
  double signalConfidence,
});
typedef FusionRadio = ({
  CorridorEstimate estimate,
  FusionBleMeasurement? measurement,
  int availableBeacons,
  List<String> usedBeaconIds,
  Map<String, BeaconReliability> beacons,
});

final class BleReliabilitySettings {
  const BleReliabilitySettings({
    this.residualFloorDb = 5,
    this.residualNoiseFactor = 2.4,
    this.degradeSeconds = 0.55,
    this.recoverSeconds = 1.8,
    this.minimumWeight = 0.12,
    this.freshness = const Duration(milliseconds: 2200),
    this.locationVarianceFloor = 0.09,
    this.maximumLocationVariance = 9,
    this.minimumContributors = 1,
  });

  final double residualFloorDb,
      residualNoiseFactor,
      degradeSeconds,
      recoverSeconds;
  final double minimumWeight, locationVarianceFloor, maximumLocationVariance;
  final Duration freshness;
  final int minimumContributors;
}

/// Uses fit residuals and the local RSSI slope along the surveyed corridor.
/// Residuals against the predictor and the global radio fit must agree before
/// reducing a beacon's persistent health, so PDR drift cannot suppress all BLE.
final class BleReliabilityEstimator {
  BleReliabilityEstimator(
    SiteConfig site,
    this.localizer, {
    this.settings = const BleReliabilitySettings(),
  }) {
    final path = site.corridor;
    final ux = (path.end.x - path.start.x) / path.lengthMeters;
    final uy = (path.end.y - path.start.y) / path.lengthMeters;
    for (final beacon in site.beacons) {
      if (!beacon.enabled) continue;
      final model = LogDistanceRanging.fromCalibration(beacon.calibration);
      if (model == null) continue;
      final dx = beacon.position.x - path.start.x;
      final dy = beacon.position.y - path.start.y;
      final across = ux * dy - uy * dx;
      final height = beacon.verticalSeparationFrom(localizer.phoneHeightMeters);
      final calibration = beacon.calibration!;
      _anchors[beacon.id] = _Anchor(
        model,
        ux * dx + uy * dy,
        across * across + height * height,
        calibration.pathLossExponent * 10 / math.ln10,
        math.max(2, calibration.rssiNoiseDb),
      );
    }
  }

  final CorridorLocalizer localizer;
  final BleReliabilitySettings settings;
  final _anchors = <String, _Anchor>{};
  final _pairSelection = BeaconPairSelection();

  void reset() {
    _pairSelection.reset();
    for (final anchor in _anchors.values) {
      anchor.health = 1;
      anchor.lastSample = null;
    }
  }

  FusionRadio evaluate(
    Map<String, FilteredRssi> readings,
    CorridorEstimate raw, {
    required int nowMicros,
    required double? predictedMetres,
    required double Function(String) varianceFor,
    required bool Function(String) isOutlier,
    bool unfiltered = false,
    Map<String, FilteredRssi>? positionReadings,
    Map<String, BeaconDistance>? nearestTwoReadings,
    PositionEstimationMode pairMethod = PositionEstimationMode.nearestTwo,
  }) {
    final diagnostics = <String, BeaconReliability>{};
    final weights = <String, double>{};
    var weighted = false;
    var available = 0;
    final window = settings.freshness.inMicroseconds;
    for (final MapEntry(key: id, value: anchor) in _anchors.entries) {
      final reading = readings[id];
      final age = reading == null
          ? window
          : nowMicros - reading.timestampMicros;
      if (reading == null || age < 0 || age >= window) {
        diagnostics[id] = (
          available: false,
          weight: 0,
          residualDb: null,
          varianceDbSquared: null,
          extrapolated: false,
          signalConfidence: 0,
        );
        continue;
      }
      available++;
      final rangeRejected = !anchor.model.isUsableRssi(reading.rssiDbm);
      final variance = unfiltered ? 0.0 : math.max(0.0, varianceFor(id));
      final expected = predictedMetres == null
          ? null
          : anchor.expectedAt(predictedMetres);
      final global = raw.positionMeters == null
          ? null
          : anchor.expectedAt(raw.positionMeters!);
      final residual = expected == null ? null : reading.rssiDbm - expected;
      final globalResidual = global == null ? null : reading.rssiDbm - global;
      final threshold = math.max(
        settings.residualFloorDb,
        settings.residualNoiseFactor * anchor.noiseDb,
      );
      final outlying = isOutlier(id);
      final attenuated =
          globalResidual != null &&
          globalResidual < -threshold &&
          (residual == null || residual < -threshold);
      final last = anchor.lastSample;
      if (!unfiltered && (last == null || reading.timestampMicros > last)) {
        anchor.lastSample = reading.timestampMicros;
        final deltaSeconds = last == null
            ? 0.15
            : ((reading.timestampMicros - last) * 1e-6).clamp(0.0, 1.0);
        final target = rangeRejected || attenuated || outlying
            ? settings.minimumWeight
            : 1.0;
        final timeConstant = target < anchor.health
            ? settings.degradeSeconds
            : settings.recoverSeconds;
        anchor.health +=
            (1 - math.exp(-deltaSeconds / timeConstant)) *
            (target - anchor.health);
      }
      if (rangeRejected) {
        diagnostics[id] = (
          available: true,
          weight: 0,
          residualDb: residual ?? globalResidual,
          varianceDbSquared: variance,
          extrapolated: true,
          signalConfidence: 0,
        );
        weights[id] = 0;
        weighted = true;
        continue;
      }
      final noiseWeight =
          1 / (1 + variance / (anchor.noiseDb * anchor.noiseDb * 2));
      final ageWeight = 1 - 0.55 * age / window;
      final extrapolated = anchor.model.isExtrapolatedRssi(reading.rssiDbm);
      final weight =
          ((unfiltered ? 1 : anchor.health) *
                  noiseWeight *
                  ageWeight *
                  (outlying ? 0.6 : 1) *
                  (extrapolated ? 0.5 : 1))
              .clamp(settings.minimumWeight, 1.0);
      weights[id] = weight;
      weighted = weighted || weight < 0.85;
      diagnostics[id] = (
        available: true,
        weight: weight,
        residualDb: residual ?? globalResidual,
        varianceDbSquared: variance,
        extrapolated: extrapolated,
        signalConfidence: (unfiltered ? 1 : anchor.health) * noiseWeight,
      );
    }
    final CorridorEstimate estimate;
    if (nearestTwoReadings != null) {
      estimate = localizer.estimateNearestTwo(
        {
          for (final entry in nearestTwoReadings.entries)
            if ((weights[entry.key] ?? 0) > settings.minimumWeight)
              entry.key: entry.value,
        },
        nowMicros: nowMicros,
        freshnessWindow: settings.freshness,
        method: pairMethod,
        selection: _pairSelection,
      );
    } else if (weighted || available != readings.length) {
      estimate = localizer.estimateWeighted(
        positionReadings ?? readings,
        nowMicros: nowMicros,
        freshnessWindow: settings.freshness,
        weights: weights,
      );
    } else {
      estimate = raw;
    }
    final position = estimate.positionMeters;
    FusionBleMeasurement? measurement;
    final usedIds = <String>[];
    if (nearestTwoReadings != null) {
      if (estimate.nearestTwo case final pair?) {
        final stamps = pair.contributors.values;
        final a = weights[pair.contributors.keys.first]!;
        final b = weights[pair.contributors.keys.last]!;
        usedIds.addAll(pair.contributors.keys);
        final weight = (a + b) / 2;
        final variance = pair.variance / weight;
        if (variance <= settings.maximumLocationVariance) {
          measurement = (
            metres: pair.metres,
            variance: variance,
            reliability: pair.confidence * math.sqrt(weight),
            oldestNanos: stamps.reduce(math.min) * 1000,
            newestNanos: stamps.reduce(math.max) * 1000,
          );
        }
      }
    } else if (estimate.status == CorridorEstimateStatus.reliable &&
        position != null) {
      var information = 0.0;
      var influence = 0.0;
      var used = 0;
      var newest = 0, oldest = nowMicros;
      for (final MapEntry(key: id, value: stamp)
          in estimate.contributors.entries) {
        final anchor = _anchors[id];
        final weight = weights[id];
        if (anchor == null ||
            weight == null ||
            weight <= settings.minimumWeight) {
          continue;
        }
        final leverage = anchor.informationAt(position);
        if (leverage <= 0) continue;
        information += weight * leverage;
        influence += weight;
        used++;
        usedIds.add(id);
        oldest = math.min(oldest, stamp);
        newest = math.max(newest, stamp);
      }
      if (used >= settings.minimumContributors && information > 0) {
        final span = estimate.compatibleSpanMeters ?? 0;
        final residual = estimate.maxResidualInNoiseUnits ?? 0;
        final variance =
            math.max(
              settings.locationVarianceFloor,
              math.max(1 / information, span * span / 12),
            ) *
            (1 + 0.22 * residual * residual) *
            (localizer.usesFallbackHeight ? 1.18 : 1);
        if (variance <= settings.maximumLocationVariance) {
          final support = used == 1 ? 0.78 : 1.0;
          final quality =
              (support *
                      math.sqrt(influence / used) /
                      (1 + math.sqrt(variance)))
                  .clamp(0.0, 1.0);
          measurement = (
            metres: position,
            variance: variance,
            reliability: quality,
            oldestNanos: oldest * 1000,
            newestNanos: newest * 1000,
          );
        }
      }
    }
    return (
      estimate: estimate,
      measurement: measurement,
      availableBeacons: available,
      usedBeaconIds: usedIds,
      beacons: diagnostics,
    );
  }
}

final class _Anchor {
  _Anchor(
    this.model,
    this.along,
    this.offsetSquared,
    this.slopeScale,
    this.noiseDb,
  );

  final LogDistanceRanging model;
  final double along, offsetSquared, slopeScale, noiseDb;
  int? lastSample;
  double health = 1;

  double? expectedAt(double position) {
    final delta = position - along;
    return model.predictRssiDbm(math.sqrt(delta * delta + offsetSquared));
  }

  double informationAt(double position) {
    final delta = position - along;
    final distanceSquared = delta * delta + offsetSquared;
    if (distanceSquared <
            model.minimumModelDistance * model.minimumModelDistance ||
        distanceSquared >
            model.maximumModelDistance * model.maximumModelDistance) {
      return 0;
    }
    final normalisedSlope = slopeScale * delta / (distanceSquared * noiseDb);
    return normalisedSlope * normalisedSlope;
  }
}
