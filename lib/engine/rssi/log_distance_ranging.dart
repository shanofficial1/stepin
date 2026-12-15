import 'dart:math' as math;

import '../../config/distance_calibration.dart';
import '../../config/site_config.dart';

typedef DistanceEstimate = ({double metres, bool outsideCalibrationRange});
typedef BeaconDistance = ({DistanceEstimate estimate, int timestampMicros});

/// Uses one beacon's externally fitted R1 parameters.
final class LogDistanceRanging {
  static LogDistanceRanging? fromCalibration(LogDistanceCalibration? model) {
    if (model == null) return null;
    final min = model.minDistanceMeters;
    final max = model.maxDistanceMeters;
    final validInterval =
        min != null &&
        max != null &&
        min.isFinite &&
        max.isFinite &&
        min > 0 &&
        max > min;
    if ((!validInterval &&
            !(model.provisional && min == null && max == null)) ||
        !isValidCalibrationReference(model.referenceRssiDbm) ||
        !isValidRangingExponent(model.pathLossExponent) ||
        !model.rssiNoiseDb.isFinite ||
        model.rssiNoiseDb < 0) {
      return null;
    }
    return LogDistanceRanging._(model);
  }

  LogDistanceRanging._(this._model);

  final LogDistanceCalibration _model;
  LogDistanceCalibration get calibration => _model;

  // Provisional fits have no surveyed interval. One metre is the reference
  // in the supplied model and prevents an unmeasured near-field singularity.
  double get minimumModelDistance => _model.minDistanceMeters ?? 1;
  double get maximumModelDistance =>
      _model.maxDistanceMeters ?? double.infinity;

  /// Reject gross extrapolation for positioning and retain the result for
  /// diagnostics. Longer measured deployments retain their calibrated range.
  double get maximumUsableDistance =>
      math.max(25, _model.maxDistanceMeters ?? 0);

  late final _weakestUsableRssi =
      equivalentRssiDbm(maximumUsableDistance) ?? double.negativeInfinity;

  bool isUsableRssi(double rssiDbm) =>
      _validRssi(rssiDbm) && rssiDbm >= _weakestUsableRssi;

  bool isUsableDistance(double metres) =>
      metres.isFinite && metres > 0 && metres <= maximumUsableDistance;

  late final _strongestCalibratedRssi = predictRssiDbm(minimumModelDistance);
  late final _weakestCalibratedRssi = predictRssiDbm(maximumModelDistance);

  bool isExtrapolatedRssi(double rssiDbm) {
    final strongest = _strongestCalibratedRssi;
    final weakest = _weakestCalibratedRssi;
    return strongest != null &&
        weakest != null &&
        (rssiDbm > strongest || rssiDbm < weakest);
  }

  /// Forward prediction within the model's operational bounds.
  double? predictRssiDbm(double metres) {
    if (metres < minimumModelDistance || metres > maximumModelDistance) {
      return null;
    }
    return equivalentRssiDbm(metres);
  }

  /// Represents a post-conversion distance in the existing RSSI-domain grid.
  double? equivalentRssiDbm(double metres) {
    if (!metres.isFinite || metres <= 0) return null;
    final rssi =
        _model.referenceRssiDbm -
        10 * _model.pathLossExponent * (math.log(metres) / math.ln10);
    return rssi.isFinite ? rssi : null;
  }

  DistanceEstimate? estimate(double filteredRssiDbm) {
    if (!_validRssi(filteredRssiDbm)) return null;
    final exponent =
        (_model.referenceRssiDbm - filteredRssiDbm) /
        (10 * _model.pathLossExponent);
    final metres = math.pow(10, exponent).toDouble();
    if (!metres.isFinite || metres <= 0) return null;
    return (
      metres: metres,
      outsideCalibrationRange:
          _model.provisional || isExtrapolatedRssi(filteredRssiDbm),
    );
  }

  bool _validRssi(double rssiDbm) =>
      rssiDbm.isFinite && rssiDbm >= -127 && rssiDbm <= 0;
}
