import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/engine/motion/revision3_step_classifier.dart';
import 'package:way/engine/motion/step_detector.dart';

import '../../fixtures/step_detection_replay.dart';

void main() {
  test(
    'a fitted wrist lever explains rotation but leaves independent translation',
    () {
      Revision3Evidence classify({required bool independentTranslation}) {
        final classifier = Revision3StepClassifier()..startCandidate();
        const dtNanos = 20000000, radius = 0.08;
        final start = 1000000000;
        var time = start;
        for (var i = 0; i <= 24; i++) {
          time = start + i * dtNanos;
          final phase = i * 0.14;
          final omega = 4 * math.sin(phase);
          final previous = 4 * math.sin(phase - 0.14);
          final alpha = (omega - previous) / 0.02;
          final gyro = MotionSample(MotionSensor.gyroscope, time, [
            omega,
            0,
            0,
          ]);
          final z = -omega * omega * radius;
          classifier.observe(time, z, gyro);
          classifier.addCandidateSample((
            x: independentTranslation ? 3 * math.sin(i * 0.31) : 0.0,
            y: -alpha * radius,
            z: z,
          ), dtNanos);
        }
        return classifier.classify(
          time: time,
          durationNanos: time - start,
          integratedSeconds: 0.50,
          amplitude: 3,
          threshold: 1.6,
          balance: 0.40,
          verticalShare: 0.45,
          horizontalRms: 1.5,
          waveformVariation: 1.8,
          angularRms: 2.8,
          angularSweep: 1,
        );
      }

      final rotation = classify(independentTranslation: false);
      expect(rotation.rotationExplained, greaterThan(0.90));
      expect(rotation.leverMetres, closeTo(0.08, 0.01));
      expect(rotation.handling, Revision3Handling.wristRotation);
      final mixed = classify(independentTranslation: true);
      expect(mixed.angularRms, rotation.angularRms);
      expect(
        mixed.rotationExplained,
        lessThan(Revision3StepClassifier.minimumRotationExplained),
      );
      expect(mixed.handling, isNull);
    },
  );

  for (final periods in [
    [600],
    [530, 550],
    [370, 400],
    [950, 1100],
  ]) {
    test(
      'accepts independent synthetic translation with rotation for $periods',
      () {
        final detector = StepDetector(
          experimentalRevision3: true,
          collectDiagnostics: true,
        );
        final gait = walking(
          'isolated synthetic pulses',
          periods,
          horizontal: 1.3,
        );
        for (final frame in gait.frames) {
          final omega = 3.5 * math.sin(frame.time * 1e-8);
          detector.add(
            frame.time,
            vertical: frame.vertical,
            horizontal: frame.horizontal,
            angularSpeedSquared: omega * omega,
            gyroscope: MotionSample(MotionSensor.gyroscope, frame.time, [
              omega,
              0,
              0,
            ]),
            deviceLinear: (x: frame.vertical!, y: 0, z: 0),
          );
        }
        expect(detector.acceptedCount, gait.contacts.length);
        expect(detector.latest?.diagnostics?.periodic, isFalse);
        expect(
          detector.latest?.revision3Evidence?.angularRms,
          greaterThan(1.2),
        );
      },
    );
  }
}
