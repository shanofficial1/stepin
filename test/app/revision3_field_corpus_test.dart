import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/step_test_controller.dart';
import 'package:way/app/step_trial_analysis.dart';
import 'package:way/engine/motion/step_detector.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';

const _captures =
    <String, ({int raw, int expected, int revision1, int revision2})>{
      'backwardwalking.jsonl': (
        raw: 1808,
        expected: 5,
        revision1: 6,
        revision2: 3,
      ),
      'Gentlerepeatedshaking.jsonl': (
        raw: 2680,
        expected: 0,
        revision1: 0,
        revision2: 1,
      ),
      'largeshaking.jsonl': (
        raw: 1023,
        expected: 0,
        revision1: 0,
        revision2: 0,
      ),
      'Naturalhandshivering.jsonl': (
        raw: 1971,
        expected: 0,
        revision1: 0,
        revision2: 0,
      ),
      'sidewaywalking.jsonl': (
        raw: 1703,
        expected: 5,
        revision1: 2,
        revision2: 2,
      ),
      'singlestep.jsonl': (raw: 876, expected: 1, revision1: 0, revision2: 0),
      'smallshaking.jsonl': (
        raw: 2363,
        expected: 0,
        revision1: 32,
        revision2: 26,
      ),
      'stationary.jsonl': (raw: 2964, expected: 0, revision1: 0, revision2: 0),
      'X-axisrotation.jsonl': (
        raw: 6616,
        expected: 0,
        revision1: 46,
        revision2: 40,
      ),
    };

void main() {
  final directory = Platform.environment['WAY_REVISION3_CORPUS'];
  test(
    'reproduces the nine Android captures and evaluates experimental Revision 3',
    () async {
      var rows = 0;
      for (final entry in _captures.entries) {
        final reference = entry.value;
        final trial = await MotionTrialStore.readExportFile(
          File('$directory${Platform.pathSeparator}${entry.key}'),
        );
        expect(trial.actualSteps, reference.expected, reason: entry.key);
        expect(trial.samples.length, reference.raw, reason: entry.key);
        rows += trial.samples.length;
        final replay = (await analyzeRecording(trial, includeRevision3: true))!;
        final measured = (await analyzeRecording(
          trial,
          includeRevision3: true,
        ))!;
        final archived = (trial.stepAnalysis!['algorithms'] as List<Object?>)
            .cast<Map<String, Object?>>();
        for (final (profile, expectedCount) in [
          (StepTrialAlgorithm.revision1, reference.revision1),
          (StepTrialAlgorithm.revision2, reference.revision2),
        ]) {
          final run = replay.runs.singleWhere((run) => run.profile == profile);
          final saved = archived.singleWhere(
            (row) => row['algorithm'] == profile.id,
          );
          expect(
            run.detector.acceptedCount,
            expectedCount,
            reason: '${entry.key} ${profile.name}',
          );
          expect(run.detector.acceptedCount, saved['acceptedSteps']);
          expect(
            run.decisions.map(
              (d) => (d.timestampNanos, d.outcome.name, d.reason.name),
            ),
            (saved['decisions'] as List<Object?>)
                .cast<Map<String, Object?>>()
                .map((d) => (d['timestampNanos'], d['outcome'], d['reason'])),
          );
        }
        final runs = measured.runs.where(
          (run) => const {
            StepTrialAlgorithm.revision1,
            StepTrialAlgorithm.revision2,
            StepTrialAlgorithm.revision3,
          }.contains(run.profile),
        );
        for (final run in runs) {
          final firstPass = replay.runs.singleWhere(
            (first) => first.profile == run.profile,
          );
          expect(
            run.decisions.map((d) => (d.timestampNanos, d.outcome, d.reason)),
            firstPass.decisions.map(
              (d) => (d.timestampNanos, d.outcome, d.reason),
            ),
            reason: 'Repeatable ${run.profile.name} decisions on ${entry.key}',
          );
          expect(
            run.detector.detectedCount,
            run.detector.acceptedCount + run.detector.rejectedCount,
          );
          expect(run.detector.pendingCount, 0);
          final lag = run.decisions.map((d) => d.latencyNanos / 1e6).toList()
            ..sort();
          final acceptedLag =
              run.decisions
                  .where((decision) => decision.outcome == StepOutcome.accepted)
                  .map((d) => d.latencyNanos / 1e6)
                  .toList()
                ..sort();
          if (run.profile == StepTrialAlgorithm.revision3 &&
              Platform.environment['WAY_REVISION3_DETAIL'] == '1') {
            for (final event in run.decisions.where(
              (event) => event.revision3Evidence != null,
            )) {
              // ignore: avoid_print
              print(
                jsonEncode({
                  'file': entry.key,
                  'peakSeconds':
                      (event.timestampNanos - trial.startNanos) / 1e9,
                  ...stepDecisionFields(event),
                }),
              );
            }
          }
          double? percentile(List<double> sorted, double p) => sorted.isEmpty
              ? null
              : sorted[math.max(0, (sorted.length * p).ceil() - 1)];
          // ignore: avoid_print
          print(
            jsonEncode({
              'file': entry.key,
              'label': trial.label,
              'expected': reference.expected,
              'raw': reference.raw,
              'revision': run.profile.name,
              'detected': run.detector.acceptedCount,
              'countError': run.detector.acceptedCount - reference.expected,
              'stationaryFalseSteps': reference.expected == 0
                  ? run.detector.acceptedCount
                  : null,
              'candidateCount': run.detector.detectedCount,
              'processingCalls': run.processedCalls,
              'processingMicros': run.processingMicros,
              'rejectionReasons': {
                for (final reason in run.reasons.entries)
                  reason.key.name: reason.value,
              },
              'allDecisionMedianMs': percentile(lag, 0.5),
              'allDecisionP95Ms': percentile(lag, 0.95),
              'acceptedDecisionMedianMs': percentile(acceptedLag, 0.5),
              'acceptedDecisionP95Ms': percentile(acceptedLag, 0.95),
            }),
          );
        }
      }
      expect(rows, 22004);
    },
    skip: directory == null
        ? 'Set WAY_REVISION3_CORPUS to the original nine captures.'
        : false,
  );
}
