import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/step_test_controller.dart';
import 'package:way/app/step_trial_analysis.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/engine/motion/step_detector.dart';
import 'package:way/engine/motion/step_motion_session.dart';
import 'package:way/infrastructure/motion/motion_trial_store.dart';

// Counts here describe the collection protocol. The detector sees only IMU.
const _new = <String, (int expected, bool inferred, int r2, int r3)>{
  'Stationary': (0, true, 0, 0),
  'Small shaking': (0, true, 3, 6),
  'Natural hand shivering': (0, true, 0, 0),
  'Gentle repeated shaking': (0, true, 1, 3),
  'Large shaking': (0, true, 0, 0),
  'X-axis rotation': (0, true, 37, 8),
  'Y-axis rotation': (0, true, 0, 10),
  'Z-axis rotation': (0, true, 0, 0),
  'Single step': (1, true, 0, 1),
  'Two steps': (2, true, 0, 1),
  'Slow walking': (10, false, 1, 2),
  'Normal walking': (10, false, 3, 4),
  'Fast walking': (10, false, 9, 10),
  'Backward walking': (10, false, 0, 5),
  'Sideways walking': (10, false, 1, 7),
  'Walking while shaking': (10, false, 1, 3),
  'Walking while rotating': (10, false, 0, 8),
};

const _original = {
  'backwardwalking.jsonl',
  'Gentlerepeatedshaking.jsonl',
  'largeshaking.jsonl',
  'Naturalhandshivering.jsonl',
  'sidewaywalking.jsonl',
  'singlestep.jsonl',
  'smallshaking.jsonl',
  'stationary.jsonl',
  'X-axisrotation.jsonl',
};

void main() {
  final fresh = Platform.environment['WAY_REVISION4_CORPUS'];
  final original = Platform.environment['WAY_REVISION3_CORPUS'];
  final diagnostics = Platform.environment['WAY_REVISION4_DETAIL'] == '1';
  for (final (group, directory) in [('new', fresh), ('original', original)]) {
    test(
      'replays the $group physical corpus and confirms archived decisions',
      () async {
        final files =
            Directory(directory!)
                .listSync()
                .whereType<File>()
                .where(
                  (file) => group == 'original'
                      ? _original.contains(file.uri.pathSegments.last)
                      : file.path.toLowerCase().endsWith('.jsonl'),
                )
                .toList()
              ..sort((left, right) => left.path.compareTo(right.path));
        final unique = <String>{};
        final labels = <String>{};
        var rows = 0;
        for (final file in files) {
          // Exact byte identity, independent of basename or trial label.
          if (!unique.add(base64Encode(await file.readAsBytes()))) continue;
          final trial = await MotionTrialStore.readExportFile(file);
          final protocol = group == 'new' ? _new[trial.label]! : null;
          final expected = protocol?.$1 ?? trial.actualSteps!;
          final inferred = protocol?.$2 ?? false;
          expect(labels.add(trial.label), isTrue, reason: file.path);
          expect(trial.actualSteps, inferred ? null : expected);
          rows += trial.samples.length;
          if (diagnostics) {
            final profiles = <String, Object>{};
            for (final signal in Revision4CandidateSignal.values) {
              final session = StepMotionSession(
                accelerationSensor: trial.state.accelerationSource,
                experimentalRevision4: true,
                revision4Signal: signal,
              );
              for (final sample in trial.samples) {
                session.add(sample);
              }
              session.detector.finish(trial.endNanos);
              profiles[signal.name] = {
                'candidates': session.detector.detectedCount,
                'accepted': session.detector.acceptedCount,
              };
            }
            // ignore: avoid_print
            print(
              jsonEncode({
                'group': group,
                'label': trial.label,
                'signals': profiles,
              }),
            );
          }
          final replay = (await analyzeRecording(
            trial,
            includeRevision3: true,
            includeRevision4: true,
          ))!;
          final measured = (await analyzeRecording(
            trial,
            includeRevision3: true,
            includeRevision4: true,
          ))!;
          final archive = (trial.stepAnalysis!['algorithms'] as List<Object?>)
              .cast<Map<String, Object?>>();
          for (final run in measured.runs.where(
            (run) => const ['A', 'B', 'H', 'I'].contains(run.profile.id),
          )) {
            final reference = replay.runs.singleWhere(
              (other) => other.profile == run.profile,
            );
            expect(
              run.decisions.map(
                (d) => (d.timestampNanos, d.decisionNanos, d.outcome, d.reason),
              ),
              reference.decisions.map(
                (d) => (d.timestampNanos, d.decisionNanos, d.outcome, d.reason),
              ),
              reason: 'Stable replay for ${trial.label} ${run.profile.name}',
            );
            final recorded = archive.where(
              (row) => row['algorithm'] == run.profile.id,
            );
            if (recorded.isNotEmpty) {
              final saved = recorded.single;
              expect(run.detector.acceptedCount, saved['acceptedSteps']);
              expect(
                run.decisions.map(
                  (d) => (d.timestampNanos, d.outcome.name, d.reason.name),
                ),
                (saved['decisions'] as List<Object?>)
                    .cast<Map<String, Object?>>()
                    .map(
                      (d) => (d['timestampNanos'], d['outcome'], d['reason']),
                    ),
                reason: '${trial.label} ${run.profile.name}',
              );
            }
            if (protocol != null) {
              if (run.profile == StepTrialAlgorithm.revision2) {
                expect(run.detector.acceptedCount, protocol.$3);
              }
              if (run.profile == StepTrialAlgorithm.revision3) {
                expect(run.detector.acceptedCount, protocol.$4);
              }
            }
            expect(
              run.detector.detectedCount,
              run.detector.acceptedCount + run.detector.rejectedCount,
            );
            final accepted = run.decisions
                .where((d) => d.outcome == StepOutcome.accepted)
                .toList();
            final correlations = run.profile == StepTrialAlgorithm.revision3;
            final gyro = correlations
                ? trial.samples
                      .where(
                        (sample) => sample.sensor == MotionSensor.gyroscope,
                      )
                      .toList()
                : const <MotionSample>[];
            final shares = [
              if (correlations)
                for (final decision in accepted)
                  if (_axisShare(gyro, decision) case final double share) share,
            ]..sort();
            final lag = accepted.map((d) => d.latencyNanos / 1e6).toList()
              ..sort();
            double? percentile(double p) =>
                lag.isEmpty ? null : lag[(lag.length * p).ceil() - 1];
            // ignore: avoid_print
            print(
              jsonEncode({
                'group': group,
                'file': file.uri.pathSegments.last,
                'label': trial.label,
                'expected': expected,
                'expectedSource': inferred ? 'protocol' : 'recorded',
                'raw': trial.samples.length,
                'revision': run.profile.id,
                'detected': accepted.length,
                'absoluteError': (expected - accepted.length).abs(),
                'stationaryFalseSteps': expected == 0 ? accepted.length : null,
                'candidateCount': run.detector.detectedCount,
                'processingMicros': run.processingMicros,
                'processedCalls': run.processedCalls,
                'medianMs': percentile(.5),
                'p95Ms': percentile(.95),
                'rejections': run.reasons.map((k, v) => MapEntry(k.name, v)),
                'rotationDetected': accepted
                    .where((d) => d.rotationDetected)
                    .length,
                'fastCorrelationAvailable': accepted
                    .where(
                      (d) =>
                          (d.revision3Evidence?.fastCorrelation ??
                              d.revision4Evidence?.fastCorrelation) !=
                          null,
                    )
                    .length,
                'slowCorrelationAvailable': accepted
                    .where(
                      (d) =>
                          (d.revision3Evidence?.slowCorrelation ??
                              d.revision4Evidence?.slowCorrelation) !=
                          null,
                    )
                    .length,
                if (shares.isNotEmpty)
                  'medianAcceptedAxisShare':
                      (shares[(shares.length - 1) ~/ 2] +
                          shares[shares.length ~/ 2]) /
                      2,
              }),
            );
            if (run.profile == StepTrialAlgorithm.revision4 && diagnostics) {
              for (final decision in run.decisions) {
                // ignore: avoid_print
                print(
                  jsonEncode({
                    'group': group,
                    'label': trial.label,
                    'peakSeconds':
                        (decision.timestampNanos - trial.startNanos) / 1e9,
                    ...stepDecisionFields(decision),
                  }),
                );
              }
            }
          }
        }
        expect(rows, group == 'new' ? 42023 : 22004);
        expect(unique.length, group == 'new' ? 17 : 9);
        if (group == 'new') {
          expect(labels, _new.keys.toSet());
          expect(files.length - unique.length, inInclusiveRange(0, 1));
        }
      },
      skip: directory == null
          ? 'Set the $group Android corpus directory.'
          : false,
    );
  }
}

double? _axisShare(List<MotionSample> gyro, StepDecision decision) {
  final start = decision.startNanos;
  if (start == null) return null;
  var x = 0.0, y = 0.0, z = 0.0;
  MotionSample? previous;
  for (final sample in gyro) {
    final prior = previous;
    previous = sample;
    if (sample.timestampNanos <= start) continue;
    if (prior == null || prior.timestampNanos >= decision.decisionNanos) break;
    final dt =
        math.min(decision.decisionNanos, sample.timestampNanos) -
        math.max(start, prior.timestampNanos);
    if (dt <= 0 || sample.timestampNanos - prior.timestampNanos > 100000000) {
      continue;
    }
    final v = prior.values;
    x += dt * v[0] * v[0];
    y += dt * v[1] * v[1];
    z += dt * v[2] * v[2];
  }
  final total = x + y + z;
  return total > 0 ? math.max(x, math.max(y, z)) / total : null;
}
