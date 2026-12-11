import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/engine/motion/step_detector.dart';
import 'package:way/engine/motion/step_detector_config.dart';
import 'package:way/engine/motion/step_motion_session.dart';

import '../../fixtures/step_detection_replay.dart';

void main() {
  final walkingFixtures = [
    walking('isolated', [600]),
    walking('double', [560, 600]),
    walking('normal', [580, 600, 560, 600, 580, 580]),
    walking('slow', [960, 1160, 1040, 1240]),
    walking('fast', [360, 380, 360, 400, 380, 360]),
    walking('backward profile', [700, 660, 700, 680], horizontal: 1.0),
    walking('sideways profile', [740, 700, 780, 740], horizontal: 1.45),
    walking(
      'rotating or shaking while walking',
      [600, 620, 600],
      horizontal: 0.95,
      rotation: 5.0,
    ),
    walking('duplicate impact', [340], duplicate: true),
    walking('missing gyro', [600], missingGyro: true),
  ];

  for (final fixture in walkingFixtures) {
    test('accepts expected steps for ${fixture.name}', () {
      final (detector, events) = _replay(fixture);
      expect(
        detector.acceptedCount,
        fixture.contacts.length,
        reason: _reasons(events),
      );
      if (fixture.name == 'isolated') {
        expect(events.single.reason, StepReason.validatedCycle);
      }
      if (fixture.name == 'duplicate impact') {
        expect(
          events.any((event) => event.reason == StepReason.duplicateImpact),
          isTrue,
          reason: _reasons(events),
        );
      }
      if (fixture.name == 'normal') {
        expect(
          events.any((event) => event.reason == StepReason.periodicCycle),
          isTrue,
        );
      }
      for (final step in events.where(
        (event) => event.outcome == StepOutcome.accepted,
      )) {
        expect(step.amplitude, greaterThanOrEqualTo(step.threshold));
        expect(step.durationNanos, greaterThan(0));
        expect(step.confidence, inInclusiveRange(0.65, 1.0));
        expect(step.decisionNanos, greaterThan(step.timestampNanos));
      }
    });
  }

  for (final fixture in quietHandling) {
    test('rejects ${fixture.name}', () {
      final (detector, events) = _replay(fixture);
      expect(detector.acceptedCount, 0, reason: _reasons(events));
      if (fixture.name != 'stationary') {
        expect(detector.rejectedCount, greaterThan(0));
      }
    });
  }

  test('rev 2 rejects weak mixed-axis handling and rotation with wrist translation', () {
    final cases = [
      (
        walking(
          'repeated gentle shake',
          [610, 620, 600],
          vertical: 1.26,
          horizontal: 0.80,
        ),
        StepReason.weakTranslation,
      ),
      (
        walking(
          'small stationary wrist rotation',
          [640, 600],
          vertical: 1.60,
          horizontal: 1.05,
          rotation: 1.4,
        ),
        StepReason.rotationDominant,
      ),
    ];
    for (final (profile, reason) in cases) {
      final handling = StepFixture(profile.name, profile.frames, const []);
      final (baseline, before) = _replay(
        handling,
        config: const StepDetectorConfig(enableHandlingValidation: false),
      );
      expect(baseline.acceptedCount, greaterThan(0), reason: _reasons(before));
      final (improved, after) = _replay(handling);
      expect(improved.acceptedCount, 0, reason: _reasons(after));
      expect(
        after.any((event) => event.reason == reason),
        isTrue,
        reason: _reasons(after),
      );
      expect(improved.detectedCount, improved.rejectedCount);
      expect(improved.pendingCount, 0);
      expect(
        after.map((event) => event.candidateId).toSet(),
        hasLength(after.length),
      );
    }
  });

  test('retains light isolated steps without mandatory periodicity', () {
    final profile = walking(
      'light isolated step',
      [660],
      vertical: 1.45,
      horizontal: 0.15,
    );
    final (detector, events) = _replay(profile);
    expect(detector.acceptedCount, 1, reason: _reasons(events));
  });

  test('rejects tremor-like oscillations and excessive vertical energy', () {
    final tremor = walking(
      'tremor',
      List.filled(22, 120),
      vertical: 1.5,
      horizontal: 1.4,
      rotation: 1.7,
    );
    final violent = walking(
      'large vertical shake',
      [600, 620],
      vertical: 18,
      horizontal: 2.4,
      rotation: 5,
    );
    for (final profile in [tremor, violent]) {
      final (detector, events) = _replay(profile);
      expect(detector.acceptedCount, 0, reason: _reasons(events));
      expect(detector.rejectedCount, greaterThan(0));
    }
    expect(
      _replay(violent).$2.map((event) => event.reason),
      contains(StepReason.accelerationEnergy),
    );
  });

  for (final axis in [
    (x: 1.0, y: 0.0, z: 0.0),
    (x: 0.0, y: 1.0, z: 0.0),
    (x: 0.0, y: 0.0, z: 1.0),
    (x: 0.6, y: 0.0, z: 0.8),
  ]) {
    test(
      'projects lagged orientation using causal gyro for stationary axis $axis',
      () {
        final session = StepMotionSession(
          accelerationSensor: MotionSensor.accelerometer,
        );
        const g = MotionProcessor.gravityMetersPerSecondSquared;
        const omega = 4.0;
        for (var i = 1; i <= 100; i++) {
          final time = i * 20000000;
          final t = time * 1e-9;
          final half = omega * (t - 0.02) / 2;
          session.add(
            MotionSample(MotionSensor.rotationVector, time - 20000000, [
              axis.x * math.sin(half),
              axis.y * math.sin(half),
              axis.z * math.sin(half),
              math.cos(half),
            ]),
          );
          session.add(
            MotionSample(MotionSensor.gyroscope, time, [
              axis.x * omega,
              axis.y * omega,
              axis.z * omega,
            ]),
          );
          final angle = omega * t;
          final c = math.cos(angle), s = math.sin(angle);
          session.add(
            MotionSample(MotionSensor.accelerometer, time, [
              g * (axis.x * axis.z * (1 - c) - axis.y * s),
              g * (axis.y * axis.z * (1 - c) + axis.x * s),
              g * (c + axis.z * axis.z * (1 - c)),
            ]),
            onFrame: (frame) {
              expect(frame.aligned.gyroProjected, isTrue);
              expect(frame.aligned.worldLinear!.z, closeTo(0, 1e-10));
              expect(
                frame.aligned.horizontalMetersPerSecondSquared,
                closeTo(0, 1e-10),
              );
            },
          );
        }
        expect(session.detector.detectedCount, 0);
      },
    );
  }

  test('orientation cancels gravity while the phone rotates and tilts', () {
    final motion = StepMotionSession(
      accelerationSensor: MotionSensor.accelerometer,
    );
    for (var index = 0; index <= 200; index++) {
      final time = index * 20000000;
      final angle = 1.2 * math.sin(index / 9);
      final g = MotionProcessor.gravityMetersPerSecondSquared;
      motion.add(
        MotionSample(MotionSensor.rotationVector, time, [
          math.sin(angle / 2),
          0,
          0,
          math.cos(angle / 2),
        ]),
      );
      motion.add(
        MotionSample(MotionSensor.gyroscope, time, [
          6.67 * math.cos(index / 9),
          0,
          0,
        ]),
      );
      motion.add(
        MotionSample(MotionSensor.accelerometer, time, [
          0,
          g * math.sin(angle),
          g * math.cos(angle),
        ]),
      );
    }
    expect(motion.detector.acceptedCount, 0);
    expect(motion.detector.rejectedCount, 0);
    expect(motion.detector.stateAt(4000000000), StepMotionState.stationary);
    expect(motion.detector.gyroscopeEnergy, greaterThan(0));
  });

  test('no orientation gives no steps, and stale orientation interrupts an open cycle', () {
    final missing = walking('missing orientation', [600], missingTilt: true);
    final (detector, _) = _replay(missing);
    expect(detector.acceptedCount, 0);
    final motion = StepMotionSession(
      accelerationSensor: MotionSensor.linearAcceleration,
    );
    for (var index = 0; index < 25; index++) {
      final time = index * 20000000;
      if (index < 8) {
        motion.add(
          MotionSample(MotionSensor.rotationVector, time, const [0, 0, 0, 1]),
        );
      }
      motion.add(
        MotionSample(MotionSensor.linearAcceleration, time, [
          0,
          0,
          index < 5 ? 0 : -2.8,
        ]),
      );
    }
    expect(motion.detector.acceptedCount, 0);
    expect(motion.detector.latest?.reason, StepReason.sensorGap);
    expect(motion.detector.stateAt(480000000), StepMotionState.unavailable);
  });

  test('trusted cycles adapt the threshold and a long gap clears the candidate and adaptation', () {
    final fixture = walking('trusted', [580, 600, 580]);
    final detector = StepDetector();
    for (final frame in fixture.frames) {
      detector.add(
        frame.time,
        vertical: frame.vertical,
        horizontal: frame.horizontal,
        angularSpeedSquared: frame.gyroSquared,
      );
    }
    expect(detector.acceptedCount, 3);
    expect(
      detector.adaptiveThreshold,
      greaterThan(detector.config.initialAmplitude),
    );
    final time = fixture.frames.last.time;
    detector.add(time + 20000000, vertical: -3, horizontal: 0);
    expect(detector.stateAt(time + 20000000), StepMotionState.candidate);
    final decision = detector.add(time + 500000000, vertical: 4, horizontal: 0);
    expect(decision?.reason, StepReason.sensorGap);
    expect(detector.adaptiveThreshold, detector.config.initialAmplitude);
    expect(detector.add(time + 500000000, vertical: 9, horizontal: 0), isNull);
    expect(detector.acceptedCount, 3);
  });

  test('amplitude floor can be configured for the same recording', () {
    final (detector, _) = _replay(
      walkingFixtures.first,
      config: const StepDetectorConfig(
        initialAmplitude: 6,
        minimumAmplitude: 6,
        maximumAdaptiveAmplitude: 7,
      ),
    );
    expect(detector.acceptedCount, 0);
  });

  test('reports one-to-one synthetic error and decision latency', () {
    const tolerance = 100000000;
    var references = 0;
    var detected = 0;
    var falsePositives = 0;
    var missed = 0;
    final latencyMs = <double>[];
    for (final fixture in [...walkingFixtures, ...quietHandling]) {
      final (_, events) = _replay(fixture);
      final pending = fixture.contacts.toList();
      references += pending.length;
      for (final event in events.where(
        (event) => event.outcome == StepOutcome.accepted,
      )) {
        detected++;
        final match = pending.indexWhere(
          (time) => (time - event.timestampNanos).abs() <= tolerance,
        );
        if (match == -1) {
          falsePositives++;
        } else {
          final contact = pending.removeAt(match);
          latencyMs.add((event.decisionNanos - contact) / 1000000);
        }
      }
      missed += pending.length;
    }
    latencyMs.sort();
    final median = latencyMs[(latencyMs.length / 2).ceil() - 1];
    final p95 = latencyMs[(latencyMs.length * 0.95).ceil() - 1];
    printOnFailure(
      'Synthetic steps expected=$references accepted=$detected '
      'error=${detected - references} false positives=$falsePositives misses=$missed '
      'median decision latency=$median ms p95=$p95 ms',
    );
    // The reporter also emits the measured values on a passing run.
    // ignore: avoid_print
    print(
      'Synthetic steps expected=$references accepted=$detected error=${detected - references} '
      'false positives=$falsePositives misses=$missed median=$median ms p95=$p95 ms',
    );
    expect(detected - references, 0);
    expect(falsePositives, 0);
    expect(missed, 0);
    expect(p95, inInclusiveRange(0, 300));
  });

  test('quantifies unobservable and indistinguishable synthetic controls', () {
    final unobservable = walking('missing orientation', [
      600,
    ], missingTilt: true);
    final (missingDetector, _) = _replay(unobservable);
    final missed = unobservable.contacts.length - missingDetector.acceptedCount;
    final mimic = StepFixture(
      'shake with identical motion readings',
      walkingFixtures.first.frames,
      const [],
    );
    final (mimicDetector, _) = _replay(mimic);
    final falsePositives = mimicDetector.acceptedCount;
    // ignore: avoid_print
    print(
      'Synthetic controls: missing orientation misses=$missed, identical shake false positives=$falsePositives',
    );
    expect(missed, 1);
    expect(falsePositives, 1);
  });
}

(StepDetector, List<StepDecision>) _replay(
  StepFixture fixture, {
  StepDetectorConfig config = const StepDetectorConfig(),
}) {
  final detector = StepDetector(config: config);
  final events = <StepDecision>[];
  for (final frame in fixture.frames) {
    final decision = detector.add(
      frame.time,
      vertical: frame.vertical,
      horizontal: frame.horizontal,
      angularSpeedSquared: frame.gyroSquared,
    );
    if (decision != null) events.add(decision);
  }
  if (detector.finish(fixture.frames.last.time) case final decision?) {
    events.add(decision);
  }
  return (detector, events);
}

String _reasons(List<StepDecision> events) => events
    .map(
      (event) =>
          '${event.timestampNanos ~/ 1000000}ms ${event.reason.name} amplitude=${event.amplitude.toStringAsFixed(2)}',
    )
    .join(', ');
