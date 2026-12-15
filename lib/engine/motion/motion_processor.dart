import 'dart:collection';
import 'dart:math' as math;

enum MotionSensor {
  accelerometer,
  linearAcceleration,
  gyroscope,
  rotationVector,
  magnetometer,
}

class MotionSample {
  const MotionSample(
    this.sensor,
    this.timestampNanos,
    this.values, {
    this.arrivalNanos,
    this.batchNanos,
    this.accuracy,
  });

  final MotionSensor sensor;
  final int timestampNanos;
  final List<double> values;

  /// Android elapsed time at callback entry, when supplied by the adapter.
  final int? arrivalNanos, batchNanos;
  final int? accuracy;

  bool get isValid {
    if (timestampNanos < 0 || values.any((value) => !value.isFinite)) {
      return false;
    }
    if (sensor != MotionSensor.rotationVector) return values.length == 3;
    if (values.length < 3 || values.length > 5) return false;
    final vectorNorm = _normSquared(values);
    // Three-element legacy vectors encode the positive scalar implicitly.
    if (values.length == 3) return vectorNorm <= 1.001;
    final norm = vectorNorm + values[3] * values[3];
    return norm >= 0.99 && norm <= 1.01;
  }
}

enum OrientationStatus { aligned, missing, stale }

typedef Vector3 = ({double x, double y, double z});
typedef RotationQuaternion = ({double x, double y, double z, double w});

class VerticalAcceleration {
  const VerticalAcceleration({
    required this.timestampNanos,
    required this.orientation,
    required this.magnitudeMetersPerSecondSquared,
    this.orientationAgeNanos,
    this.metersPerSecondSquared,
    this.horizontalMetersPerSecondSquared,
    this.worldLinear,
    this.rotation,
    this.gyroProjected = false,
  });

  final int timestampNanos;
  final OrientationStatus orientation;
  final int? orientationAgeNanos;
  final double? metersPerSecondSquared;
  final double? horizontalMetersPerSecondSquared;
  final double magnitudeMetersPerSecondSquared;
  final Vector3? worldLinear;
  final RotationQuaternion? rotation;
  final bool gyroProjected;
}

/// Aligns device-frame acceleration to the newest received orientation at or
/// before its timestamp. Recreate for every foreground session or replay.
class MotionProcessor {
  MotionProcessor({this.maxOrientationAgeNanos = defaultOrientationAgeNanos});

  static const defaultOrientationAgeNanos = 100000000;
  static const gravityMetersPerSecondSquared = 9.80665;
  static const _orientationCapacity = 64;

  final int maxOrientationAgeNanos;
  final _orientations = ListQueue<MotionSample>();
  final _lastTimestamp = <MotionSensor, int>{};

  double? phoneTiltRadiansAt(int timestampNanos, {required int maxAgeNanos}) {
    if (_orientations.isEmpty) return null;
    final latest = _orientations.last;
    final age = timestampNanos - latest.timestampNanos;
    if (age < 0 || age > maxAgeNanos) return null;
    final q = latest.values;
    final squared = _normSquared(q);
    final norm = q.length >= 4 ? squared + q[3] * q[3] : math.max(1.0, squared);
    // Angle between the phone screen normal and world up.
    final up = 1 - 2 * (q[0] * q[0] + q[1] * q[1]) / norm;
    return math.acos(up.clamp(-1.0, 1.0));
  }

  bool accept(MotionSample sample) {
    final previous = _lastTimestamp[sample.sensor];
    if (!sample.isValid ||
        (previous != null && sample.timestampNanos <= previous)) {
      return false;
    }
    _lastTimestamp[sample.sensor] = sample.timestampNanos;
    if (sample.sensor == MotionSensor.rotationVector) {
      if (_orientations.length == _orientationCapacity) {
        _orientations.removeFirst();
      }
      _orientations.addLast(sample);
    }
    return true;
  }

  VerticalAcceleration verticalAcceleration(
    MotionSample acceleration, {
    MotionSample? gyroscope,
    int maximumProjectionNanos = 0,
    bool legacyHorizontalProjection = false,
  }) {
    assert(
      acceleration.sensor == MotionSensor.accelerometer ||
          acceleration.sensor == MotionSensor.linearAcceleration,
    );
    final newest = _orientations.lastOrNull;
    MotionSample? orientation = newest;
    if (newest != null && newest.timestampNanos > acceleration.timestampNanos) {
      orientation = null;
      for (final candidate in _orientations) {
        if (candidate.timestampNanos > acceleration.timestampNanos) break;
        orientation = candidate;
      }
    }
    final magnitude = vectorMagnitude(acceleration);
    final time = acceleration.timestampNanos;
    if (orientation == null) {
      return VerticalAcceleration(
        timestampNanos: time,
        orientation: OrientationStatus.missing,
        magnitudeMetersPerSecondSquared: magnitude,
      );
    }
    final age = time - orientation.timestampNanos;
    if (age > maxOrientationAgeNanos) {
      return VerticalAcceleration(
        timestampNanos: time,
        orientation: OrientationStatus.stale,
        magnitudeMetersPerSecondSquared: magnitude,
        orientationAgeNanos: age,
      );
    }
    final q = orientation.values;
    final w = q.length >= 4
        ? q[3]
        : math.sqrt(math.max(0, 1 - _normSquared(q)));
    final norm = math.sqrt(_normSquared(q) + w * w);
    var rotation = (
      x: q[0] / norm,
      y: q[1] / norm,
      z: q[2] / norm,
      w: w / norm,
    );
    var projected = false;
    if (gyroscope != null &&
        gyroscope.sensor == MotionSensor.gyroscope &&
        gyroscope.values.length == 3 &&
        age > 0 &&
        age <= maximumProjectionNanos &&
        gyroscope.timestampNanos >= orientation.timestampNanos &&
        gyroscope.timestampNanos <= time) {
      final v = gyroscope.values;
      final speed = math.sqrt(_normSquared(v));
      if (speed > 0 && speed <= 40) {
        final halfAngle = speed * age * 0.5e-9;
        final scale = math.sin(halfAngle) / speed;
        final dx = v[0] * scale, dy = v[1] * scale, dz = v[2] * scale;
        final dw = math.cos(halfAngle);
        final (x: x, y: y, z: z, w: scalar) = rotation;
        // Android gyroscope rates are in the device frame, so compose on the right.
        rotation = (
          x: scalar * dx + x * dw + y * dz - z * dy,
          y: scalar * dy - x * dz + y * dw + z * dx,
          z: scalar * dz + x * dy - y * dx + z * dw,
          w: scalar * dw - x * dx - y * dy - z * dz,
        );
        projected = true;
      }
    }
    final (x: x, y: y, z: z, w: scalar) = rotation;
    final a = acceleration.values;
    final worldX =
        (1 - 2 * (y * y + z * z)) * a[0] +
        2 * (x * y - z * scalar) * a[1] +
        2 * (x * z + y * scalar) * a[2];
    final worldY =
        2 * (x * y + z * scalar) * a[0] +
        (1 - 2 * (x * x + z * z)) * a[1] +
        2 * (y * z - x * scalar) * a[2];
    final worldUp =
        2 * (x * z - y * scalar) * a[0] +
        2 * (y * z + x * scalar) * a[1] +
        (1 - 2 * (x * x + y * y)) * a[2];
    final worldZ = acceleration.sensor == MotionSensor.accelerometer
        ? worldUp - gravityMetersPerSecondSquared
        : worldUp;
    return VerticalAcceleration(
      timestampNanos: time,
      orientation: OrientationStatus.aligned,
      magnitudeMetersPerSecondSquared: magnitude,
      orientationAgeNanos: age,
      metersPerSecondSquared: worldZ,
      horizontalMetersPerSecondSquared: math.sqrt(
        legacyHorizontalProjection
            ? math.max(0, _normSquared(a) - worldUp * worldUp)
            : worldX * worldX + worldY * worldY,
      ),
      worldLinear: (x: worldX, y: worldY, z: worldZ),
      rotation: rotation,
      gyroProjected: projected,
    );
  }

  static double vectorMagnitude(MotionSample sample) =>
      math.sqrt(_normSquared(sample.values));
}

double _normSquared(List<double> v) => v[0] * v[0] + v[1] * v[1] + v[2] * v[2];
