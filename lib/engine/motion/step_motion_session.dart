import 'dart:collection';

import 'motion_processor.dart';
import 'step_detector.dart';
import 'step_detector_config.dart';

/// The same causal sensor alignment feeds a live trial and a saved recording.
class StepMotionSession {
  StepMotionSession({
    required this.accelerationSensor,
    StepDetectorConfig config = const StepDetectorConfig(),
  }) : detector = StepDetector(config: config),
       _motion = MotionProcessor(
         maxOrientationAgeNanos: config.orientationAgeNanos,
       );

  final MotionSensor? accelerationSensor;
  final StepDetector detector;
  final MotionProcessor _motion;
  final _gyroscope = ListQueue<({int timestampNanos, double squaredSpeed})>();
  static const _gyroHistoryLimit = 64;

  double? phoneTiltRadiansAt(int timestampNanos, {required int maxAgeNanos}) =>
      _motion.phoneTiltRadiansAt(timestampNanos, maxAgeNanos: maxAgeNanos);

  StepDecision? add(MotionSample sample) {
    final kind = sample.sensor;
    if (kind != accelerationSensor &&
        kind != MotionSensor.rotationVector &&
        kind != MotionSensor.gyroscope) {
      return null;
    }
    if (!_motion.accept(sample)) return null;
    final time = sample.timestampNanos;
    if (kind == MotionSensor.gyroscope) {
      if (_gyroscope.length == _gyroHistoryLimit) _gyroscope.removeFirst();
      final v = sample.values;
      _gyroscope.addLast((
        timestampNanos: time,
        squaredSpeed: v[0] * v[0] + v[1] * v[1] + v[2] * v[2],
      ));
    }
    if (kind != accelerationSensor) return null;
    final acceleration = _motion.verticalAcceleration(sample);
    final oldest = time - detector.config.gyroscopeAgeNanos;
    while (_gyroscope.isNotEmpty && _gyroscope.first.timestampNanos < oldest) {
      _gyroscope.removeFirst();
    }
    double? gyro;
    for (final measurement in _gyroscope) {
      if (measurement.timestampNanos > time) break;
      gyro = measurement.squaredSpeed;
    }
    return detector.add(
      time,
      vertical: acceleration.metersPerSecondSquared,
      horizontal: acceleration.horizontalMetersPerSecondSquared,
      angularSpeedSquared: gyro,
    );
  }
}
