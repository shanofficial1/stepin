import '../engine/motion/experimental_step_cycles.dart';
import '../engine/motion/motion_processor.dart';
import '../infrastructure/motion/motion_source.dart';
import '../infrastructure/motion/motion_trial_store.dart';

ExperimentalStepCycles? createExperimentalStepCycles(
  MotionState state,
  int startNanos,
  int bufferMs,
  StepCycleForest? forest,
) {
  final source = state.isStreaming(MotionSensor.linearAcceleration)
      ? MotionSensor.linearAcceleration
      : state.accelerationSource;
  if (forest == null || source == null) return null;
  return ExperimentalStepCycles(
    startNanos: startNanos,
    bufferMs: bufferMs,
    accelerationSensor: source,
    forest: forest,
  );
}

/// Keeps references to the existing raw rows in callback order. The original
/// Step Test rows retain their existing on-disk layout and baseline ordering.
final class StepCycleBatchLog {
  final _batches = <Map<String, Object?>>[];

  void add(
    MotionBatch batch,
    Map<MotionSample, int> recorded,
    ExperimentalStepCycles cycles,
  ) {
    final rows = <List<int?>>[];
    for (final sample in batch.samples) {
      if (recorded[sample] case final index?) {
        cycles.add(sample, batch.clockNanos);
        rows.add([index, sample.accuracy]);
      }
    }
    _batches.add({
      'bridgeBatchId': batch.bridgeBatchId,
      'clockNanos': batch.clockNanos,
      'droppedBeforeExperiment': batch.samples.length - rows.length,
      'rows': rows,
    });
  }

  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'clock': 'androidElapsedRealtimeNanos',
    'rowColumns': ['sampleIndex', 'androidAccuracy'],
    'rowOrder': 'nativeCallbackOrder',
    'batches': _batches,
  };
}

Future<void> replayStepCycles(
  MotionTrial trial,
  ExperimentalStepCycles cycles, {
  bool Function()? cancelled,
}) async {
  final saved = trial.stepAnalysis?['stepCycleInput'];
  var processed = 0;
  if (saved case {'schemaVersion': 1, 'batches': final List<Object?> batches}) {
    final seen = <int>{};
    for (final batch in batches) {
      if (batch case {
        'clockNanos': final int clock,
        'rows': final List<Object?> rows,
      }) {
        for (final row in rows) {
          if (row case [final int index, int? _]
              when index >= 0 &&
                  index < trial.samples.length &&
                  seen.add(index)) {
            cycles.add(trial.samples[index], clock);
          } else {
            throw const FormatException('Invalid experimental batch row');
          }
        }
      } else {
        throw const FormatException('Invalid experimental batch');
      }
      if (++processed % 64 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (cancelled?.call() == true) return;
      }
    }
    if (seen.length != trial.samples.length) {
      throw const FormatException('Incomplete experimental batch log');
    }
  } else {
    for (final sample in trial.samples) {
      cycles.add(
        sample,
        sample.batchNanos ?? sample.arrivalNanos ?? sample.timestampNanos,
      );
      if (++processed % 512 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (cancelled?.call() == true) return;
      }
    }
  }
  cycles.finish(trial.endNanos);
}
