import 'dart:math' as math;

import 'motion_processor.dart';

enum ImuAlignmentIssue {
  missingAcceleration,
  staleAcceleration,
  missingOrientation,
  staleOrientation,
  missingGyro,
  staleGyro,
}

typedef AlignedImuFrame = ({
  int timestampNanos,
  Vector3 worldLinear,
  Vector3 deviceLinear,
  Vector3 gyro,
});

/// Experimental delayed join. Frames at t use observations only through
/// t + [lookaheadNanos], once the timestamp watermark covers that interval.
final class ExperimentalImuAligner {
  ExperimentalImuAligner({
    required this.startNanos,
    required this.bufferMs,
    required this.accelerationSensor,
    required this.onFrame,
    required this.onGap,
  }) : _next = startNanos {
    if (!bufferOptions.contains(bufferMs)) {
      throw ArgumentError.value(bufferMs, 'bufferMs');
    }
  }

  static const bufferOptions = [20, 40, 60];
  static const gridNanos = 20000000;
  static const lookaheadNanos = 20000000;
  static const maximumAgeNanos = 45000000;
  static const _capacity = 48;

  final int startNanos, bufferMs;
  final MotionSensor accelerationSensor;
  final void Function(AlignedImuFrame frame, int deliveryNanos) onFrame;
  final void Function(ImuAlignmentIssue issue) onGap;
  final _acceleration = <MotionSample>[];
  final _orientation = <MotionSample>[];
  final _gyro = <MotionSample>[];
  int _next;
  int? _newest;
  int _watermark = -1;
  bool _finished = false;
  int acceptedInputs = 0;
  int duplicateInputs = 0;
  int lateInputs = 0;
  int invalidInputs = 0;
  int overflowInputs = 0;
  int interpolatedOrientation = 0;
  int propagatedOrientation = 0;
  int maximumBuffered = 0;
  int frames = 0;
  final gaps = <ImuAlignmentIssue, int>{};

  void add(MotionSample sample, int deliveryNanos) {
    if (_finished) return;
    final queue = switch (sample.sensor) {
      MotionSensor.rotationVector => _orientation,
      MotionSensor.gyroscope => _gyro,
      _ when sample.sensor == accelerationSensor => _acceleration,
      _ => null,
    };
    if (queue == null) return;
    final time = sample.timestampNanos;
    if (!sample.isValid || time < startNanos || time > deliveryNanos) {
      invalidInputs++;
      return;
    }
    var i = queue.length;
    while (i > 0 && queue[i - 1].timestampNanos > time) {
      i--;
    }
    if (i > 0 && queue[i - 1].timestampNanos == time) {
      duplicateInputs++;
      return;
    }
    if (time < _watermark) {
      lateInputs++;
      return;
    }
    if (queue.length == _capacity) {
      // Capacity protects the join against unexpectedly high rates or bursts.
      overflowInputs++;
      return;
    }
    queue.insert(i, sample);
    acceptedInputs++;
    maximumBuffered = math.max(
      maximumBuffered,
      _acceleration.length + _orientation.length + _gyro.length,
    );
    if (time <= (_newest ?? -1)) return;
    _newest = time;
    _watermark = time - bufferMs * 1000000;
    _drain(_watermark - lookaheadNanos - 1, deliveryNanos);
  }

  void finish(int endNanos) {
    if (_finished) return;
    _finished = true;
    final last = _newest;
    if (last != null) _drain(math.min(last, endNanos), endNanos);
  }

  void _drain(int through, int delivered) {
    // A discontinuity cannot produce a cycle. Skip long vacant grid spans.
    if (through - _next > 2000000000) {
      _gap(ImuAlignmentIssue.staleAcceleration);
      _next += ((through - _next - maximumAgeNanos) ~/ gridNanos) * gridNanos;
    }
    while (_next <= through) {
      final time = _next;
      _next += gridNanos;
      _emit(time, delivered);
    }
  }

  void _emit(int time, int delivered) {
    final (a, afterA) = _bracket(_acceleration, time);
    final (q, afterQ) = _bracket(_orientation, time);
    final (w, afterW) = _bracket(_gyro, time);
    if (a == null) return _gap(ImuAlignmentIssue.missingAcceleration);
    if (q == null) return _gap(ImuAlignmentIssue.missingOrientation);
    if (w == null) return _gap(ImuAlignmentIssue.missingGyro);
    final aAge = time - a.timestampNanos;
    final qAge = time - q.timestampNanos;
    final wAge = time - w.timestampNanos;
    if (aAge > maximumAgeNanos) {
      return _gap(ImuAlignmentIssue.staleAcceleration);
    }
    if (qAge > maximumAgeNanos) return _gap(ImuAlignmentIssue.staleOrientation);
    if (wAge > maximumAgeNanos) return _gap(ImuAlignmentIssue.staleGyro);

    final gyro = _vector(w, afterW, time);
    var rotation = _quaternion(q);
    if (qAge > 0 && afterQ != null) {
      rotation = _slerp(
        rotation,
        _quaternion(afterQ),
        qAge / (afterQ.timestampNanos - q.timestampNanos),
      );
      interpolatedOrientation++;
    } else if (qAge > 0 && w.timestampNanos >= q.timestampNanos) {
      final speed = _norm(gyro);
      if (speed > 0 && speed <= 40) {
        final half = speed * qAge * .5e-9;
        final scale = math.sin(half) / speed;
        rotation = _compose(rotation, (
          x: gyro.x * scale,
          y: gyro.y * scale,
          z: gyro.z * scale,
          w: math.cos(half),
        ));
        propagatedOrientation++;
      }
    }
    var device = _vector(a, afterA, time);
    if (accelerationSensor == MotionSensor.accelerometer) {
      final (x: x, y: y, z: z, w: w) = rotation;
      const gravity = MotionProcessor.gravityMetersPerSecondSquared;
      device = (
        x: device.x - gravity * 2 * (x * z - y * w),
        y: device.y - gravity * 2 * (y * z + x * w),
        z: device.z - gravity * (1 - 2 * (x * x + y * y)),
      );
    }
    frames++;
    onFrame((
      timestampNanos: time,
      worldLinear: _rotate(rotation, device),
      deviceLinear: device,
      gyro: gyro,
    ), delivered);
  }

  void _gap(ImuAlignmentIssue issue) {
    gaps.update(issue, (count) => count + 1, ifAbsent: () => 1);
    onGap(issue);
  }

  static (MotionSample?, MotionSample?) _bracket(
    List<MotionSample> queue,
    int time,
  ) {
    while (queue.length > 1 && queue[1].timestampNanos <= time) {
      queue.removeAt(0);
    }
    if (queue.isEmpty || queue.first.timestampNanos > time) return (null, null);
    final next =
        queue.length > 1 && queue[1].timestampNanos - time <= lookaheadNanos
        ? queue[1]
        : null;
    return (queue.first, next);
  }

  static Vector3 _vector(MotionSample sample, MotionSample? next, int time) {
    final a = sample.values;
    if (next == null || sample.timestampNanos == time) {
      return (x: a[0], y: a[1], z: a[2]);
    }
    final b = next.values;
    final mix =
        (time - sample.timestampNanos) /
        (next.timestampNanos - sample.timestampNanos);
    return (
      x: a[0] + mix * (b[0] - a[0]),
      y: a[1] + mix * (b[1] - a[1]),
      z: a[2] + mix * (b[2] - a[2]),
    );
  }

  static RotationQuaternion _quaternion(MotionSample sample) {
    final v = sample.values;
    final norm = v[0] * v[0] + v[1] * v[1] + v[2] * v[2];
    return _unit(
      v[0],
      v[1],
      v[2],
      v.length > 3 ? v[3] : math.sqrt(math.max(0, 1 - norm)),
    );
  }

  static RotationQuaternion _unit(double x, double y, double z, double w) {
    final length = math.sqrt(x * x + y * y + z * z + w * w);
    return (x: x / length, y: y / length, z: z / length, w: w / length);
  }

  static RotationQuaternion _slerp(
    RotationQuaternion a,
    RotationQuaternion b,
    double t,
  ) {
    final dot = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
    final absolute = dot.abs().clamp(0.0, 1.0);
    final angle = math.acos(absolute);
    final sine = math.sin(angle);
    final u = absolute > .9995 ? 1 - t : math.sin((1 - t) * angle) / sine;
    final v =
        (absolute > .9995 ? t : math.sin(t * angle) / sine) *
        (dot < 0 ? -1 : 1);
    return _unit(
      u * a.x + v * b.x,
      u * a.y + v * b.y,
      u * a.z + v * b.z,
      u * a.w + v * b.w,
    );
  }

  static RotationQuaternion _compose(
    RotationQuaternion a,
    RotationQuaternion b,
  ) => (
    x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
    y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
    z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
    w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
  );

  static Vector3 _rotate(RotationQuaternion q, Vector3 v) {
    final (x: x, y: y, z: z, w: w) = q;
    final tx = 2 * (y * v.z - z * v.y),
        ty = 2 * (z * v.x - x * v.z),
        tz = 2 * (x * v.y - y * v.x);
    return (
      x: v.x + w * tx + y * tz - z * ty,
      y: v.y + w * ty + z * tx - x * tz,
      z: v.z + w * tz + x * ty - y * tx,
    );
  }

  static double _norm(Vector3 v) =>
      math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z);

  Map<String, Object> toJson() => {
    'gridMs': gridNanos ~/ 1000000,
    'watermarkMs': bufferMs,
    'interpolationLookaheadMs': lookaheadNanos ~/ 1000000,
    'accelerationSource': accelerationSensor.name,
    'acceptedInputs': acceptedInputs,
    'duplicateInputs': duplicateInputs,
    'lateInputs': lateInputs,
    'invalidInputs': invalidInputs,
    'overflowInputs': overflowInputs,
    'maximumBuffered': maximumBuffered,
    'validFrames': frames,
    'interpolatedOrientation': interpolatedOrientation,
    'propagatedOrientation': propagatedOrientation,
    'alignmentGaps': {
      for (final entry in gaps.entries) entry.key.name: entry.value,
    },
  };
}
