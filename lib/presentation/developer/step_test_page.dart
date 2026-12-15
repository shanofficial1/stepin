import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/step_comparison_export.dart';
import '../../app/step_test_controller.dart';
import '../../app/step_trial_analysis.dart';
import '../../engine/motion/experimental_imu_aligner.dart';
import '../../engine/motion/experimental_step_cycles.dart';
import '../../engine/motion/motion_processor.dart';
import '../../engine/motion/step_detector.dart';
import '../../infrastructure/motion/android_motion_source.dart';
import '../../infrastructure/motion/motion_trial_store.dart';
import '../../infrastructure/motion/native_step_source.dart';
import '../../infrastructure/motion/pdr_csv_store.dart';

class StepTestPage extends StatefulWidget {
  const StepTestPage({super.key});

  @override
  State<StepTestPage> createState() => _StepTestPageState();
}

class _StepTestPageState extends State<StepTestPage> {
  late final _test = StepTestController(
    androidMotionEvents,
    MotionTrialStore(),
    nativeEvents: androidNativeStepEvents,
  );
  bool _exporting = false;
  bool _requestingPermission = false;
  bool _loadingCycleForest = false;
  StepCycleForest? _loadedForest;
  String? _cycleLoadError;
  String? _permissionMessage;
  String? _footfallError;
  String? _countErrorText;
  final _footfallText = TextEditingController();
  final _countText = TextEditingController();
  static const _activities = [
    'Stationary',
    'Small shaking',
    'Natural hand shivering',
    'Gentle repeated shaking',
    'Large shaking',
    'X-axis rotation',
    'Y-axis rotation',
    'Z-axis rotation',
    'Single step',
    'Two steps',
    'Slow walking',
    'Normal walking',
    'Fast walking',
    'Walking while shaking',
    'Walking while rotating',
    'Backward walking',
    'Sideways walking',
  ];
  final _csv = DiagnosticCsvStore<DiagnosticCsvTrial>(DiagnosticCsvKind.step);

  void _clearFootfalls() {
    _footfallText.clear();
    _footfallError = null;
    _test.footfallOffsetsMs = const [];
  }

  void _clearTrialEntry() {
    _countText.clear();
    _countErrorText = null;
    _test.groundTruthSteps = null;
    _clearFootfalls();
  }

  Future<void> _replay(SavedMotionTrial trial) {
    if (_test.replayId != trial.id) _clearFootfalls();
    return _test.replay(trial);
  }

  Future<void> _editGroundTruth(SavedMotionTrial summary) async {
    try {
      final trial = await _test.store.read(summary.id);
      if (!mounted || _test.busy) return;
      final annotation = await showDialog<(int?, List<int>)>(
        context: context,
        builder: (_) => _TrialGroundTruthDialog(trial),
      );
      if (annotation == null || !mounted) return;
      await _test.saveGroundTruth(trial, annotation.$1, annotation.$2);
      if (mounted) _footfallText.clear();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save ground truth')),
      );
    }
  }

  Future<void> _requestPermission() async {
    setState(() => _requestingPermission = true);
    var result = 'unavailable';
    try {
      result = await requestNativeStepPermission();
    } catch (_) {
      // The custom comparison is available without native step sensors.
    }
    if (!mounted) return;
    setState(() {
      _requestingPermission = false;
      _permissionMessage = switch (result) {
        'granted' => 'Activity recognition allowed. Sensor availability is checked when recording starts.',
        'denied' =>
          'Activity recognition denied. Custom detectors remain available.',
        'missing' => 'This device has no native Android step sensors.',
        _ => 'Android step sensor permission is unavailable.',
      };
    });
  }

  Future<void> _export(SavedMotionTrial trial, {bool csv = false}) async {
    setState(() => _exporting = true);
    String? message;
    try {
      var exported = false;
      if (csv) {
        final raw = await _test.store.read(trial.id);
        if (!mounted) return;
        final export = await buildStepComparisonCsv(
          raw,
          config: _test.config,
          includeRevision3: _test.includeRevision3,
          includeRevision4: _test.includeRevision4,
          includeRelaxed: _test.includeRelaxed,
          cycleForest: _test.comparisonEnabled ? _test.cycleForest : null,
          cycleBufferMs: _test.cycleBufferMs,
          ablation: _test.ablation,
          footfallOffsetsMs: _test.replayId == trial.id
              ? _test.footfallOffsetsMs
              : const [],
          cancelled: () => !mounted,
        );
        if (export == null || !mounted) return;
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

  Future<void> _toggleCycles(bool enabled) async {
    if (!enabled) {
      setState(() => _test.cycleForest = null);
      return;
    }
    setState(() {
      _loadingCycleForest = true;
      _cycleLoadError = null;
    });
    try {
      _loadedForest ??= StepCycleForest.fromJson(
        await rootBundle.loadString('assets/research/step_cycle_forest.json'),
      );
      if (mounted) _test.cycleForest = _loadedForest;
    } catch (_) {
      _cycleLoadError = 'Could not load the experimental cycle forest.';
    } finally {
      if (mounted) setState(() => _loadingCycleForest = false);
    }
  }

  @override
  void dispose() {
    _footfallText.dispose();
    _countText.dispose();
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
            onPressed:
                _test.busy ||
                    _test.saveFailed ||
                    _exporting ||
                    _requestingPermission ||
                    _loadingCycleForest
                ? null
                : () {
                    if (_test.replayId != null) _clearFootfalls();
                    _test.start(countdown: 3);
                  },
            child: const Text('Start'),
          ),
          OutlinedButton(
            onPressed: _test.running
                ? () {
                    _test.stop();
                    setState(_clearTrialEntry);
                  }
                : null,
            child: const Text('Stop'),
          ),
          TextButton(
            onPressed: _test.busy || _test.saveFailed
                ? null
                : () {
                    _clearTrialEntry();
                    _test.reset();
                  },
            child: const Text('Reset'),
          ),
          if (_test.saveFailed)
            TextButton(
              onPressed: _test.retrySave,
              child: const Text('Retry save'),
            ),
        ],
      ),
      if (_test.countdownSeconds > 0)
        Semantics(
          liveRegion: true,
          child: Text(
            'Recording starts in ${_test.countdownSeconds}',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
        ),
      if (_test.status case final status?) Text(status),
      if (_test.saving) const Text('Saving recording…'),
      if (_test.saveFailed) const Text('Could not save the recording'),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Algorithm Comparison'),
        value: _test.comparisonEnabled,
        onChanged: _test.busy || _exporting || _requestingPermission
            ? null
            : (value) => setState(() => _test.comparisonEnabled = value),
      ),
      if (_test.comparisonEnabled) ...[
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Include Relaxed Adaptive Step Detector'),
          value: _test.includeRelaxed,
          onChanged: _test.busy || _exporting
              ? null
              : (enabled) => setState(() => _test.includeRelaxed = enabled),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Include experimental Revision 3'),
          value: _test.includeRevision3,
          onChanged: _test.busy || _exporting
              ? null
              : (enabled) => setState(() => _test.includeRevision3 = enabled),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Include experimental Revision 4'),
          value: _test.includeRevision4,
          onChanged: _test.busy || _exporting
              ? null
              : (enabled) => setState(() => _test.includeRevision4 = enabled),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Include synchronized step cycles'),
          subtitle: Text(_cycleLoadError ?? 'Experimental Random Forest'),
          value: _test.cycleForest != null,
          onChanged: _test.busy || _exporting || _loadingCycleForest
              ? null
              : _toggleCycles,
        ),
        if (_test.cycleForest != null)
          DropdownButtonFormField<int>(
            initialValue: _test.cycleBufferMs,
            decoration: const InputDecoration(
              labelText: 'Sensor timestamp buffer',
            ),
            items: [
              for (final ms in ExperimentalImuAligner.bufferOptions)
                DropdownMenuItem(value: ms, child: Text('$ms ms')),
            ],
            onChanged: _test.busy || _exporting
                ? null
                : (ms) => setState(() => _test.cycleBufferMs = ms!),
          ),
        OutlinedButton(
          onPressed: _test.busy || _exporting || _requestingPermission
              ? null
              : _requestPermission,
          child: const Text('Allow Android step sensors'),
        ),
        if (_permissionMessage case final message?) Text(message),
        DropdownButtonFormField<StepAblation>(
          initialValue: _test.ablation,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Optional single-feature ablation',
          ),
          items: [
            const DropdownMenuItem(child: Text('None')),
            for (final ablation in StepAblation.values)
              DropdownMenuItem(
                value: ablation,
                child: Text(ablation.label, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: _test.busy || _exporting
              ? null
              : (value) => setState(() => _test.ablation = value),
        ),
      ],
      DropdownButtonFormField<String>(
        initialValue: _test.activity,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Test activity'),
        items: [
          for (final activity in _activities)
            DropdownMenuItem(value: activity, child: Text(activity)),
        ],
        onChanged: _test.busy || _exporting
            ? null
            : (value) {
                if (value != null) _test.activity = value;
              },
      ),
      TextField(
        controller: _countText,
        decoration: InputDecoration(
          labelText: 'Manually counted genuine steps',
          helperText: 'Enter 0 for no steps or leave blank if unknown',
          errorText: _countErrorText,
        ),
        keyboardType: TextInputType.number,
        onChanged: (value) => setState(() {
          try {
            _test.groundTruthSteps = parseStepCount(value);
            _countErrorText = null;
          } on FormatException catch (error) {
            _test.groundTruthSteps = null;
            _countErrorText = error.message;
          }
        }),
      ),
      if (_test.replayId == null)
        TextField(
          controller: _footfallText,
          decoration: InputDecoration(
            labelText: 'Footfall offsets in ms (optional)',
            helperText: 'Comma-separated times from the recording cue',
            errorText: _footfallError,
          ),
          onChanged: (value) => setState(() {
            try {
              _test.footfallOffsetsMs = parseFootfallOffsets(value);
              _footfallError = null;
            } on FormatException catch (error) {
              _test.footfallOffsetsMs = const [];
              _footfallError = error.message;
            }
          }),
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
        if (latest != null)
          Text(
            'Peak ${latest.peak?.toStringAsFixed(2) ?? '—'} · '
            'Valley ${latest.valley?.toStringAsFixed(2) ?? '—'} m/s² · '
            '${(latest.durationNanos / 1000000).round()} ms',
          ),
        if (_test.running) Text('Recorded samples · ${_test.sampleCount}'),
        if (_test.replayLabel case final label?) Text('Replay · $label'),
        if (_test.actualSteps case final actual?)
          Text('Actual steps · $actual · Count error ${accepted - actual}'),
        if (_test.analysis case final analysis?) _funnel(analysis),
        if (_test.comparisonEnabled) ..._comparisons(),
      ],
    );
  }

  Widget _funnel(StepTrialAnalysis analysis) {
    final run = analysis.baseline;
    final stages = run.stages;
    final recorded = _test.recordedFunnel;
    final discarded = recorded?['discardedInputs'] ?? analysis.discardedSamples;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('Detection funnel'),
      subtitle: Text(
        '${run.alignedAcceleration} aligned · ${run.detector.detectedCount} generated',
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Accelerometer samples · ${recorded?['accelerometerSamples'] ?? analysis.accelerometerSamples}',
        ),
        Text(
          'Selected acceleration inputs · ${recorded?['selectedAccelerationSamples'] ?? analysis.selectedAccelerationSamples}',
        ),
        Text(
          'Valid aligned acceleration · ${run.alignedAcceleration - run.invalidAlignedAcceleration}',
        ),
        Text(
          'Discarded raw inputs · $discarded · Dropped duplicate/out-of-order acceleration · ${run.discardedAcceleration} · Invalid aligned acceleration · ${run.invalidAlignedAcceleration}',
        ),
        Text(
          'Missing orientation · ${run.missingOrientation} · Stale orientation · ${run.staleOrientation}',
        ),
        Text(
          'Missing or stale gyroscope · ${run.missingOrStaleGyro} · Invalid gyro · ${run.invalidGyro}',
        ),
        Text(
          'Maximum sensor timestamp gap · ${(analysis.maximumSensorGapNanos / 1000000).toStringAsFixed(1)} ms',
        ),
        Text(
          'Filtered · ${stages[StepInputStage.filtered] ?? 0} · Primed · ${stages[StepInputStage.priming] ?? 0} · Input gap resets · ${stages[StepInputStage.gap] ?? 0}',
        ),
        Text(
          'Resolved · ${run.decisions.length} · Peak returns · ${run.closures[StepClosure.peakReturn] ?? 0} · Timeouts · ${run.timeouts}',
        ),
        Text(
          'Sensor interruptions · ${run.closures[StepClosure.sensorGap] ?? 0} · End-of-trial pending rejections · ${run.closures[StepClosure.trialEnd] ?? 0}',
        ),
        ..._histograms(run),
      ],
    );
  }

  Iterable<Widget> _comparisons() {
    final analysis = _test.analysis;
    if (analysis == null) {
      return const [
        Text(
          'Start a trial or replay a saved recording to compare algorithms.',
        ),
      ];
    }
    final actual =
        _test.actualSteps ?? (_test.running ? _test.groundTruthSteps : null);
    final native = _test.nativeTrial;
    final start = _test.trialStartNanos;
    final end = _test.trialNowNanos;
    final footfalls = _test.footfalls;
    return [
      if (analysis.runs.length == 1)
        const Text(
          'Replay this recording with Algorithm Comparison enabled to compare custom variants.',
        ),
      for (final run in analysis.runs)
        ExpansionTile(
          key: ValueKey(run.profile.id),
          tilePadding: EdgeInsets.zero,
          title: Text('${run.profile.id} · ${run.name}'),
          subtitle: Text(
            '${run.detector.acceptedCount} accepted · ${run.detector.detectedCount} candidates · ${run.detector.rejectedCount} rejected',
          ),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Count error · ${_countError(run.detector.acceptedCount, actual)}',
            ),
            Text(
              'Sensor input · ${analysis.accelerationSensor?.name ?? 'unavailable'}',
            ),
            Text(
              'Orientation · ${_test.trialSensors[MotionSensor.rotationVector]?.name ?? 'unknown'} · '
              'Gyroscope · ${_test.trialSensors[MotionSensor.gyroscope]?.name ?? 'unknown'}',
            ),
            Text(
              'Processing · ${run.processingMicros} µs across ${run.processedCalls} sensor inputs',
            ),
            Text(_latencyLabel(run.latency(footfalls))),
            if (run.peakToDecisionLatency() case final lag?)
              Text(
                'Peak to decision · median ${lag.medianMs.toStringAsFixed(0)} ms · '
                'p95 ${lag.p95Ms.toStringAsFixed(0)} ms',
              ),
            if (run.detector.latest?.revision3Evidence case final evidence?)
              Text(
                'Wrist fit · ${evidence.rotationExplained?.toStringAsFixed(2) ?? '—'} · '
                'Coverage · ${evidence.rotationFitCoverage.toStringAsFixed(2)} · '
                'Fast correlation · ${evidence.fastCorrelation?.toStringAsFixed(2) ?? '—'}',
              ),
            if (run.detector.latest?.revision4Evidence case final evidence?)
              Text(
                'Context · ${evidence.context.name} · '
                'Wrist fit · ${evidence.fitExplained?.toStringAsFixed(2) ?? '—'} · '
                'Residual RMS · ${evidence.residualRms.toStringAsFixed(2)} m/s²',
              ),
            if (run.ablation != null) const Text('Diagnostic ablation only'),
            ..._histograms(run),
          ],
        ),
      if (_test.stepCycles case final cycles?)
        ExpansionTile(
          key: const ValueKey('step-cycle-experiment'),
          tilePadding: EdgeInsets.zero,
          title: const Text(ExperimentalStepCycles.name),
          subtitle: Text(
            '${cycles.accepted} accepted · ${cycles.decisions.length} complete cycles',
          ),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Count error · ${_countError(cycles.accepted, actual)}'),
            Text(
              '${cycles.alignment.bufferMs} ms watermark · '
              '${cycles.alignment.frames} aligned frames · '
              '${cycles.alignment.accelerationSensor.name}',
            ),
            Text(
              '${cycles.incomplete} incomplete · ${cycles.interrupted} interrupted · '
              '${cycles.rejected} rejected by forest',
            ),
            Text(
              '${cycles.alignment.lateInputs} late · ${cycles.alignment.duplicateInputs} duplicate · '
              '${cycles.alignment.overflowInputs} overflow inputs',
            ),
            if (cycles.alignment.gaps.isNotEmpty)
              Text(
                cycles.alignment.gaps.entries
                    .map((e) => '${e.key.name} ${e.value}')
                    .join(' · '),
              ),
            if (cycles.decisions.lastOrNull case final latest?)
              Text(
                'Latest forest score ${latest.score?.toStringAsFixed(3) ?? '—'} '
                '· threshold ${cycles.forest!.threshold.toStringAsFixed(3)}',
              ),
            Text('Processing · ${cycles.processingMicros} µs'),
          ],
        ),
      _nativeResult(
        'E · Android TYPE_STEP_DETECTOR',
        NativeStepSensor.detector,
        start == null ? null : native?.detectorCount(start, end),
        actual,
        start == null ? null : native?.latency(start, end, footfalls),
      ),
      _nativeResult(
        'F · Android TYPE_STEP_COUNTER trial delta',
        NativeStepSensor.counter,
        start == null ? null : native?.counterDelta(start, end),
        actual,
        null,
      ),
      if (native?.disconnected == true || (native?.dropped ?? 0) > 0)
        const Text('Native reference recording is incomplete.'),
    ];
  }

  Widget _nativeResult(
    String title,
    NativeStepSensor sensor,
    int? count,
    int? actual,
    StepLatency? latency,
  ) {
    final native = _test.nativeTrial;
    final availability = native?.availability[sensor];
    final state = switch (availability) {
      NativeStepAvailability.streaming =>
        count == null
            ? 'Waiting for a pre-trial counter baseline'
            : 'Captured on device',
      NativeStepAvailability.missing => 'Sensor unsupported',
      NativeStepAvailability.permissionRequired =>
        'Activity recognition permission required',
      NativeStepAvailability.failed => 'Registration failed',
      NativeStepAvailability.inactive => 'Acquisition inactive',
      null =>
        native?.disconnected == true
            ? 'Native stream unavailable'
            : 'No native recording',
    };
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text(
        '$state · Count ${count ?? '—'} · Error ${_countError(count, actual)}\n'
        '${sensor == NativeStepSensor.detector ? _latencyLabel(latency) : 'Individual event latency unavailable'}',
      ),
    );
  }

  Iterable<Widget> _histograms(StepAlgorithmRun run) => [
    const Text('Primary rejection reasons'),
    if (run.reasons.isEmpty) const Text('No rejections recorded'),
    for (final entry in run.reasons.entries)
      Text('${stepReasonLabel(entry.key)} · ${entry.value}'),
    if (run.failures.isNotEmpty) ...[
      Text(
        run.detector.experimentalRevision3 || run.detector.experimentalRevision4
            ? 'Decisive failed checks on closed candidates'
            : 'All failed checks on closed candidates',
      ),
      for (final entry in run.failures.entries)
        Text('${entry.key.label} · ${entry.value}'),
    ],
  ];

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
          subtitle: Text(
            '${trial.sampleCount} samples · ${trial.actualSteps == null ? 'Count unknown' : '${trial.actualSteps} actual'}',
          ),
          onTap: _test.busy || _test.saveFailed || _exporting
              ? null
              : () => _editGroundTruth(trial),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Edit ground truth for ${trial.label}',
                onPressed: _test.busy || _test.saveFailed || _exporting
                    ? null
                    : () => _editGroundTruth(trial),
                icon: const Icon(Icons.edit_outlined),
              ),
              IconButton(
                tooltip: 'Replay ${trial.label}',
                onPressed: _test.busy || _test.saveFailed || _exporting
                    ? null
                    : () => _replay(trial),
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
                tooltip: 'Export comparison CSV for ${trial.label}',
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

class _TrialGroundTruthDialog extends StatefulWidget {
  const _TrialGroundTruthDialog(this.trial);
  final MotionTrial trial;

  @override
  State<_TrialGroundTruthDialog> createState() =>
      _TrialGroundTruthDialogState();
}

class _TrialGroundTruthDialogState extends State<_TrialGroundTruthDialog> {
  final _form = GlobalKey<FormState>();
  late String _count = widget.trial.actualSteps?.toString() ?? '';
  late String _offsets = recordedFootfalls(widget.trial)
      .map((time) => (time - widget.trial.startNanos) ~/ 1000000)
      .join(', ');

  String? _validateCount(String? value) {
    try {
      parseStepCount(value ?? '');
      return null;
    } on FormatException catch (error) {
      return error.message;
    }
  }

  String? _validateOffsets(String? value) {
    try {
      final offsets = parseFootfallOffsets(value ?? '');
      final trial = widget.trial;
      if (offsets.any(
        (offset) => trial.startNanos + offset * 1000000 > trial.endNanos,
      )) {
        return 'Each time must fall within this recording.';
      }
      if (_validateCount(_count) == null) {
        final count = parseStepCount(_count);
        if (count != null && offsets.length > count) {
          return 'There are more footfalls than counted steps.';
        }
      }
      return null;
    } on FormatException catch (error) {
      return error.message;
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Edit ground truth'),
    content: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            initialValue: _count,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Actual steps',
              hintText: '0 for no steps',
            ),
            onChanged: (value) => _count = value,
            validator: _validateCount,
          ),
          TextFormField(
            initialValue: _offsets,
            decoration: const InputDecoration(
              labelText: 'Footfall offsets in ms',
              hintText: 'For example, 1250, 1860',
            ),
            onChanged: (value) => _offsets = value,
            validator: _validateOffsets,
          ),
        ],
      ),
    ),
    scrollable: true,
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState!.validate()) {
            Navigator.pop(context, (
              parseStepCount(_count),
              parseFootfallOffsets(_offsets),
            ));
          }
        },
        child: const Text('Save'),
      ),
    ],
  );
}

String _countError(int? count, int? actual) =>
    count == null || actual == null ? '—' : '${count - actual}';

String _latencyLabel(StepLatency? latency) => latency == null
    ? 'Contact-to-decision latency unavailable'
    : 'Contact latency · ${latency.matches} matched · '
          'median ${latency.medianMs.toStringAsFixed(0)} ms · p95 ${latency.p95Ms.toStringAsFixed(0)} ms';

extension on StepValidationFailure {
  String get label => switch (this) {
    StepValidationFailure.duplicateImpact => 'Duplicate impact',
    StepValidationFailure.minimumDuration => 'Duration below minimum',
    StepValidationFailure.insufficientAmplitude => 'Insufficient amplitude',
    StepValidationFailure.valleyToPeakOrder => 'Invalid valley-to-peak order',
    StepValidationFailure.valleyToPeakTime => 'Invalid valley-to-peak time',
    StepValidationFailure.positiveLobeDuration => 'Positive lobe too short',
    StepValidationFailure.lobeBalance => 'Insufficient lobe balance',
    StepValidationFailure.insufficientVerticalRms =>
      'Insufficient vertical RMS',
    StepValidationFailure.excessiveVerticalRms => 'Excessive vertical RMS',
    StepValidationFailure.excessivePeak => 'Excessive candidate peak',
    StepValidationFailure.excessiveCrestFactor => 'Excessive crest factor',
    StepValidationFailure.insufficientVerticalEnergyShare =>
      'Insufficient vertical energy share',
    StepValidationFailure.rotationDominance => 'Rotation-dominant movement',
    StepValidationFailure.weakTranslation => 'Weak translation',
    StepValidationFailure.waveformVariation => 'Excessive waveform variation',
    StepValidationFailure.insufficientConfidence => 'Insufficient confidence',
    StepValidationFailure.oscillatoryHandling =>
      'Wrist-driven short oscillation',
  };
}

String _motionLabel(StepMotionState state) => switch (state) {
  StepMotionState.unavailable => 'Waiting for aligned acceleration',
  StepMotionState.stationary => 'Stationary',
  StepMotionState.candidate => 'Step candidate',
  StepMotionState.walking => 'Step-like motion',
  StepMotionState.handling => 'Unconfirmed motion',
};

String stepDecisionLabel(StepDecision decision) {
  return '${decision.outcome == StepOutcome.accepted ? 'Accepted' : 'Rejected'} · ${stepReasonLabel(decision.reason)}';
}

String stepReasonLabel(StepReason reason) => switch (reason) {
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
  StepReason.weakTranslation => 'Weak vertical evidence with mixed-axis motion',
  StepReason.rotationDominant =>
    'Rotational contribution with weak translation',
  StepReason.irregularWaveform =>
    'Excess variation within the acceleration cycle',
  StepReason.oscillatoryHandling =>
    'Short oscillation consistent with wrist-driven acceleration',
};
