import 'package:flutter/material.dart';

import '../../app/step_test_controller.dart';
import '../../engine/motion/step_detector.dart';
import '../../infrastructure/motion/android_motion_source.dart';
import '../../infrastructure/motion/motion_trial_store.dart';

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

  Future<void> _export(SavedMotionTrial trial) async {
    setState(() => _exporting = true);
    String? message;
    try {
      if (await _test.store.export(trial.id)) message = 'Recording exported';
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
          'Latest decision · ${latest == null ? '—' : _decisionLabel(latest)}',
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

String _decisionLabel(StepDecision decision) {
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
  };
  return '${decision.outcome == StepOutcome.accepted ? 'Accepted' : 'Rejected'} · $reason';
}
