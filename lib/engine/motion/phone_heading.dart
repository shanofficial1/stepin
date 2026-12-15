import 'dart:math' as math;

import 'motion_processor.dart';

double wrapHeading(double degrees) => degrees % 360;

double mapHeadingOffset(double phoneDegrees, double corridorDegrees) =>
    wrapHeading(corridorDegrees - phoneDegrees);

/// Tilt-compensated azimuth of the forward axis between the phone's top and
/// its rear surface, expressed clockwise from the rotation vector's north.
double? phoneAzimuth(MotionSample sample) {
  if (sample.sensor != MotionSensor.rotationVector || !sample.isValid) {
    return null;
  }
  final values = sample.values;
  final error = values.length == 5 && values[4] >= 0 ? values[4] : null;
  final accuracy = sample.accuracy;
  if ((accuracy != null && accuracy < 2) ||
      (error != null && error > math.pi * 25 / 180) ||
      (accuracy == null && error == null)) {
    return null;
  }
  final [x, y, z, ...] = values;
  final w = values.length >= 4
      ? values[3]
      : math.sqrt(math.max(0, 1 - x * x - y * y - z * z));
  // Multiply the quaternion rotation matrix by (0, 1, -1).
  final east = 2 * (x * y - z * w - x * z - y * w);
  final north = 1 - 2 * (x * x + z * z + y * z - x * w);
  if (east * east + north * north < .08) return null;
  return wrapHeading(math.atan2(east, north) * 180 / math.pi);
}

final class PhoneHeadingFilter {
  static const freshnessNanos = 750000000;
  static const _fallbackPairAgeNanos = 150000000;
  double? degrees;
  int? timestampNanos;
  String? source;
  int? rotationAccuracy, magneticAccuracy;
  double? rotationErrorDegrees;
  MotionSample? _gravity, _magnetic;
  int? _rotationNanos;
  int? _rotationSampleNanos;

  void add(MotionSample sample) {
    final time = sample.timestampNanos;
    if (sample.sensor != MotionSensor.rotationVector &&
        sample.sensor != MotionSensor.accelerometer &&
        sample.sensor != MotionSensor.magnetometer) {
      return;
    }
    if (!sample.isValid) return;
    if (sample.sensor == MotionSensor.rotationVector) {
      if (time <= (_rotationSampleNanos ?? -1)) return;
      _rotationSampleNanos = time;
      rotationAccuracy = sample.accuracy;
      final values = sample.values;
      rotationErrorDegrees = values.length == 5 && values[4] >= 0
          ? values[4] * 180 / math.pi
          : null;
      if (phoneAzimuth(sample) case final value?) {
        _rotationNanos = time;
        _update(value, time, 'Rotation vector');
        return;
      }
      _rotationNanos = null;
    } else if (sample.sensor == MotionSensor.accelerometer) {
      if (time <= (_gravity?.timestampNanos ?? -1)) return;
      _gravity = sample;
    } else if (sample.sensor == MotionSensor.magnetometer) {
      if (time <= (_magnetic?.timestampNanos ?? -1)) return;
      _magnetic = sample;
      magneticAccuracy = sample.accuracy;
    } else {
      return;
    }
    if (_rotationNanos case final stamp? when time - stamp <= freshnessNanos) {
      return;
    }
    final gravity = _gravity;
    final magnetic = _magnetic;
    if (gravity != null &&
        magnetic != null &&
        time - gravity.timestampNanos <= _fallbackPairAgeNanos &&
        time - magnetic.timestampNanos <= _fallbackPairAgeNanos &&
        time >= math.max(gravity.timestampNanos, magnetic.timestampNanos)) {
      final fallback = magneticAzimuth(gravity, magnetic);
      if (fallback != null) {
        _update(
          fallback,
          math.max(gravity.timestampNanos, magnetic.timestampNanos),
          'Accelerometer + magnetometer',
        );
        return;
      }
    }
    if (sample.sensor == MotionSensor.rotationVector) expire();
  }

  void _update(double value, int time, String origin) {
    final previous = timestampNanos;
    if (previous != null && time <= previous) return;
    timestampNanos = time;
    final before = degrees;
    final previousSource = source;
    source = origin;
    if (before == null || previous == null || previousSource != origin) {
      degrees = value;
      return;
    }
    final elapsed = (time - previous) * 1e-9;
    final delta = (value - before + 180) % 360 - 180;
    degrees = wrapHeading(before + delta * (1 - math.exp(-elapsed / .16)));
  }

  void reset() {
    expire();
    _rotationNanos = null;
    _rotationSampleNanos = null;
    _gravity = _magnetic = null;
    rotationAccuracy = magneticAccuracy = null;
    rotationErrorDegrees = null;
  }

  void expire() {
    degrees = null;
    timestampNanos = null;
    source = null;
  }
}

/// Builds the same east/north basis as Android's gravity/geomagnetic rotation
/// matrix, and projects the same phone-forward axis as the rotation vector.
double? magneticAzimuth(MotionSample gravity, MotionSample magnetic) {
  if ((magnetic.accuracy ?? 0) < 2) return null;
  final [gx, gy, gz] = gravity.values;
  final [mx, my, mz] = magnetic.values;
  final g = math.sqrt(gx * gx + gy * gy + gz * gz);
  final m = math.sqrt(mx * mx + my * my + mz * mz);
  if (g < 8 || g > 12 || m < 15 || m > 100) return null;
  final ex = my * gz - mz * gy;
  final ey = mz * gx - mx * gz;
  final ez = mx * gy - my * gx;
  final eastNorm = math.sqrt(ex * ex + ey * ey + ez * ez);
  if (eastNorm < .1 * g * m) return null;
  final east = (ey - ez) / eastNorm;
  final north = (gz * ex - gx * ez - (gx * ey - gy * ex)) / (g * eastNorm);
  if (east * east + north * north < .08) return null;
  return wrapHeading(math.atan2(east, north) * 180 / math.pi);
}
