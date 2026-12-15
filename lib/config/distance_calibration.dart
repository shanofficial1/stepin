import 'dart:math' as math;

import 'site_config.dart';

enum DistanceCalibrationMode {
  inApp('In-App Calibration'),
  original('Original Experimental Calibration'),
  corrected('Corrected Graph Calibration'),
  manual('Manual Calibration');

  const DistanceCalibrationMode(this.label);
  final String label;
}

/// WAY rejects fits below this floor because their inverse is too sensitive
/// to small changes in RSSI. The supplied B1 fits remain unchanged.
const minimumRangingExponent = .5;

bool isValidCalibrationReference(double rssiDbm) =>
    rssiDbm.isFinite && rssiDbm >= -127 && rssiDbm < 0;

bool isValidRangingExponent(double value) =>
    value.isFinite && value >= minimumRangingExponent && (10 * value).isFinite;

const _fixed = {
  '30:76:F5:60:21:9A': (-77.0, .810, .96, 2.10, .762, .7922, 1.316),
  '8C:94:DF:61:40:92': (-69.1, 1.990, .81, 2.90, 1.884, .8332, 2.860),
  'B0:CB:D8:E9:02:6A': (-48.96, 1.840, .8496, 2.34, 1.796, .8838, 2.102),
};

LogDistanceCalibration? fixedDistanceCalibration(
  DistanceCalibrationMode mode,
  String? mac,
) {
  final values = _fixed[mac?.toUpperCase()];
  if (values == null ||
      (mode != DistanceCalibrationMode.original &&
          mode != DistanceCalibrationMode.corrected)) {
    return null;
  }
  final corrected = mode == DistanceCalibrationMode.corrected;
  return LogDistanceCalibration(
    version: corrected ? 'corrected-graph-v1' : 'original-experiment-v1',
    phoneModel: 'Unspecified',
    validationReference: corrected
        ? 'Experimental. Approximate screenshot means, local log-distance interpolation and fixed-reference fit. Metrics are from adjusted data.'
        : 'User-provided original experiment. Reported fit metrics.',
    referenceRssiDbm: values.$1,
    pathLossExponent: corrected ? values.$5 : values.$2,
    minDistanceMeters: 1,
    maxDistanceMeters: 10,
    // Apply the same uncertainty prior in both modes. The adjusted residuals
    // describe the interpolated points and are not independent ranging data.
    rssiNoiseDb: values.$4,
    rSquared: corrected ? values.$6 : values.$3,
    fitRmseDb: corrected ? values.$7 : values.$4,
  );
}

double calculateTwoPointExponent({
  required double referenceRssiDbm,
  required double distanceMetres,
  required double measuredRssiDbm,
}) {
  if (!isValidCalibrationReference(referenceRssiDbm) ||
      !isValidCalibrationReference(measuredRssiDbm)) {
    throw const FormatException('Enter valid negative RSSI values in dBm.');
  }
  if (!distanceMetres.isFinite || distanceMetres <= 1) {
    throw const FormatException('Use a second distance greater than 1 m.');
  }
  if (measuredRssiDbm >= referenceRssiDbm) {
    throw const FormatException('RSSI at the second distance must be weaker.');
  }
  final exponent =
      (referenceRssiDbm - measuredRssiDbm) /
      (10 * math.log(distanceMetres) / math.ln10);
  if (!isValidRangingExponent(exponent)) {
    throw const FormatException(
      'The calculated exponent must be at least 0.5.',
    );
  }
  return exponent;
}

LogDistanceCalibration manualDistanceCalibration({
  required double referenceRssiDbm,
  required double pathLossExponent,
  double? rSquared,
  double? rmseDb,
}) {
  if (!isValidCalibrationReference(referenceRssiDbm)) {
    throw const FormatException(
      'RSSI at 1 m must be from −127 to below 0 dBm.',
    );
  }
  if (!isValidRangingExponent(pathLossExponent)) {
    throw const FormatException('Path-loss exponent must be at least 0.5.');
  }
  if (rSquared != null && (!rSquared.isFinite || rSquared > 1)) {
    throw const FormatException('R² must be a finite value no greater than 1.');
  }
  if (rmseDb != null && (!rmseDb.isFinite || rmseDb < 0)) {
    throw const FormatException('RMSE must be a finite nonnegative value.');
  }
  // User-entered metrics can increase uncertainty from the default prior.
  final poorFitPenalty = rSquared == null
      ? 0.0
      : 2 * (1 - rSquared.clamp(0.0, 1.0));
  return LogDistanceCalibration(
    version: 'manual-v1',
    phoneModel: 'Unspecified',
    validationReference: 'User-entered fit. 1–10 m is the nominal model interval. Fit metrics are unverified.',
    referenceRssiDbm: referenceRssiDbm,
    pathLossExponent: pathLossExponent,
    minDistanceMeters: 1,
    maxDistanceMeters: 10,
    rssiNoiseDb: math.max(4, rmseDb ?? 0) + poorFitPenalty,
    rSquared: rSquared,
    fitRmseDb: rmseDb,
  );
}

LogDistanceCalibration? decodeManualCalibration(Object? json) {
  if (json
      case {
        'referenceRssiDbm': final num reference,
        'pathLossExponent': final num exponent,
        'rSquared': final Object? rSquared,
        'rmseDb': final Object? rmse,
      }
      when (rSquared == null || rSquared is num) &&
          (rmse == null || rmse is num)) {
    try {
      return manualDistanceCalibration(
        referenceRssiDbm: reference.toDouble(),
        pathLossExponent: exponent.toDouble(),
        rSquared: (rSquared as num?)?.toDouble(),
        rmseDb: (rmse as num?)?.toDouble(),
      );
    } on FormatException {
      return null;
    }
  }
  return null;
}

/// Fits one beacon using equally weighted medians at known physical distances.
LogDistanceCalibration fitDistanceCalibration(Map<double, List<int>> samples) {
  if (samples.length < 3 || !samples.containsKey(1)) {
    throw const FormatException('Capture at 1 m and at two other distances.');
  }
  final medians = <double, double>{};
  for (final entry in samples.entries) {
    final distance = entry.key;
    final readings = entry.value;
    if (!distance.isFinite ||
        distance < 1 ||
        distance > 10 ||
        readings.length < 5 ||
        readings.any((rssi) => rssi < -127 || rssi > 0)) {
      throw const FormatException(
        'Use 1–10 m and at least five RSSI samples per distance.',
      );
    }
    final sorted = [...readings]..sort();
    medians[distance] =
        (sorted[(sorted.length - 1) ~/ 2] + sorted[sorted.length ~/ 2]) / 2;
  }
  final reference = medians[1]!;
  final mean =
      medians.values.reduce((left, right) => left + right) / medians.length;
  var numerator = 0.0, denominator = 0.0, total = 0.0;
  final terms = <(double, double)>[];
  for (final entry in medians.entries) {
    final x = -10 * math.log(entry.key) / math.ln10;
    numerator += x * (entry.value - reference);
    denominator += x * x;
    total += math.pow(entry.value - mean, 2).toDouble();
    terms.add((x, entry.value));
  }
  final exponent = numerator / denominator;
  var residual = 0.0;
  for (final (x, observed) in terms) {
    final error = observed - (reference + exponent * x);
    residual += error * error;
  }
  final rmse = math.sqrt(residual / medians.length);
  final rSquared = 1 - residual / total;
  final maxDistance = samples.keys.reduce(math.max);
  return _inAppFit(reference, exponent, maxDistance, rSquared, rmse) ??
      (throw const FormatException(
        'RSSI did not yield a usable decreasing distance fit. Repeat the measurements.',
      ));
}

Map<String, Object?> encodeInAppCalibration(LogDistanceCalibration fit) => {
  'referenceRssiDbm': fit.referenceRssiDbm,
  'pathLossExponent': fit.pathLossExponent,
  'maxDistanceMeters': fit.maxDistanceMeters,
  'rSquared': fit.rSquared,
  'rmseDb': fit.fitRmseDb,
};

LogDistanceCalibration? decodeInAppCalibration(Object? json) => switch (json) {
  {
    'referenceRssiDbm': final num reference,
    'pathLossExponent': final num exponent,
    'maxDistanceMeters': final num maxDistance,
    'rSquared': final num rSquared,
    'rmseDb': final num rmse,
  } =>
    _inAppFit(
      reference.toDouble(),
      exponent.toDouble(),
      maxDistance.toDouble(),
      rSquared.toDouble(),
      rmse.toDouble(),
    ),
  _ => null,
};

LogDistanceCalibration? _inAppFit(
  double reference,
  double exponent,
  double maxDistance,
  double rSquared,
  double rmse,
) {
  if (![
        reference,
        exponent,
        maxDistance,
        rSquared,
        rmse,
      ].every((value) => value.isFinite) ||
      !isValidCalibrationReference(reference) ||
      !isValidRangingExponent(exponent) ||
      maxDistance <= 1 ||
      maxDistance > 10 ||
      rSquared <= 0 ||
      rSquared > 1 ||
      rmse < 0 ||
      rmse > 10) {
    return null;
  }
  return LogDistanceCalibration(
    version: 'in-app-v1',
    phoneModel: 'This installation',
    validationReference: 'Measured in this app. Fit metrics are from the captured distance medians.',
    referenceRssiDbm: reference,
    pathLossExponent: exponent,
    minDistanceMeters: 1,
    maxDistanceMeters: maxDistance,
    rssiNoiseDb: math.max(3, rmse),
    rSquared: rSquared,
    fitRmseDb: rmse,
  );
}
