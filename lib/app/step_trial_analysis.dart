import 'dart:math' as math;

import '../engine/motion/motion_processor.dart';
import '../engine/motion/relaxed_step_detector.dart';
import '../engine/motion/revision3_step_classifier.dart';
import '../engine/motion/step_detector.dart';
import '../engine/motion/step_detector_config.dart';
import '../engine/motion/step_motion_session.dart';
import '../infrastructure/motion/native_step_source.dart';

enum StepTrialAlgorithm {
  revision1(
    'A',
    'Revision 1 · Causal adaptive peak–valley detection with gyroscope-assisted cycle validation',
  ),
  revision2(
    'B',
    'Revision 2 · Causal adaptive peak–valley detection with gyro-propagated orientation and rotation-aware multi-feature cycle validation',
  ),
  noHandling('C', 'Revision 2 · Handling validation disabled'),
  noPropagation('D', 'Revision 2 · Gyro propagation disabled'),
  ablation('G', 'Revision 2 · Single-feature ablation'),
  revision3('H', 'Revision 3 · ${Revision3StepClassifier.technicalName}'),
  revision4('I', 'Revision 4 · ${Revision4StepDetector.technicalName}'),
  relaxed('K', RelaxedAdaptiveStepDetector.name);

  const StepTrialAlgorithm(this.id, this.title);
  final String id, title;

  StepDetectorConfig configFor(StepDetectorConfig current) => switch (this) {
    revision1 => const StepDetectorConfig(
      enableHandlingValidation: false,
      gyroProjectionAgeNanos: 0,
    ),
    revision2 || ablation || revision3 || revision4 || relaxed => current,
    noHandling => current.withComparisonOverrides(
      enableHandlingValidation: false,
    ),
    noPropagation => current.withComparisonOverrides(gyroProjectionAgeNanos: 0),
  };
}

final class StepTrialAnalysis {
  StepTrialAnalysis(
    this.accelerationSensor, {
    StepDetectorConfig config = const StepDetectorConfig(),
    bool comparison = false,
    StepAblation? ablation,
    bool captureFrames = false,
    bool includeRevision3 = false,
    bool includeRevision4 = false,
    bool includeRelaxed = false,
    MotionSensor? relaxedSource,
  }) : runs = [
         for (final profile in [
           if (comparison) StepTrialAlgorithm.revision1,
           StepTrialAlgorithm.revision2,
           if (comparison) ...[
             StepTrialAlgorithm.noHandling,
             StepTrialAlgorithm.noPropagation,
             if (ablation != null) StepTrialAlgorithm.ablation,
           ],
           if (includeRevision3) StepTrialAlgorithm.revision3,
           if (includeRevision4) StepTrialAlgorithm.revision4,
           if (includeRelaxed) StepTrialAlgorithm.relaxed,
         ])
           StepAlgorithmRun(
             profile,
             profile == StepTrialAlgorithm.relaxed
                 ? relaxedSource ?? accelerationSensor
                 : accelerationSensor,
             profile.configFor(config),
             ablation: profile == StepTrialAlgorithm.ablation ? ablation : null,
             captureFrames:
                 captureFrames && profile == StepTrialAlgorithm.revision2,
           ),
       ];

  final MotionSensor? accelerationSensor;
  final List<StepAlgorithmRun> runs;
  final _lastSeen = <MotionSensor, int>{};
  final maxSensorGaps = <MotionSensor, int>{};
  final droppedByReason = <String, int>{};
  int accelerometerSamples = 0;
  int selectedAccelerationSamples = 0;
  int discardedSamples = 0;
  int discardedAccelerometerSamples = 0;

  StepAlgorithmRun get baseline =>
      runs.firstWhere((run) => run.profile == StepTrialAlgorithm.revision2);
  int get maximumSensorGapNanos => maxSensorGaps.values.fold(0, math.max);

  void add(MotionSample sample, {String? exclusion}) {
    if (sample.sensor == MotionSensor.accelerometer) accelerometerSamples++;
    if (sample.sensor == accelerationSensor) selectedAccelerationSamples++;
    if (exclusion != null || !sample.isValid) {
      final reason = exclusion ?? 'invalidValues';
      discardedSamples++;
      if (sample.sensor == MotionSensor.accelerometer) {
        discardedAccelerometerSamples++;
      }
      droppedByReason.update(reason, (count) => count + 1, ifAbsent: () => 1);
      return;
    }
    final previous = _lastSeen[sample.sensor];
    if (previous == null || sample.timestampNanos > previous) {
      _lastSeen[sample.sensor] = sample.timestampNanos;
      if (previous != null) {
        final dt = sample.timestampNanos - previous;
        maxSensorGaps.update(
          sample.sensor,
          (gap) => math.max(gap, dt),
          ifAbsent: () => dt,
        );
      }
    }
    for (final run in runs) {
      run.add(sample);
    }
  }

  void finish(int time) {
    for (final run in runs) {
      run.finish(time);
    }
  }

  Map<String, Object?> funnel() => {
    'accelerometerSamples': accelerometerSamples,
    'selectedAccelerationSamples': selectedAccelerationSamples,
    'discardedInputs': discardedSamples,
    'discardedAccelerometerInputs': discardedAccelerometerSamples,
    'discardedByReason': droppedByReason,
    'maxSensorGapNanos': maximumSensorGapNanos,
    'maxSensorGapsNanos': {
      for (final entry in maxSensorGaps.entries) entry.key.name: entry.value,
    },
  };
}

final class StepAlgorithmRun {
  StepAlgorithmRun(
    this.profile,
    MotionSensor? acceleration,
    StepDetectorConfig config, {
    this.ablation,
    this.captureFrames = false,
  }) : session = StepMotionSession(
         accelerationSensor: acceleration,
         config: config,
         collectDiagnostics: true,
         legacyHorizontalProjection: profile == StepTrialAlgorithm.revision1,
         ablation: ablation,
         experimentalRevision3: profile == StepTrialAlgorithm.revision3,
         experimentalRevision4: profile == StepTrialAlgorithm.revision4,
         relaxed: profile == StepTrialAlgorithm.relaxed,
       );

  final StepTrialAlgorithm profile;
  final StepMotionSession session;
  final StepAblation? ablation;
  final bool captureFrames;
  final decisions = <StepDecision>[];
  final frames = <ProcessedMotionFrame>[];
  final reasons = <StepReason, int>{};
  final failures = <StepValidationFailure, int>{};
  final closures = <StepClosure, int>{};
  final stages = <StepInputStage, int>{};
  final _clock = Stopwatch();
  int processedCalls = 0;
  int alignedAcceleration = 0;
  int invalidAlignedAcceleration = 0;
  int discardedAcceleration = 0;
  int missingOrientation = 0;
  int staleOrientation = 0;
  int missingOrStaleGyro = 0;
  int invalidGyro = 0;
  ProcessedMotionFrame? _sampleFrame;

  StepDetector get detector => session.detector;
  int get processingMicros => _clock.elapsedMicroseconds;
  int get timeouts =>
      (closures[StepClosure.maximumDuration] ?? 0) +
      (closures[StepClosure.quietTimeout] ?? 0);
  String get name =>
      ablation == null ? profile.title : 'Revision 2 · ${ablation!.label}';

  void add(MotionSample sample) {
    // Linear and raw acceleration remain present in the recording. Only the
    // acceleration input chosen by the production policy enters each detector.
    if (sample.sensor != session.accelerationSensor &&
        sample.sensor != MotionSensor.rotationVector &&
        sample.sensor != MotionSensor.gyroscope) {
      return;
    }
    _sampleFrame = null;
    processedCalls++;
    _clock.start();
    final decision = session.add(sample, onFrame: _receiveFrame);
    _clock.stop();
    if (_sampleFrame case final frame?) {
      _frame(frame);
    } else if (sample.sensor == session.accelerationSensor) {
      discardedAcceleration++;
    }
    if (decision != null) _decision(decision);
  }

  void _receiveFrame(ProcessedMotionFrame frame) => _sampleFrame = frame;

  void _frame(ProcessedMotionFrame frame) {
    if (captureFrames) frames.add(frame);
    switch (frame.aligned.orientation) {
      case OrientationStatus.aligned:
        alignedAcceleration++;
        if (frame.inputStage == StepInputStage.invalid) {
          invalidAlignedAcceleration++;
        }
      case OrientationStatus.missing:
        missingOrientation++;
      case OrientationStatus.stale:
        staleOrientation++;
    }
    final gyro = frame.gyroscope;
    if (gyro == null) {
      missingOrStaleGyro++;
    } else {
      final magnitude = MotionProcessor.vectorMagnitude(gyro);
      if (magnitude * magnitude > detector.config.maximumSquaredRotationInput) {
        invalidGyro++;
      }
    }
    if (frame.inputStage case final stage?) {
      stages.update(stage, (value) => value + 1, ifAbsent: () => 1);
    }
  }

  void _decision(StepDecision decision) {
    decisions.add(decision);
    if (decision.outcome == StepOutcome.rejected) {
      reasons.update(decision.reason, (count) => count + 1, ifAbsent: () => 1);
    }
    if (decision.diagnostics case final details?) {
      closures.update(details.closure, (count) => count + 1, ifAbsent: () => 1);
      for (final failure in details.failures) {
        failures.update(failure, (count) => count + 1, ifAbsent: () => 1);
      }
    }
  }

  void finish(int timestampNanos) {
    if (detector.finish(timestampNanos) case final decision?) {
      _decision(decision);
    }
  }

  Map<String, Object?> summary(int? actual, List<int> footfalls) => {
    'algorithm': profile.id,
    'technicalName': name,
    'revision': switch (profile) {
      StepTrialAlgorithm.revision1 => 1,
      StepTrialAlgorithm.revision3 => 3,
      StepTrialAlgorithm.revision4 => 4,
      StepTrialAlgorithm.relaxed => 'relaxed',
      _ => StepDetectorConfig.revision,
    },
    'config': detector.config.toJson(),
    if (profile == StepTrialAlgorithm.revision3)
      'revision3Thresholds': Revision3StepClassifier.thresholds,
    if (profile == StepTrialAlgorithm.revision4)
      'revision4Thresholds': Revision4StepDetector.thresholds,
    'ablation': ablation?.name,
    'legacyHorizontalProjection': session.legacyHorizontalProjection,
    'accelerationSensor': session.accelerationSensor?.name,
    'alignedAcceleration': alignedAcceleration,
    'invalidAlignedAcceleration': invalidAlignedAcceleration,
    'discardedAcceleration': discardedAcceleration,
    'missingOrientation': missingOrientation,
    'staleOrientation': staleOrientation,
    'missingOrStaleGyroscope': missingOrStaleGyro,
    'invalidGyro': invalidGyro,
    'inputStages': {
      for (final entry in stages.entries) entry.key.name: entry.value,
    },
    'acceptedSteps': detector.acceptedCount,
    'detectedCandidates': detector.detectedCount,
    'rejectedCandidates': detector.rejectedCount,
    'pendingCandidates': detector.pendingCount,
    'closures': {
      for (final entry in closures.entries) entry.key.name: entry.value,
    },
    'timeouts': timeouts,
    'rejectionReasons': {
      for (final entry in reasons.entries) entry.key.name: entry.value,
    },
    'applicableFailures': {
      for (final entry in failures.entries) entry.key.name: entry.value,
    },
    'countError': actual == null ? null : detector.acceptedCount - actual,
    'absoluteCountError': actual == null
        ? null
        : (detector.acceptedCount - actual).abs(),
    'processingCalls': processedCalls,
    'processingMicros': processingMicros,
    'peakToDecisionLatency': peakToDecisionLatency()?.toJson(),
    'contactLatency': latency(footfalls)?.toJson(),
  };

  StepLatency? peakToDecisionLatency() {
    final delays = [
      for (final decision in decisions)
        if (decision.outcome == StepOutcome.accepted)
          decision.latencyNanos / 1e6,
    ]..sort();
    if (delays.isEmpty) return null;
    return (
      matches: delays.length,
      medianMs: delays[(delays.length * .5).ceil() - 1],
      p95Ms: delays[(delays.length * .95).ceil() - 1],
    );
  }

  StepLatency? latency(List<int> footfalls) => stepLatency(footfalls, [
    for (final decision in decisions)
      if (decision.outcome == StepOutcome.accepted)
        (stamp: decision.timestampNanos, delivered: decision.decisionNanos),
  ]);
}

Map<String, Object?> stepDecisionFields(StepDecision decision) {
  final details = decision.diagnostics;
  final evidence = decision.revision3Evidence;
  return {
    'candidateId': decision.candidateId,
    'startNanos': decision.startNanos,
    'timestampNanos': decision.timestampNanos,
    'peakNanos': details?.peakNanos,
    'valleyNanos': details?.valleyNanos,
    'decisionNanos': decision.decisionNanos,
    'latencyNanos': decision.latencyNanos,
    'durationNanos': decision.durationNanos,
    'peak': decision.peak,
    'valley': decision.valley,
    'amplitude': decision.amplitude,
    'verticalRms': decision.verticalRms,
    'horizontalRms': decision.horizontalRms,
    'verticalEnergy': decision.verticalEnergy,
    'horizontalEnergy': decision.horizontalEnergy,
    'positiveNanos': details?.positiveNanos,
    'verticalEnergyShare': details?.verticalEnergyShare,
    'lobeBalance': details?.lobeBalance,
    'crestFactor': details?.crestFactor,
    'gyroscopeEnergy': decision.gyroscopeEnergy,
    'gyroCoverage': details?.gyroCoverage,
    'angularSweep': decision.angularSweep,
    'orientationChange': decision.orientationChange,
    'rotationDetected': decision.rotationDetected,
    'rotationCoupling': decision.rotationCoupling,
    'waveformVariation': decision.waveformVariation,
    'threshold': decision.threshold,
    'confidence': decision.confidence,
    'validationConfidence': details?.confidence,
    'periodic': details?.periodic,
    'closure': details?.closure.name,
    'outcome': decision.outcome.name,
    'reason': decision.reason.name,
    'applicableFailures': details?.failures.map((value) => value.name).toList(),
    if (evidence != null) ...revision3EvidenceFields(evidence),
    if (decision.revision4Evidence case final context?)
      ...revision4EvidenceFields(context),
  };
}

Map<String, Object?> revision3EvidenceFields(Revision3Evidence evidence) => {
  'wristMotionExplained': evidence.rotationExplained,
  'wristLeverMetres': evidence.leverMetres,
  'wristFitCoverage': evidence.rotationFitCoverage,
  'fastCorrelation': evidence.fastCorrelation,
  'slowCorrelation': evidence.slowCorrelation,
  'angularRms': evidence.angularRms,
  'revision3Handling': evidence.handling?.name,
};

Map<String, Object?> revision4EvidenceFields(Revision4Evidence evidence) => {
  'r4Context': evidence.context.name,
  'r4WristFit': evidence.fitExplained,
  'r4LeverMetres': evidence.leverMetres,
  'r4LeverChange': evidence.leverChange,
  'r4DominantAxisShare': evidence.dominantAxisShare,
  'r4AngularRms': evidence.angularRms,
  'r4AngularAccelerationRms': evidence.angularAccelerationRms,
  'r4AngularCorrelation': evidence.angularCorrelation,
  'r4FastCorrelation': evidence.fastCorrelation,
  'r4SlowCorrelation': evidence.slowCorrelation,
  'r4ResidualRatio': evidence.residualRatio,
  'r4ResidualRms': evidence.residualRms,
  'r4HorizontalResidual': evidence.horizontalRms,
};

typedef StepLatency = ({int matches, double medianMs, double p95Ms});

extension StepLatencyJson on StepLatency {
  Map<String, Object?> toJson() => {
    'matches': matches,
    'medianMs': medianMs,
    'p95Ms': p95Ms,
  };
}

/// Match each reference once to the nearest remaining event within ±200 ms.
/// Custom event timestamps locate a peak. Delivery timestamps locate a decision.
StepLatency? stepLatency(
  List<int> references,
  List<({int stamp, int delivered})> events,
) {
  if (references.isEmpty || events.isEmpty) return null;
  const tolerance = 200000000;
  final ordered = [...events]..sort((a, b) => a.stamp.compareTo(b.stamp));
  final latency = <double>[];
  var next = 0;
  for (final reference in references) {
    while (next < ordered.length &&
        ordered[next].stamp < reference - tolerance) {
      next++;
    }
    int? best;
    for (
      var index = next;
      index < ordered.length && ordered[index].stamp <= reference + tolerance;
      index++
    ) {
      if (best == null ||
          (ordered[index].stamp - reference).abs() <
              (ordered[best].stamp - reference).abs()) {
        best = index;
      }
    }
    if (best == null) continue;
    latency.add((ordered[best].delivered - reference) / 1000000);
    next = best + 1;
  }
  if (latency.isEmpty) return null;
  latency.sort();
  return (
    matches: latency.length,
    medianMs: latency[(latency.length * 0.5).ceil() - 1],
    p95Ms: latency[(latency.length * 0.95).ceil() - 1],
  );
}

extension StepAblationLabel on StepAblation {
  String get label => switch (this) {
    StepAblation.adaptiveThreshold => 'Fixed initial amplitude threshold',
    StepAblation.minimumAmplitude => 'Skip amplitude validation gate',
    StepAblation.minimumDuration => 'Skip minimum cycle duration gate',
    StepAblation.valleyToPeak => 'Skip valley-to-peak order and rise-time gate',
    StepAblation.lobeBalance => 'Skip lobe balance gate',
    StepAblation.verticalEnergyShare => 'Skip vertical energy share gate',
    StepAblation.gyroscopeConfidence => 'Remove gyro confidence penalty',
    StepAblation.rotationDominance => 'Skip rotation-dominance gate',
    StepAblation.weakTranslation => 'Skip weak-translation gate',
    StepAblation.waveformVariation => 'Skip waveform variation gate',
    StepAblation.confidenceThreshold => 'Skip minimum confidence gate',
    StepAblation.gyroPropagation => 'Disable gyro propagation',
    StepAblation.sensorAge => 'Double orientation and gyroscope age limits',
  };
}

/// Timestamped events and cumulative readings are never sent to positioning.
final class NativeStepTrial {
  final availability = <NativeStepSensor, NativeStepAvailability>{};
  final readings = <NativeStepReading>[];
  static const readingLimit = 2048;
  int dropped = 0;
  bool disconnected = false;

  void add(NativeStepEvent event) {
    switch (event) {
      case NativeStepState():
        for (final entry in event.sensors.entries) {
          if (entry.value != NativeStepAvailability.inactive ||
              !availability.containsKey(entry.key)) {
            availability[entry.key] = entry.value;
          }
        }
      case NativeStepReading():
        if (readings.length < readingLimit) {
          readings.add(event);
        } else {
          dropped++;
        }
    }
  }

  Iterable<NativeStepReading> _detectorEvents(int start, int end) =>
      readings.where(
        (event) =>
            event.sensor == NativeStepSensor.detector &&
            event.timestampNanos >= start &&
            event.timestampNanos <= end &&
            event.arrivalNanos <= end &&
            event.value == 1,
      );

  int? detectorCount(int start, int end) =>
      availability[NativeStepSensor.detector] ==
          NativeStepAvailability.streaming
      ? _detectorEvents(start, end).length
      : null;

  int? counterDelta(int start, int end) {
    if (availability[NativeStepSensor.counter] !=
        NativeStepAvailability.streaming) {
      return null;
    }
    int? baseline;
    int? latest;
    for (final event in readings) {
      if (event.sensor != NativeStepSensor.counter ||
          event.arrivalNanos > end ||
          event.timestampNanos > end) {
        continue;
      }
      if (event.arrivalNanos <= start && event.timestampNanos <= start) {
        baseline = latest = event.value;
      } else if (latest != null) {
        if (event.value < latest) return null;
        latest = event.value;
      }
    }
    return baseline == null ? null : latest! - baseline;
  }

  StepLatency? latency(int start, int end, List<int> footfalls) =>
      detectorCount(start, end) == null
      ? null
      : stepLatency(footfalls, [
          for (final event in _detectorEvents(start, end))
            (stamp: event.timestampNanos, delivered: event.arrivalNanos),
        ]);

  Map<String, Object?> toJson() => {
    'availability': {
      for (final entry in availability.entries)
        entry.key.name: entry.value.name,
    },
    'readings': readings.map((event) => event.toJson()).toList(),
    'dropped': dropped,
    'disconnected': disconnected,
  };

  static NativeStepTrial? fromJson(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final trial = NativeStepTrial();
    final sensors = json['availability'];
    final readings = json['readings'];
    if (sensors is! Map<String, Object?> ||
        readings is! List<Object?> ||
        readings.length > readingLimit) {
      return null;
    }
    for (final entry in sensors.entries) {
      trial.availability[NativeStepSensor.values.byName(entry.key)] =
          NativeStepAvailability.values.byName(entry.value as String);
    }
    trial.readings.addAll(
      readings.cast<Map<String, Object?>>().map(NativeStepReading.fromJson),
    );
    trial.dropped = json['dropped'] as int? ?? 0;
    trial.disconnected = json['disconnected'] == true;
    return trial;
  }
}
