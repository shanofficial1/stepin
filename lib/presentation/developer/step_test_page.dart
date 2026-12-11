import 'package:flutter/material.dart';

import '../../app/step_test_controller.dart';
import '../../engine/motion/step_detector.dart';
import '../../infrastructure/motion/android_motion_source.dart';
import '../../infrastructure/motion/motion_trial_store.dart';
import '../../infrastructure/motion/pdr_csv_store.dart';
import '../../infrastructure/motion/positioning_trace.dart';
import '../../engine/motion/step_motion_session.dart';

class StepTestPage extends StatefulWidget {
  const StepTestPage({super.key});

  @override
  State<StepTestPage> createState() => _StepTestPageState();
}

class _StepTestPageState extends State<StepTestPage> {
  late final _test = StepTestController(
    androidMotionEvents,
    MotionTrialStore(),
  );
  bool _exporting = false;
  final _csv = DiagnosticCsvStore<DiagnosticCsvTrial>(DiagnosticCsvKind.step);

  Future<void> _export(SavedMotionTrial trial, {bool csv = false}) async {
    setState(() => _exporting = true);
    String? message;
    try {
      var exported = false;
      if (csv) {
        final raw = await _test.store.read(trial.id);
        final trace = PositioningTrace(
          raw.startedAtUtc,
          raw.startNanos,
          rowLimit: MotionTrial.sampleLimit * 3 + 1,
        );
        final session = StepMotionSession(
          accelerationSensor: raw.state.accelerationSource,
          config: _test.config,
        );
        trace.metadata(
          raw.startNanos,
          raw.label,
          raw.actualSteps,
          raw.state.device,
        );
        for (var index = 0; index < raw.samples.length; index++) {
          final sample = raw.samples[index];
          trace.raw(sample);
          final decision = session.add(sample, onFrame: trace.frame);
          if (decision != null) trace.decision(decision, _test.config);
          if ((index + 1) % 512 == 0) {
            await Future<void>.delayed(Duration.zero);
            if (!mounted) return;
          }
        }
        if (session.detector.finish(raw.endNanos) case final decision?) {
          trace.decision(decision, _test.config);
        }
        final export = trace.finish(
          DiagnosticCsvKind.step,
          raw.endNanos,
          raw.end.name,
        );
        await _csv.save(export);
        if (!mounted) return;
        exported = await _csv.export(export.id);
      } else {
        exported = await _test.store.export(trial.id);
      }
      if (exported) message = 'Recording exported';
    } catch (_) {
      message = 'Could not export the recording';
    }
    if (!mounted) return;
    setState(() => _exporting = false);
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  void dispose() {
    _test.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Step Test')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListenableBuilder(
            listenable: _test,
            builder: (context, _) => _controls(),
          ),
          const SizedBox(height: 16),
          ValueListenableBuilder(
            valueListenable: _test.updates,
            builder: (context, _, _) => _readings(),
          ),
          const SizedBox(height: 24),
          ListenableBuilder(
            listenable: _test,
            builder: (context, _) => _recordings(),
          ),
        ],
      ),
    ),
  );

  Widget _controls() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton(
            onPressed: _test.busy || _test.saveFailed || _exporting
                ? null
                : _test.start,
            child: const Text('Start'),
          ),
          OutlinedButton(
            onPressed: _test.running ? _test.stop : null,
            child: const Text('Stop'),
          ),
          TextButton(
            onPressed: _test.busy || _test.saveFailed ? null : _test.reset,
            child: const Text('Reset'),
          ),
          if (_test.saveFailed)
            TextButton(
              onPressed: _test.retrySave,
              child: const Text('Retry save'),
            ),
        ],
      ),
      if (_test.status case final status?) Text(status),
      if (_test.saving) const Text('Saving recording…'),
      if (_test.saveFailed) const Text('Could not save the recording'),
      TextField(
        decoration: const InputDecoration(labelText: 'Test activity'),
        onChanged: (value) => _test.activity = value,
        maxLength: 80,
      ),
      TextField(
        decoration: const InputDecoration(
          labelText: 'Manually counted genuine steps',
        ),
        keyboardType: TextInputType.number,
        onChanged: (value) =>
            _test.groundTruthSteps = switch (int.tryParse(value.trim())) {
              final int count when count >= 0 => count,
              _ => null,
            },
      ),
    ],
  );

  Widget _readings() {
    final detector = _test.detector;
    final accepted = detector?.acceptedCount ?? 0;
    final latest = detector?.latest;
    final motion = _test.motionState;
    final energy = motion == StepMotionState.unavailable
        ? null
        : detector?.gyroscopeEnergy;
    final threshold =
        detector?.adaptiveThreshold ?? _test.config.initialAmplitude;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Accepted steps · $accepted'),
        Text('Rejected candidates · ${detector?.rejectedCount ?? 0}'),
        Text('Total candidates · ${detector?.detectedCount ?? 0}'),
        Text('Pending candidates · ${detector?.pendingCount ?? 0}'),
        Text('Motion state · ${_motionLabel(motion)}'),
        Text(
          'Peak–valley amplitude · ${(detector?.amplitude ?? 0).toStringAsFixed(2)} m/s²',
        ),
        Text(
          'Gyroscope energy · ${energy == null ? '—' : '${energy.toStringAsFixed(2)} (rad/s)²'}',
        ),
        Text('Adaptive threshold · ${threshold.toStringAsFixed(2)} m/s²'),
        Text(
          'Step confidence · ${latest?.confidence.toStringAsFixed(2) ?? '—'}',
        ),
        Text(
          'Latest decision · ${latest == null ? '—' : stepDecisionLabel(latest)}',
        ),
        if (latest != null)
          Text(
            'Candidate ${latest.candidateId} · validation latency '
            '${(latest.latencyNanos / 1000000).toStringAsFixed(0)} ms',
          ),
        if (_test.running) Text('Recorded samples · ${_test.sampleCount}'),
        if (_test.replayLabel case final label?) Text('Replay · $label'),
        if (_test.actualSteps case final actual?)
          Text('Actual steps · $actual · Count error ${accepted - actual}'),
      ],
    );
  }

  Widget _recordings() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Saved recordings', style: Theme.of(context).textTheme.titleMedium),
      if (_test.listFailed)
        const Text('Could not load saved recordings')
      else if (_test.saved.isEmpty)
        const Text('No Motion Test or Step Test recordings'),
      for (final trial in _test.saved)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(trial.label),
          subtitle: Text('${trial.sampleCount} samples'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Replay ${trial.label}',
                onPressed: _test.busy || _test.saveFailed || _exporting
                    ? null
                    : () => _test.replay(trial),
                icon: const Icon(Icons.play_arrow),
              ),
              IconButton(
                tooltip: 'Export ${trial.label}',
                onPressed: _test.busy || _exporting
                    ? null
                    : () => _export(trial),
                icon: const Icon(Icons.download_outlined),
              ),
              IconButton(
                tooltip: 'Export synchronized CSV for ${trial.label}',
                onPressed: _test.busy || _exporting
                    ? null
                    : () => _export(trial, csv: true),
                icon: const Icon(Icons.table_chart_outlined),
              ),
            ],
          ),
        ),
    ],
  );
}

String _motionLabel(StepMotionState state) => switch (state) {
  StepMotionState.unavailable => 'Waiting for aligned acceleration',
  StepMotionState.stationary => 'Stationary',
  StepMotionState.candidate => 'Step candidate',
  StepMotionState.walking => 'Step-like motion',
  StepMotionState.handling => 'Unconfirmed motion',
};

String stepDecisionLabel(StepDecision decision) {
  final reason = switch (decision.reason) {
    StepReason.validatedCycle => 'Validated acceleration cycle',
    StepReason.periodicCycle => 'Validated cycle with consistent cadence',
    StepReason.incompleteCycle => 'Incomplete acceleration cycle',
    StepReason.sensorGap => 'Missing or stale motion samples',
    StepReason.weakAmplitude => 'Below the adaptive amplitude threshold',
    StepReason.duration => 'Cycle duration outside the configured range',
    StepReason.waveform => 'Peak and valley shape inconsistent with a step',
    StepReason.accelerationEnergy =>
      'Implausible vertical energy or impact shape',
    StepReason.offAxisMotion => 'Motion was mostly off-axis',
    StepReason.handlingMotion => 'Low confidence after motion validation',
    StepReason.duplicateImpact => 'Peak too close to the previous step',
    StepReason.weakTranslation =>
      'Weak vertical evidence with mixed-axis motion',
    StepReason.rotationDominant =>
      'Rotational contribution with weak translation',
    StepReason.irregularWaveform =>
      'Excess variation within the acceleration cycle',
  };
  return '${decision.outcome == StepOutcome.accepted ? 'Accepted' : 'Rejected'} · $reason';
}
