import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../infrastructure/motion/native_step_source.dart';
import '../../infrastructure/motion/walking_dataset_store.dart';

class WalkingDatasetPage extends StatefulWidget {
  const WalkingDatasetPage({
    this.source = const WalkingCaptureSource(),
    this.store,
    this.requestStepPermission = requestNativeStepPermission,
    super.key,
  });

  final WalkingCaptureSource source;
  final WalkingDatasetStore? store;
  final Future<String> Function() requestStepPermission;

  @override
  State<WalkingDatasetPage> createState() => _WalkingDatasetPageState();
}

class _WalkingDatasetPageState extends State<WalkingDatasetPage>
    with WidgetsBindingObserver {
  WalkingCaptureSource get _source => widget.source;
  late final _store = widget.store ?? WalkingDatasetStore();
  final _form = GlobalKey<FormState>();
  final _participant = TextEditingController();
  final _expected = TextEditingController(text: '10');
  final _notes = TextEditingController();
  final _selected = <String>{};
  final _live = ValueNotifier<WalkingCaptureSnapshot?>(null);

  WalkingActivity _activity = WalkingActivity.normalWalking;
  WalkingHand _hand = WalkingHand.right;
  double _inclination = 45;
  int _rate = 50;
  int _countdown = 0;
  bool _busy = false;
  bool _polling = false;
  Timer? _cue;
  Timer? _awaitingFocus;
  Timer? _poll;
  WalkingTrialLabels? _labels;
  String? _captureId;
  WalkingCaptureSnapshot? _draft;
  List<SavedWalkingTrial> _saved = [];

  bool get _recording => _captureId != null && _draft == null;
  bool get _locked =>
      _busy || _awaitingFocus != null || _countdown != 0 || _captureId != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_run(_reload));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _countdown > 0) _cancelCue();
    if (state == AppLifecycleState.resumed && _awaitingFocus != null) {
      _awaitingFocus!.cancel();
      _awaitingFocus = null;
      _armCue();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cue?.cancel();
    _awaitingFocus?.cancel();
    _poll?.cancel();
    if (_recording) unawaited(_releaseCapture());
    _participant.dispose();
    _expected.dispose();
    _notes.dispose();
    _live.dispose();
    super.dispose();
  }

  Future<void> _releaseCapture() async {
    try {
      await _source.stop();
    } on PlatformException {
      // The Android lifecycle also stops capture when the window loses focus.
    }
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on PlatformException catch (error) {
      _message(error.message ?? 'Android could not complete the operation.');
    } on FormatException catch (error) {
      _message(error.message);
    } catch (_) {
      _message('Could not complete the dataset operation.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reload() async {
    final trials = await _store.list();
    if (!mounted) return;
    setState(() {
      _saved = trials;
      _selected.retainAll(trials.map((trial) => trial.id));
    });
  }

  String? _expectedError(String? value) {
    final text = value?.trim() ?? '';
    final count = int.tryParse(text, radix: 10);
    return text.isEmpty || (count != null && count >= 0)
        ? null
        : 'Enter zero or a positive whole number.';
  }

  Future<void> _start() async {
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    await _run(() async {
      await widget.requestStepPermission();
      if (!mounted) return;
      _labels = WalkingTrialLabels(
        activity: _activity,
        participantId: _participant.text.trim(),
        hand: _hand,
        intendedInclination: _inclination,
        expectedSteps: int.tryParse(_expected.text.trim(), radix: 10),
        notes: _notes.text.trim(),
      );
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _armCue();
      } else {
        _awaitingFocus = Timer(const Duration(seconds: 2), () {
          setState(() => _awaitingFocus = null);
          _message('Bring WAY to the foreground and tap Start.');
        });
      }
    });
  }

  void _armCue() {
    setState(() => _countdown = 3);
    _cue = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_countdown > 1) {
        setState(() => _countdown--);
      } else {
        _cancelCue();
        unawaited(_run(_beginCapture));
      }
    });
  }

  void _cancelCue() {
    _cue?.cancel();
    _cue = null;
    setState(() => _countdown = 0);
  }

  Future<void> _beginCapture() async {
    final capture = await _source.start(_rate);
    if (!mounted) {
      await _releaseCapture();
      return;
    }
    setState(() => _captureId = capture.id);
    _applyCapture(capture);
    if (capture.running) {
      _poll = Timer.periodic(
        const Duration(milliseconds: 200),
        (_) => unawaited(_pollStatus()),
      );
    }
  }

  Future<void> _pollStatus() async {
    if (_busy || _polling) return;
    _polling = true;
    try {
      final capture = await _source.status();
      if (!_busy && capture != null) _applyCapture(capture);
    } on PlatformException catch (error) {
      _poll?.cancel();
      _message(error.message ?? 'Live sensor status is unavailable. Tap Stop.');
    } finally {
      _polling = false;
    }
  }

  void _applyCapture(WalkingCaptureSnapshot capture) {
    if (!mounted || _captureId != capture.id || !_recording) return;
    _live.value = capture;
    if (capture.running) return;
    _poll?.cancel();
    setState(() => _draft = capture);
  }

  Future<void> _stop() => _run(() async {
    final capture = await _source.stop();
    if (capture != null) _applyCapture(capture);
  });

  void _clearDraft() {
    _live.value = null;
    setState(() {
      _captureId = null;
      _draft = null;
      _labels = null;
    });
  }

  Future<void> _save() async {
    final draft = _draft!;
    final truth = await _groundTruthDialog(draft.durationNanos ~/ 1000000);
    if (truth == null || !mounted) return;
    await _run(() async {
      await _store.save(draft, _labels!, truth);
      if (!mounted) return;
      _clearDraft();
      await _reload();
      _message('Walking recording saved.');
    });
  }

  Future<void> _edit(SavedWalkingTrial trial) async {
    final truth = await _groundTruthDialog(trial.durationMs, trial: trial);
    if (truth == null || !mounted) return;
    await _run(() async {
      await _store.updateTruth(trial.id, truth);
      await _reload();
    });
  }

  Future<WalkingGroundTruth?> _groundTruthDialog(
    int durationMs, {
    SavedWalkingTrial? trial,
  }) => showDialog<WalkingGroundTruth>(
    context: context,
    builder: (_) => _GroundTruthDialog(durationMs: durationMs, trial: trial),
  );

  Future<void> _delete(String id, {bool draft = false}) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(draft ? 'Discard this trial?' : 'Delete this recording?'),
        content: const Text('The local recording will be removed.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(draft ? 'Discard' : 'Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await _store.delete(id, draft: draft);
      if (!mounted) return;
      if (draft) _clearDraft();
      await _reload();
    });
  }

  Future<void> _export([String? id]) => _run(() async {
    final saved = id == null
        ? await _store.exportZip(_selected)
        : await _store.export(id);
    if (saved) _message('Recording export complete.');
  });

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_locked,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) {
        _message('Stop and save or discard the current trial first.');
      }
    },
    child: Scaffold(
      appBar: AppBar(title: const Text('Walking Pattern Dataset Collector')),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ValueListenableBuilder(
              valueListenable: _live,
              builder: (context, capture, _) =>
                  _OrientationCard(intended: _inclination, capture: capture),
            ),
            const SizedBox(height: 16),
            _setup(),
            const SizedBox(height: 16),
            _recordings(),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: _controls(),
        ),
      ),
    ),
  );

  Widget _setup() => Form(
    key: _form,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<WalkingActivity>(
          initialValue: _activity,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Activity'),
          items: [
            for (final activity in WalkingActivity.values)
              DropdownMenuItem(value: activity, child: Text(activity.label)),
          ],
          onChanged: _locked
              ? null
              : (value) => setState(() {
                  _activity = value!;
                  _expected.text = _activity.defaultExpectedSteps.toString();
                }),
        ),
        TextFormField(
          controller: _participant,
          enabled: !_locked,
          maxLength: 64,
          decoration: const InputDecoration(
            labelText: 'Participant ID',
            hintText: 'Use a pseudonym',
            counterText: '',
          ),
          validator: (value) => value!.trim().isEmpty
              ? 'Enter a participant ID before recording.'
              : null,
        ),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<WalkingHand>(
                initialValue: _hand,
                decoration: const InputDecoration(labelText: 'Hand'),
                items: const [
                  DropdownMenuItem(
                    value: WalkingHand.left,
                    child: Text('Left'),
                  ),
                  DropdownMenuItem(
                    value: WalkingHand.right,
                    child: Text('Right'),
                  ),
                ],
                onChanged: _locked
                    ? null
                    : (value) => setState(() => _hand = value!),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: DropdownButtonFormField<int>(
                initialValue: _rate,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Requested rate'),
                items: const [
                  DropdownMenuItem(value: 50, child: Text('50 Hz')),
                  DropdownMenuItem(value: 100, child: Text('100 Hz')),
                ],
                onChanged: _locked
                    ? null
                    : (value) => setState(() => _rate = value!),
              ),
            ),
          ],
        ),
        Text('Intended inclination ${_inclination.round()}°'),
        Slider(
          value: _inclination,
          min: 0,
          max: 90,
          divisions: 18,
          label: '${_inclination.round()}°',
          onChanged: _locked
              ? null
              : (value) => setState(() => _inclination = value),
        ),
        TextFormField(
          controller: _expected,
          enabled: !_locked,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Expected steps'),
          validator: _expectedError,
        ),
        TextFormField(
          controller: _notes,
          enabled: !_locked,
          maxLength: 1000,
          maxLines: 2,
          decoration: const InputDecoration(labelText: 'Notes'),
        ),
      ],
    ),
  );

  Widget _controls() {
    if (_countdown > 0) {
      return FilledButton(
        onPressed: _cancelCue,
        child: Semantics(
          liveRegion: true,
          child: Text('Starting in $_countdown · Cancel'),
        ),
      );
    }
    if (_recording) {
      return FilledButton.icon(
        onPressed: _busy ? null : _stop,
        icon: const Icon(Icons.stop),
        label: const Text('Stop'),
      );
    }
    if (_draft case final draft?) {
      final hasData =
          draft.sampleCount > 0 && draft.endReason != 'storageError';
      return Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            onPressed: _busy ? null : () => _delete(draft.id, draft: true),
            child: const Text('Discard trial'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _busy || !hasData ? null : _save,
            child: const Text('Save'),
          ),
        ],
      );
    }
    return FilledButton.icon(
      onPressed: _locked ? null : _start,
      icon: const Icon(Icons.fiber_manual_record),
      label: const Text('Start'),
    );
  }

  Widget _recordings() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Saved recordings', style: Theme.of(context).textTheme.titleMedium),
      if (_saved.isEmpty) const Text('No walking recordings saved yet.'),
      if (_saved.isNotEmpty)
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: _locked
                  ? null
                  : () => setState(() {
                      if (_selected.length == _saved.length) {
                        _selected.clear();
                      } else {
                        _selected.addAll(_saved.map((trial) => trial.id));
                      }
                    }),
              child: Text(
                _selected.length == _saved.length
                    ? 'Clear selection'
                    : 'Select all',
              ),
            ),
            OutlinedButton.icon(
              onPressed: _selected.isEmpty || _locked ? null : () => _export(),
              icon: const Icon(Icons.archive_outlined),
              label: Text('Export selected ZIP (${_selected.length})'),
            ),
          ],
        ),
      for (final trial in _saved)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Checkbox(
            semanticLabel: 'Select ${trial.label} for export',
            value: _selected.contains(trial.id),
            onChanged: _locked
                ? null
                : (value) => setState(() {
                    if (value == true) {
                      _selected.add(trial.id);
                    } else {
                      _selected.remove(trial.id);
                    }
                  }),
          ),
          title: Text(trial.label),
          subtitle: Text(
            '${trial.participantId} · ${trial.hand} hand · '
            '${(trial.durationMs / 1000).toStringAsFixed(1)} s\n'
            'Actual ${trial.actualSteps ?? '—'} · Expected ${trial.expectedSteps ?? '—'}',
          ),
          trailing: PopupMenuButton<String>(
            enabled: !_locked,
            onSelected: (value) {
              switch (value) {
                case 'edit':
                  unawaited(_edit(trial));
                case 'export':
                  unawaited(_export(trial.id));
                case 'delete':
                  unawaited(_delete(trial.id));
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'edit', child: Text('Edit ground truth')),
              PopupMenuItem(value: 'export', child: Text('Export JSONL')),
              PopupMenuItem(value: 'delete', child: Text('Delete recording')),
            ],
          ),
        ),
    ],
  );
}

class _OrientationCard extends StatelessWidget {
  const _OrientationCard({required this.intended, required this.capture});

  final double intended;
  final WalkingCaptureSnapshot? capture;

  @override
  Widget build(BuildContext context) {
    final pose = capture?.orientation;
    final incline = pose?['inclinationDegrees'] as num?;
    final roll = pose?['rollDegrees'] as num?;
    final outOfRange = pose?['outsideRoll'] == true;
    final reason = switch (capture?.endReason) {
      'interrupted' => 'Interrupted · review the trial before saving',
      'limitReached' => 'Recording limit reached',
      'storageError' => 'Storage error · recording could not be completed',
      'stopped' => 'Recording stopped',
      _ => null,
    };
    final seconds = (capture?.durationNanos ?? 0) / 1000000000;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 72,
                  height: 72,
                  child: CustomPaint(
                    painter: _InclineGuide(
                      (incline ?? intended).toDouble(),
                      Theme.of(context).colorScheme.primary,
                      Theme.of(context).colorScheme.outline,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Phone orientation',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        incline == null
                            ? 'Live angles appear during capture'
                            : 'Inclination ${incline.toStringAsFixed(1)}°',
                      ),
                      Text(switch (roll) {
                        null when pose?['rollState'] == 'nearHorizontal' =>
                          'Roll undefined near horizontal',
                        null => 'Sideways roll ±35° research range',
                        _ =>
                          'Roll ${roll.toStringAsFixed(1)}°'
                              '${outOfRange ? ' · outside research range' : ''}',
                      }),
                    ],
                  ),
                ),
              ],
            ),
            if (capture case final current?) ...[
              const SizedBox(height: 4),
              Text(
                '${reason ?? 'Recording'} · ${seconds.toStringAsFixed(1)} s · '
                '${current.sampleCount} samples',
              ),
              if (pose != null) Text('Orientation source: ${pose['source']}'),
              if (!current.running)
                ExpansionTile(
                  title: const Text('Sensor availability and rates'),
                  tilePadding: EdgeInsets.zero,
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: current.sensors.entries.map((entry) {
                    final sensor = entry.value as Map<Object?, Object?>;
                    final status = switch (sensor['status']) {
                      'streaming' => '${sensor['sampleCount'] ?? 0} samples',
                      'permissionRequired' => 'permission required',
                      'registrationFailed' => 'could not start',
                      _ => 'unavailable',
                    };
                    final hz = sensor['observedHz'] as num?;
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '${entry.key} · $status'
                        '${hz == null ? '' : ' · ${hz.toStringAsFixed(1)} Hz'}',
                      ),
                    );
                  }).toList(),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _InclineGuide extends CustomPainter {
  const _InclineGuide(this.angle, this.phoneColor, this.baselineColor);

  final double angle;
  final Color phoneColor, baselineColor;

  @override
  void paint(Canvas canvas, Size size) {
    final origin = Offset(size.width * .22, size.height * .77);
    canvas.drawLine(
      Offset(5, origin.dy),
      Offset(size.width - 5, origin.dy),
      Paint()..color = baselineColor,
    );
    canvas.save();
    canvas.translate(origin.dx, origin.dy - 5);
    canvas.rotate(-angle * math.pi / 180);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, -4, size.width * .65, 8),
        const Radius.circular(3),
      ),
      Paint()..color = phoneColor,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_InclineGuide oldDelegate) =>
      oldDelegate.angle != angle ||
      oldDelegate.phoneColor != phoneColor ||
      oldDelegate.baselineColor != baselineColor;
}

class _GroundTruthDialog extends StatefulWidget {
  const _GroundTruthDialog({required this.durationMs, this.trial});

  final int durationMs;
  final SavedWalkingTrial? trial;

  @override
  State<_GroundTruthDialog> createState() => _GroundTruthDialogState();
}

class _GroundTruthDialogState extends State<_GroundTruthDialog> {
  late final _steps = TextEditingController(
    text: widget.trial?.actualSteps?.toString(),
  );
  late final _offsets = TextEditingController(
    text: widget.trial?.footfallOffsetsMs.join(', '),
  );
  String? _error;

  @override
  void dispose() {
    _steps.dispose();
    _offsets.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Ground truth'),
    scrollable: true,
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _steps,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Actual manually counted steps',
            helperText: 'Enter 0 for a verified zero. Blank means unknown.',
          ),
        ),
        TextField(
          controller: _offsets,
          maxLines: 2,
          decoration: const InputDecoration(
            labelText: 'Footfall offsets in ms (optional)',
            hintText: 'Measured from recording start, comma-separated',
          ),
        ),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          try {
            Navigator.pop(
              context,
              WalkingGroundTruth.parse(
                _steps.text,
                _offsets.text,
                widget.durationMs,
              ),
            );
          } on FormatException catch (error) {
            setState(() => _error = error.message);
          }
        },
        child: const Text('Save'),
      ),
    ],
  );
}
