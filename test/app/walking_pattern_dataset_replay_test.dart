import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/step_trial_analysis.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/engine/motion/step_detector.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';

const _inferredCounts = {
  'Stationary': 0,
  'Small shaking': 0,
  'Natural hand shivering': 0,
  'Gentle repeated shaking': 0,
  'Large shaking': 0,
  'X-axis rotation': 0,
  'Y-axis rotation': 0,
  'Z-axis rotation': 0,
  'Single step': 1,
  'Two steps': 2,
};

void main() {
  final root = Platform.environment['WAY_PATTERN_REPLAY_DIR'];
  test(
    'replays Revision 2, Revision 4 and Relaxed Adaptive on both corpora',
    () async {
      final rows = <Map<String, Object?>>[];
      final newFiles = _jsonl(Directory('${root!}/new'));
      final oldFiles = _jsonl(Directory('$root/inputs'));
      final seen = <String>{};
      for (final file in newFiles) {
        expect(seen.add(base64Encode(await file.readAsBytes())), isTrue);
        rows.add(await _collector(file));
      }
      for (final file in oldFiles) {
        if (seen.add(base64Encode(await file.readAsBytes()))) {
          rows.add(await _archive(file));
        }
      }

      expect(newFiles.length, 19);
      expect(rows.length, 45);
      expect(rows.map((row) => row['file']).toSet(), hasLength(45));
      expect(
        rows
            .where((row) => row['cohort'] == 'collector')
            .fold<int>(0, (sum, row) => sum + (row['rawSamples'] as int)),
        117890,
      );
      expect(
        rows
            .where((row) => row['cohort'] == 'archive')
            .fold<int>(0, (sum, row) => sum + (row['rawSamples'] as int)),
        64027,
      );
      await File('$root/dart_baselines.json')
          .writeAsString(const JsonEncoder.withIndent('  ').convert(rows));
    },
    skip: root == null
        ? 'Set WAY_PATTERN_REPLAY_DIR to the staged research corpus.'
        : false,
  );
}

List<File> _jsonl(Directory directory) =>
    (directory
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.jsonl'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path)));

Map<String, Object?> _detectors(
  List<MotionSample> samples,
  MotionSensor? accelerationSensor,
  int start,
  int end, {
  MotionSensor? relaxedSource,
}) {
  final analysis = StepTrialAnalysis(
    accelerationSensor,
    captureFrames: true,
    includeRevision4: true,
    includeRelaxed: true,
    relaxedSource: relaxedSource,
  );
  for (final sample in samples) {
    analysis.add(sample);
  }
  analysis.finish(end);
  final frames = analysis.baseline.frames;
  final gyroAges = [
    for (final frame in frames)
      if (frame.gyroscope case final gyro?)
        frame.acceleration.timestampNanos - gyro.timestampNanos,
  ]..sort();
  final orientationAges = [
    for (final frame in frames) ?frame.aligned.orientationAgeNanos,
  ]..sort();
  return {
    'invalidSamples': analysis.discardedSamples,
    'alignment': {
      'accelerationFrames': frames.length,
      'gyroscopeMatches': gyroAges.length,
      'gyroMedianAgeNanos': gyroAges.isEmpty
          ? null
          : gyroAges[gyroAges.length ~/ 2],
      'exactGyroscopeTimestampMatches': gyroAges
          .where((age) => age == 0)
          .length,
      'orientationMedianAgeNanos': orientationAges.isEmpty
          ? null
          : orientationAges[orientationAges.length ~/ 2],
    },
    for (final run in analysis.runs)
      switch (run.profile) {
        StepTrialAlgorithm.revision2 => 'revision2',
        StepTrialAlgorithm.revision4 => 'revision4',
        StepTrialAlgorithm.relaxed => 'relaxed',
        _ => throw StateError('Unexpected detector profile'),
      }: {
        'count': run.detector.acceptedCount,
        'alignedAcceleration': run.alignedAcceleration,
        'missingOrientation': run.missingOrientation,
        'staleOrientation': run.staleOrientation,
        'candidates': run.detector.detectedCount,
        'rejections': {
          for (final entry in run.reasons.entries) entry.key.name: entry.value,
        },
        'acceptedOffsetsNanos': [
          for (final decision in run.decisions)
            if (decision.outcome == StepOutcome.accepted)
              decision.timestampNanos - start,
        ],
      },
  };
}

Future<Map<String, Object?>> _collector(File file) async {
  final lines = await file.readAsLines();
  final header = jsonDecode(lines.first) as Map<String, dynamic>;
  expect(header['format'], 'way.walking.dataset');
  expect(header['schemaVersion'], 1);
  expect(header['clock'], 'androidElapsedRealtimeNanos');
  expect(lines.length - 1, header['sampleCount']);
  final stream = header['sensors'] as Map<String, dynamic>;
  final start = header['startNanos'] as int;
  final end = header['endNanos'] as int;
  final motionByName = {
    for (final sensor in MotionSensor.values) sensor.name: sensor,
  };
  final acceleration = stream['accelerometer']['status'] == 'streaming'
      ? MotionSensor.accelerometer
      : stream['linearAcceleration']['status'] == 'streaming'
      ? MotionSensor.linearAcceleration
      : null;
  final samples = <MotionSample>[];
  final native = <int>[];
  var outside = 0;
  var invalid = 0;
  var unfilteredNative = 0;
  for (final line in lines.skip(1)) {
    final event = jsonDecode(line) as Map<String, dynamic>;
    expect(event['type'], 'sample');
    final name = event['sensor'] as String;
    final timestamp = event['timestampNanos'] as int;
    final values = event['values'] as List<dynamic>;
    if (name == 'stepDetector') {
      unfilteredNative++;
      if (timestamp >= start &&
          timestamp <= end &&
          values.isNotEmpty &&
          values.first == 1) {
        native.add(timestamp - start);
      }
    }
    if (motionByName[name] case final sensor?) {
      if (timestamp < start || timestamp > end) {
        outside++;
        continue;
      }
      if (values.any((value) => value is! num)) {
        invalid++;
        continue;
      }
      samples.add(
        MotionSample(sensor, timestamp, [
          for (final value in values) (value as num).toDouble(),
        ], arrivalNanos: event['arrivalNanos'] as int?),
      );
    }
  }
  final sorted = [...samples]
    ..sort((a, b) {
      final timestamp = a.timestampNanos.compareTo(b.timestampNanos);
      if (timestamp != 0) return timestamp;
      final sensor = b.sensor.index.compareTo(a.sensor.index);
      return sensor != 0
          ? sensor
          : (a.arrivalNanos ?? 0).compareTo(b.arrivalNanos ?? 0);
    });
  final relaxedSource = stream['linearAcceleration']['status'] == 'streaming'
      ? MotionSensor.linearAcceleration
      : acceleration;
  return {
    'file': file.uri.pathSegments.last,
    'cohort': 'collector',
    'activity': header['activityLabel'],
    'actual': header['actualSteps'],
    'inferred': false,
    'rawSamples': header['sampleCount'],
    'imuOutOfRange': outside,
    'imuNonNumeric': invalid,
    'nativeStatus': stream['stepDetector']['status'],
    'unfilteredNativeCount': unfilteredNative,
    'nativeOffsetsNanos': stream['stepDetector']['status'] == 'streaming'
        ? native
        : null,
    'callbackReplay': _detectors(
      samples,
      acceleration,
      start,
      end,
      relaxedSource: relaxedSource,
    ),
    'simulatedBatchReplay': _detectors(
      _batchByArrival(samples),
      acceleration,
      start,
      end,
      relaxedSource: relaxedSource,
    ),
    'timestampReplay': _detectors(
      sorted,
      acceleration,
      start,
      end,
      relaxedSource: relaxedSource,
    ),
  };
}

// Approximate the 40 ms / 64 sample native flush policy on the collector's
// callback clock. The collector has no actual Step Test flush timestamps.
List<MotionSample> _batchByArrival(List<MotionSample> samples) {
  final ordered = <MotionSample>[];
  final pending = <MotionSample>[];
  int? deadline;
  void flush() {
    ordered.addAll(MotionBatch(0, 0, pending).inTimestampOrder());
    pending.clear();
    deadline = null;
  }

  for (final sample in samples) {
    final arrival = sample.arrivalNanos!;
    if (deadline != null && arrival >= deadline!) flush();
    deadline ??= arrival + 40000000;
    pending.add(sample);
    if (pending.length == 64) flush();
  }
  if (pending.isNotEmpty) flush();
  return ordered;
}

Future<Map<String, Object?>> _archive(File file) async {
  final trial = await MotionTrialStore.readExportFile(file);
  final analysis = trial.stepAnalysis;
  final steps = analysis?['nativeReferences'] as Map<String, dynamic>?;
  final status = (steps?['availability'] as Map<String, dynamic>?)?['detector'];
  final nativeAvailable =
      status == 'streaming' &&
      steps?['disconnected'] != true &&
      (steps?['dropped'] ?? 0) == 0;
  final actual = trial.actualSteps ?? _inferredCounts[trial.label];
  expect(actual, isNotNull, reason: trial.label);
  final replay = _detectors(
    trial.samples,
    trial.state.accelerationSource,
    trial.startNanos,
    trial.endNanos,
    relaxedSource:
        trial.samples.any(
          (sample) => sample.sensor == MotionSensor.linearAcceleration,
        )
        ? MotionSensor.linearAcceleration
        : trial.state.accelerationSource,
  );
  final algorithms = analysis?['algorithms'] as List<dynamic>?;
  for (final row in algorithms ?? const []) {
    if (row['algorithm'] == 'B') {
      expect((replay['revision2'] as Map)['count'], row['acceptedSteps']);
    }
    if (row['algorithm'] == 'I') {
      expect((replay['revision4'] as Map)['count'], row['acceptedSteps']);
    }
  }
  return {
    'file': file.uri.pathSegments.last,
    'cohort': 'archive',
    'activity': trial.label,
    'actual': actual,
    'inferred': trial.actualSteps == null,
    'rawSamples': trial.samples.length,
    'nativeStatus': status,
    'nativeOffsetsNanos': nativeAvailable
        ? [
            for (final row in (steps!['readings'] as List<dynamic>))
              if (row['sensor'] == 'detector' &&
                  (row['value'] as num) > 0 &&
                  row['timestampNanos'] >= trial.startNanos &&
                  row['timestampNanos'] <= trial.endNanos)
                (row['timestampNanos'] as int) - trial.startNanos,
          ]
        : null,
    'callbackReplay': replay,
  };
}
