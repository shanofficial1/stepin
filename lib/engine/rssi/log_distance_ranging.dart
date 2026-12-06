import 'dart:math' as math;

import '../../config/site_config.dart';

typedef DistanceEstimate = ({double metres, bool outsideCalibrationRange});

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
        !model.referenceRssiDbm.isFinite ||
        !model.pathLossExponent.isFinite ||
        model.pathLossExponent <= 0 ||
        !model.rssiNoiseDb.isFinite ||
        model.rssiNoiseDb < 0) {
      return null;
    }
    return LogDistanceRanging._(model);
  }

  LogDistanceRanging._(this._model);

  final LogDistanceCalibration _model;

  // Provisional fits have no surveyed interval. One metre is the reference
  // in the supplied model and prevents an unmeasured near-field singularity.
  double get minimumModelDistance => _model.minDistanceMeters ?? 1;
  double get maximumModelDistance =>
      _model.maxDistanceMeters ?? double.infinity;

  /// Forward prediction within the model's operational bounds.
  double? predictRssiDbm(double metres) {
    if (!metres.isFinite ||
        metres < minimumModelDistance ||
        metres > maximumModelDistance) {
      return null;
    }
    final rssi =
        _model.referenceRssiDbm -
        10 * _model.pathLossExponent * (math.log(metres) / math.ln10);
    return rssi.isFinite ? rssi : null;
  }

  DistanceEstimate? estimate(double filteredRssiDbm) {
    if (!filteredRssiDbm.isFinite) return null;
    final exponent =
        (_model.referenceRssiDbm - filteredRssiDbm) /
        (10 * _model.pathLossExponent);
    final metres = math.pow(10, exponent).toDouble();
    if (!metres.isFinite || metres <= 0) return null;
    return (
      metres: metres,
      outsideCalibrationRange:
          _model.provisional ||
          metres < minimumModelDistance ||
          metres > maximumModelDistance,
    );
  }
}
