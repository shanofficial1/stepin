import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/motion/experimental_imu_aligner.dart';
import 'package:way/engine/motion/experimental_step_cycles.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';

void main() {
  final root = Platform.environment['WAY_PATTERN_REPLAY_DIR'];
  test(
    'extracts synchronized complete cycles on the 45 archived WAY trials',
    () async {
      final modelFile = File('assets/research/step_cycle_forest.json');
      final forest = modelFile.existsSync()
          ? StepCycleForest.fromJson(await modelFile.readAsString())
          : null;
      final rows = <Map<String, Object?>>[];
      final seen = <String>{};
      for (final cohort in ['inputs', 'new']) {
        final files =
            Directory('${root!}/$cohort')
                .listSync()
                .whereType<File>()
                .where((file) => file.path.endsWith('.jsonl'))
                .toList()
              ..sort((a, b) => a.path.compareTo(b.path));
        for (final file in files) {
          if (!seen.add(base64Encode(await file.readAsBytes()))) continue;
          final trial = cohort == 'new'
              ? await _collector(file)
              : await _archive(file);
          for (final buffer in ExperimentalImuAligner.bufferOptions) {
            final experiment = ExperimentalStepCycles(
              startNanos: trial.start,
              bufferMs: buffer,
              accelerationSensor: MotionSensor.linearAcceleration,
              forest: forest,
            );
            for (final sample in trial.samples) {
              experiment.add(
                sample,
                sample.batchNanos ??
                    sample.arrivalNanos ??
                    sample.timestampNanos,
              );
            }
            experiment.finish(trial.end);
            expect(
              experiment.alignment.frames,
              greaterThan(0),
              reason: file.path,
            );
            expect(experiment.alignment.overflowInputs, 0, reason: file.path);
            expect(
              experiment.decisions.every(
                (cycle) => cycle.features.every((x) => x.isFinite),
              ),
              isTrue,
            );
            rows.add({
              'file': file.uri.pathSegments.last,
              'cohort': cohort,
              'activity': trial.activity,
              'steps': trial.steps,
              'startNanos': trial.start,
              'endNanos': trial.end,
              'watermarkMs': buffer,
              'summary': experiment.summary(),
              'cycles': experiment.decisions
                  .map(ExperimentalStepCycles.decisionJson)
                  .toList(),
            });
          }
        }
      }
      expect(seen.length, 45);
      expect(rows.where((row) => row['steps'] == null).length, 30);
      await File('$root/synchronized_step_cycles.json').writeAsString(
        jsonEncode({'features': cycleFeatureNames, 'runs': rows}),
      );
    },
    skip: root == null
        ? 'Set WAY_PATTERN_REPLAY_DIR to the staged research corpus.'
        : false,
  );
}

typedef _Trial = ({
  String activity,
  int? steps,
  int start,
  int end,
  List<MotionSample> samples,
});

Future<_Trial> _archive(File file) async {
  final trial = await MotionTrialStore.readExportFile(file);
  return (
    activity: trial.label,
    steps: trial.actualSteps,
    start: trial.startNanos,
    end: trial.endNanos,
    samples: trial.samples,
  );
}

Future<_Trial> _collector(File file) async {
  final lines = await file.readAsLines();
  final header = jsonDecode(lines.first) as Map<String, dynamic>;
  final start = header['startNanos'] as int, end = header['endNanos'] as int;
  final types = {for (final s in MotionSensor.values) s.name: s};
  final samples = <MotionSample>[];
  for (final line in lines.skip(1)) {
    final row = jsonDecode(line) as Map<String, dynamic>;
    final sensor = types[row['sensor']];
    if (sensor == null) continue;
    final timestamp = row['timestampNanos'] as int;
    final values = row['values'] as List<dynamic>;
    if (timestamp < start || timestamp > end || values.any((v) => v is! num)) {
      continue;
    }
    samples.add(
      MotionSample(sensor, timestamp, [
        for (final v in values) (v as num).toDouble(),
      ], arrivalNanos: math.min(end, row['arrivalNanos'] as int)),
    );
  }
  return (
    activity: header['activityLabel'] as String,
    steps: header['actualSteps'] as int?,
    start: start,
    end: end,
    samples: samples,
  );
}
