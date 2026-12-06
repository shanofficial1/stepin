import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/motion/motion_processor.dart';

const _gravity = MotionProcessor.gravityMetersPerSecondSquared;

void main() {
  for (final (label, pitch, deviceUpY, deviceUpZ) in [
    ('upright', math.pi / 2, 1.0, 0.0),
    ('45 degrees', math.pi / 4, math.sqrt1_2, math.sqrt1_2),
    ('flat', 0.0, 0.0, 1.0),
  ]) {
    test(
      'stationary raw and linear acceleration are near zero when $label',
      () {
        final processor = MotionProcessor();
        expect(processor.accept(_rotation(0, pitch)), isTrue);
        final raw = MotionSample(MotionSensor.accelerometer, 1, [
          0,
          deviceUpY * _gravity,
          deviceUpZ * _gravity,
        ]);
        const linear = MotionSample(MotionSensor.linearAcceleration, 1, [
          0,
          0,
          0,
        ]);
        for (final sample in [raw, linear]) {
          expect(processor.accept(sample), isTrue);
          final result = processor.verticalAcceleration(sample);
          expect(result.orientation, OrientationStatus.aligned);
          expect(result.metersPerSecondSquared, closeTo(0, 1e-9));
        }
      },
    );
  }

  test('a known upward acceleration stays positive on both sensor paths', () {
    final processor = MotionProcessor();
    // A -90 degree rotation about Y maps device +X to world +Z.
    const orientation = MotionSample(MotionSensor.rotationVector, 0, [
      0,
      -math.sqrt1_2,
      0,
      math.sqrt1_2,
      -1,
    ]);
    expect(processor.accept(orientation), isTrue);
    for (final (sensor, baseline) in [
      (MotionSensor.accelerometer, _gravity),
      (MotionSensor.linearAcceleration, 0.0),
    ]) {
      final sample = MotionSample(sensor, 1, [baseline + 2.5, 3, -1]);
      expect(processor.accept(sample), isTrue);
      expect(
        processor.verticalAcceleration(sample).metersPerSecondSquared,
        closeTo(2.5, 1e-9),
      );
    }
  });

  test(
    'aligns to a causal timestamp and flags stale or missing orientation',
    () {
      const maxAge = MotionProcessor.defaultOrientationAgeNanos;
      final processor = MotionProcessor();
      expect(processor.accept(_rotation(100, 0)), isTrue);
      expect(processor.accept(_rotation(maxAge * 2, math.pi / 2)), isTrue);

      VerticalAcceleration project(int time) => processor.verticalAcceleration(
        MotionSample(MotionSensor.accelerometer, time, const [0, 0, _gravity]),
      );

      expect(project(99).orientation, OrientationStatus.missing);
      expect(project(99).magnitudeMetersPerSecondSquared, _gravity);
      expect(project(100 + maxAge).metersPerSecondSquared, closeTo(0, 1e-9));
      expect(project(101 + maxAge).orientation, OrientationStatus.stale);
      expect(project(101 + maxAge).orientationAgeNanos, maxAge + 1);
      expect(project(101 + maxAge).metersPerSecondSquared, isNull);
      expect(project(maxAge * 2).orientationAgeNanos, 0);
    },
  );

  test(
    'rejects invalid samples, duplicates and old events within a sensor',
    () {
      final processor = MotionProcessor();
      expect(
        processor.accept(
          const MotionSample(MotionSensor.rotationVector, 100, [0, 0, 0, 0]),
        ),
        isFalse,
      );
      expect(
        processor.accept(
          const MotionSample(MotionSensor.rotationVector, 100, [0, 0, 0]),
        ),
        isTrue,
      );
      expect(processor.accept(_rotation(100, 0)), isFalse);
      expect(processor.accept(_rotation(99, 0)), isFalse);
      expect(
        processor.accept(
          const MotionSample(MotionSensor.accelerometer, 90, [
            0,
            double.nan,
            0,
          ]),
        ),
        isFalse,
      );
      expect(
        processor.accept(
          const MotionSample(MotionSensor.gyroscope, 90, [3, 4, 0]),
        ),
        isTrue,
      );
    },
  );
}

MotionSample _rotation(int time, double pitch) => MotionSample(
  MotionSensor.rotationVector,
  time,
  [math.sin(pitch / 2), 0, 0, math.cos(pitch / 2)],
);
