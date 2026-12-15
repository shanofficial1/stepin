import '../../engine/motion/motion_processor.dart';

enum SensorAvailability { missing, available, streaming, failed }

typedef HeadingDiagnostics = ({
  SensorAvailability? rotationVector,
  SensorAvailability? accelerometer,
  SensorAvailability? magnetometer,
  int? rotationAccuracy,
  int? magneticAccuracy,
  double? rotationErrorDegrees,
  String? source,
});

const HeadingDiagnostics noHeadingDiagnostics = (
  rotationVector: null,
  accelerometer: null,
  magnetometer: null,
  rotationAccuracy: null,
  magneticAccuracy: null,
  rotationErrorDegrees: null,
  source: null,
);

sealed class MotionEvent {
  const MotionEvent(this.clockNanos);

  final int clockNanos;
}

class MotionState extends MotionEvent {
  const MotionState(
    super.clockNanos, {
    required this.sensors,
    required this.device,
    this.session,
    this.startNanos,
  });

  final Map<MotionSensor, SensorAvailability> sensors;
  final Map<String, Object?> device;
  final int? session;
  final int? startNanos;

  bool isStreaming(MotionSensor sensor) =>
      sensors[sensor] == SensorAvailability.streaming;

  MotionSensor? get accelerationSource {
    if (isStreaming(MotionSensor.accelerometer)) {
      return MotionSensor.accelerometer;
    }
    if (isStreaming(MotionSensor.linearAcceleration)) {
      return MotionSensor.linearAcceleration;
    }
    return null;
  }
}

class MotionBatch extends MotionEvent {
  const MotionBatch(
    super.clockNanos,
    this.session,
    this.samples, {
    this.bridgeBatchId,
  });

  final int session;
  final List<MotionSample> samples;
  final int? bridgeBatchId;

  /// Use rotation and gyro before acceleration on ties. Most batches already
  /// arrive in order, so allocate a sorted copy only for an inversion.
  List<MotionSample> inTimestampOrder() {
    for (var index = 1; index < samples.length; index++) {
      if (_compare(samples[index - 1], samples[index]) > 0) {
        return [...samples]..sort(_compare);
      }
    }
    return samples;
  }

  static int _compare(MotionSample a, MotionSample b) {
    final time = a.timestampNanos.compareTo(b.timestampNanos);
    return time != 0 ? time : b.sensor.index.compareTo(a.sensor.index);
  }
}
