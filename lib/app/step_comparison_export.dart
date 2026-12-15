import 'dart:convert';

import '../engine/motion/experimental_step_cycles.dart';
import '../engine/motion/step_detector.dart';
import '../engine/motion/step_detector_config.dart';
import '../infrastructure/motion/motion_trial_store.dart';
import '../infrastructure/motion/native_step_source.dart';
import '../infrastructure/motion/pdr_csv_store.dart';
import '../infrastructure/motion/positioning_trace.dart';
import 'step_cycle_replay.dart';
import 'step_test_controller.dart';
import 'step_trial_analysis.dart';

Future<DiagnosticCsvTrial?> buildStepComparisonCsv(
  MotionTrial trial, {
  StepDetectorConfig config = const StepDetectorConfig(),
  StepAblation? ablation,
  List<int> footfallOffsetsMs = const [],
  bool Function()? cancelled,
  bool includeRevision3 = false,
  bool includeRevision4 = false,
  bool includeRelaxed = false,
  StepCycleForest? cycleForest,
  int cycleBufferMs = 40,
}) async {
  final replay = await analyzeRecording(
    trial,
    config: config,
    ablation: ablation,
    captureFrames: true,
    includeRevision3: includeRevision3,
    includeRevision4: includeRevision4,
    includeRelaxed: includeRelaxed,
    cancelled: cancelled,
  );
  if (replay == null || cancelled?.call() == true) return null;
  final start = trial.startNanos;
  final end = trial.endNanos;
  final footfalls = footfallOffsetsMs.isEmpty
      ? recordedFootfalls(trial)
      : [
          for (final offset in footfallOffsetsMs)
            if (start + offset * 1000000 <= end) start + offset * 1000000,
        ];
  final trace = PositioningTrace(
    trial.startedAtUtc,
    start,
    rowLimit: MotionTrial.sampleLimit * 3,
  );
  trace.metadata(start, trial.label, trial.actualSteps, trial.state.device);
  trace.record('recording_context', start, {
    'sensor_availability': jsonEncode({
      for (final entry in trial.state.sensors.entries)
        entry.key.name: entry.value.name,
    }),
    'original_live_funnel': jsonEncode(trial.stepAnalysis?['funnel']),
    'recorded_discarded_inputs': trial.rejectedSamples,
    'ground_truth_source':
        trial.stepAnalysis?['groundTruthSource'] ??
        (trial.actualSteps == null ? 'unknown' : 'manual'),
    'ground_truth_footfall_count': footfalls.length,
  });
  for (final timestamp in footfalls) {
    trace.record('ground_truth_footfall', timestamp, {});
  }
  for (var index = 0; index < trial.samples.length; index++) {
    trace.raw(trial.samples[index]);
    if ((index + 1) % 512 == 0) {
      await Future<void>.delayed(Duration.zero);
      if (cancelled?.call() == true) return null;
    }
  }
  for (final frame in replay.baseline.frames) {
    trace.frame(frame);
  }
  for (final run in replay.runs) {
    trace.record('algorithm_summary', end, {
      ..._csvFields(run.summary(trial.actualSteps, footfalls)),
      'result_source': 'custom_replay',
    });
    for (final decision in run.decisions) {
      trace.record('step_decision', decision.decisionNanos, {
        'algorithm': run.profile.id,
        ..._csvFields(stepDecisionFields(decision)),
      });
    }
  }
  final cycles = createExperimentalStepCycles(
    trial.state,
    start,
    cycleBufferMs,
    cycleForest,
  );
  if (cycles != null) {
    await replayStepCycles(trial, cycles, cancelled: cancelled);
    if (cancelled?.call() == true) return null;
    trace.record('algorithm_summary', end, {
      'algorithm': 'J',
      'result_source': 'experimental_cycle_replay',
      'acceptedSteps': cycles.accepted,
      'countError': trial.actualSteps == null
          ? null
          : cycles.accepted - trial.actualSteps!,
      'candidate_feature_columns': jsonEncode(cycleFeatureNames),
      ..._csvFields(cycles.summary()),
    });
    for (final cycle in cycles.decisions) {
      trace.record('experimental_cycle_decision', cycle.deliveryNanos, {
        'algorithm': 'J',
        ..._csvFields(ExperimentalStepCycles.decisionJson(cycle)),
      });
    }
  }
  final native = NativeStepTrial.fromJson(
    trial.stepAnalysis?['nativeReferences'],
  );
  final detectorCount = native?.detectorCount(start, end);
  final counterDelta = native?.counterDelta(start, end);
  for (final (id, kind, value) in [
    ('E', NativeStepSensor.detector, detectorCount),
    ('F', NativeStepSensor.counter, counterDelta),
  ]) {
    trace.record('algorithm_summary', end, {
      'algorithm': id,
      'technicalName': kind == NativeStepSensor.detector
          ? 'Android TYPE_STEP_DETECTOR'
          : 'Android TYPE_STEP_COUNTER trial delta',
      'result_source': 'live_native_reference',
      'native_availability':
          native?.availability[kind]?.name ??
          (native?.disconnected == true ? 'streamUnavailable' : 'notRecorded'),
      'acceptedSteps': value,
      'countError': value == null || trial.actualSteps == null
          ? null
          : value - trial.actualSteps!,
      'contactLatency': kind == NativeStepSensor.detector
          ? jsonEncode(native?.latency(start, end, footfalls)?.toJson())
          : null,
      'native_dropped_rows': native?.dropped,
      'native_stream_disconnected': native?.disconnected,
    });
  }
  if (native != null) {
    for (final reading in native.readings) {
      trace.record('native_step_reference', reading.timestampNanos, {
        'algorithm': reading.sensor == NativeStepSensor.detector ? 'E' : 'F',
        'native_value': reading.value,
        'sensor_arrival_nanos': reading.arrivalNanos,
        'before_trial': reading.sensor == NativeStepSensor.detector
            ? reading.timestampNanos < start
            : reading.arrivalNanos <= start && reading.timestampNanos <= start,
      });
    }
  }
  return trace.finish(DiagnosticCsvKind.step, end, trial.end.name);
}

Map<String, Object?> _csvFields(Map<String, Object?> values) => {
  for (final entry in values.entries)
    entry.key: entry.value is Map || entry.value is List
        ? jsonEncode(entry.value)
        : entry.value,
};
