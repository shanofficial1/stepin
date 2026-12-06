import 'dart:math' as math;

import 'package:way/engine/motion/motion_processor.dart';

import 'step_detection_replay.dart';

/// Encodes a Phase 6 synthetic frame as Phase 5 raw Android samples.
List<MotionSample> rawMotion(
  StepFrame frame, {
  double tilt = 0,
  int offsetNanos = 0,
}) {
  final time = frame.time + offsetNanos;
  final gravityPlusVertical =
      MotionProcessor.gravityMetersPerSecondSquared + frame.vertical!;
  return [
    MotionSample(MotionSensor.rotationVector, time, [
      math.sin(tilt / 2),
      0,
      0,
      math.cos(tilt / 2),
    ]),
    if (frame.gyroSquared case final energy?)
      MotionSample(MotionSensor.gyroscope, time, [0, math.sqrt(energy), 0]),
    MotionSample(MotionSensor.accelerometer, time, [
      frame.horizontal!,
      gravityPlusVertical * math.sin(tilt),
      gravityPlusVertical * math.cos(tilt),
    ]),
  ];
}
