import 'dart:collection';

import 'motion_processor.dart';
import 'relaxed_step_detector.dart';
import 'step_detector.dart';
import 'step_detector_config.dart';

typedef ProcessedMotionFrame = ({
  MotionSample acceleration,
  MotionSample? gyroscope,
  VerticalAcceleration aligned,
  double? filtered,
  int? candidateId,
  double threshold,
  StepInputStage? inputStage,
});

/// The same causal sensor alignment feeds a live trial and a saved recording.
class StepMotionSession {
  StepMotionSession({
    required this.accelerationSensor,
    StepDetectorConfig config = const StepDetectorConfig(),
    bool collectDiagnostics = false,
    StepAblation? ablation,
    this.legacyHorizontalProjection = false,
    bool experimentalRevision3 = false,
    bool experimentalRevision4 = false,
    this.relaxed = false,
    Revision4CandidateSignal revision4Signal =
        Revision4CandidateSignal.compensatedVertical,
  }) : detector = relaxed
           ? RelaxedAdaptiveStepDetector()
           : StepDetector(
               config: config,
               collectDiagnostics: collectDiagnostics,
               ablation: ablation,
               experimentalRevision3: experimentalRevision3,
               experimentalRevision4: experimentalRevision4,
               revision4Signal: revision4Signal,
             ),
       _motion = MotionProcessor(
         maxOrientationAgeNanos: ablation == StepAblation.sensorAge
             ? config.orientationAgeNanos * 2
             : config.orientationAgeNanos,
       );

  final MotionSensor? accelerationSensor;
  final StepDetector detector;
  final bool legacyHorizontalProjection;
  final bool relaxed;
  final MotionProcessor _motion;
  final _gyroscope = ListQueue<MotionSample>();
  static const _gyroHistoryLimit = 64;

  double? phoneTiltRadiansAt(int timestampNanos, {required int maxAgeNanos}) =>
      _motion.phoneTiltRadiansAt(timestampNanos, maxAgeNanos: maxAgeNanos);

  StepDecision? add(
    MotionSample sample, {
    void Function(ProcessedMotionFrame)? onFrame,
  }) {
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
      _gyroscope.addLast(sample);
    }
    if (kind != accelerationSensor) return null;
    final ablation = detector.ablation;
    final oldest =
        time -
        detector.config.gyroscopeAgeNanos *
            (ablation == StepAblation.sensorAge ? 2 : 1);
    while (_gyroscope.isNotEmpty && _gyroscope.first.timestampNanos < oldest) {
      _gyroscope.removeFirst();
    }
    MotionSample? gyro = _gyroscope.lastOrNull;
    if (gyro != null && gyro.timestampNanos > time) {
      gyro = null;
      for (final measurement in _gyroscope) {
        if (measurement.timestampNanos > time) break;
        gyro = measurement;
      }
    }
    final acceleration = _motion.verticalAcceleration(
      sample,
      gyroscope: gyro,
      maximumProjectionNanos: ablation == StepAblation.gyroPropagation
          ? 0
          : detector.config.gyroProjectionAgeNanos,
      legacyHorizontalProjection: legacyHorizontalProjection,
    );
    final v = gyro?.values;
    final experimental =
        detector.experimentalRevision3 || detector.experimentalRevision4;
    final decision = detector.add(
      time,
      vertical:
          acceleration.metersPerSecondSquared ??
          (relaxed
              ? acceleration.magnitudeMetersPerSecondSquared -
                    (kind == MotionSensor.accelerometer
                        ? MotionProcessor.gravityMetersPerSecondSquared
                        : 0)
              : null),
      horizontal:
          acceleration.horizontalMetersPerSecondSquared ?? (relaxed ? 0 : null),
      angularSpeedSquared: v == null
          ? null
          : v[0] * v[0] + v[1] * v[1] + v[2] * v[2],
      orientation: acceleration.rotation,
      gyroscope: experimental ? gyro : null,
      deviceLinear: experimental
          ? _deviceLinear(sample, acceleration.rotation)
          : null,
    );
    onFrame?.call((
      acceleration: sample,
      gyroscope: gyro,
      aligned: acceleration,
      filtered: detector.filteredAcceleration,
      candidateId: decision?.candidateId ?? detector.pendingId,
      threshold: decision?.threshold ?? detector.adaptiveThreshold,
      inputStage: detector.inputStage,
    ));
    return decision;
  }

  Vector3? _deviceLinear(MotionSample sample, RotationQuaternion? rotation) {
    if (rotation == null) return null;
    final values = sample.values;
    if (sample.sensor == MotionSensor.linearAcceleration) {
      return (x: values[0], y: values[1], z: values[2]);
    }
    final (x: x, y: y, z: z, w: w) = rotation;
    const g = MotionProcessor.gravityMetersPerSecondSquared;
    return (
      x: values[0] - 2 * (x * z - y * w) * g,
      y: values[1] - 2 * (y * z + x * w) * g,
      z: values[2] - (1 - 2 * (x * x + y * y)) * g,
    );
  }
}
