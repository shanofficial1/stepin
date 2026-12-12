import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/step_test_controller.dart';
import 'package:way/app/step_trial_analysis.dart';
import 'package:way/engine/motion/step_detector.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';

void main() {
  final directory = Platform.environment['WAY_ANDROID_REPLAY_DIR'];
  test(
    'replays independently collected Android trial files without tuning',
    () async {
      final files = await Directory(directory!)
          .list(followLinks: false)
          .where((entry) => entry is File && entry.path.endsWith('.jsonl'))
          .cast<File>()
          .toList();
      expect(files, isNotEmpty);
      for (final file in files) {
        final trial = await MotionTrialStore.readExportFile(file);
        expect(
          trial.actualSteps,
          isNotNull,
          reason: 'Enter the independent count for ${trial.label}',
        );
        final replay = (await analyzeRecording(trial))!;
        final prior = trial.stepAnalysis?['algorithms'];
        if (prior is List<Object?>) {
          for (final recorded in prior.whereType<Map<String, Object?>>()) {
            if (recorded['algorithm'] != 'B' ||
                recorded['revision'] !=
                    replay.baseline.summary(null, const [])['revision']) {
              continue;
            }
            final decisions = recorded['decisions'] as List<Object?>;
            expect(
              replay.baseline.decisions.map(
                (event) => (
                  event.timestampNanos,
                  event.outcome.name,
                  event.reason.name,
                ),
              ),
              decisions.cast<Map<String, Object?>>().map(
                (event) => (
                  event['timestampNanos'],
                  event['outcome'],
                  event['reason'],
                ),
              ),
              reason: 'Same-revision replay equality for ${trial.label}',
            );
          }
        }
        final native = NativeStepTrial.fromJson(
          trial.stepAnalysis?['nativeReferences'],
        );
        // ignore: avoid_print
        print(
          'Android recording ${trial.label}: manually counted ${trial.actualSteps}, '
          '${replay.runs.map((run) => '${run.profile.id}=${run.detector.acceptedCount}').join(', ')}, '
          'E=${native?.detectorCount(trial.startNanos, trial.endNanos)}, '
          'F=${native?.counterDelta(trial.startNanos, trial.endNanos)}',
        );
        expect(
          replay.runs.every(
            (run) =>
                run.detector.detectedCount ==
                    run.detector.acceptedCount + run.detector.rejectedCount &&
                run.decisions.every(
                  (decision) =>
                      decision.outcome == StepOutcome.accepted ||
                      run.reasons.containsKey(decision.reason),
                ),
          ),
          isTrue,
        );
      }
    },
    skip: directory == null
        ? 'Set WAY_ANDROID_REPLAY_DIR to a collection of labelled device exports.'
        : false,
  );
}
