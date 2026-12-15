import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/motion_test_controller.dart';
import '../../engine/motion/motion_processor.dart';
import '../../infrastructure/motion/android_motion_source.dart';
import '../../infrastructure/motion/motion_source.dart';
import '../../infrastructure/motion/motion_trial_store.dart';

class MotionTestPage extends StatefulWidget {
  const MotionTestPage({super.key});

  @override
  State<MotionTestPage> createState() => _MotionTestPageState();
}

class _MotionTestPageState extends State<MotionTestPage> {
  final _label = TextEditingController();
  final _steps = TextEditingController();
  late final _motion = MotionTestController(
    androidMotionEvents(),
    MotionTrialStore(),
  );
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _steps.addListener(_stepsChanged);
  }

  void _stepsChanged() => _motion.setRecordingSteps(int.tryParse(_steps.text));

  void _start() {
    _steps.clear();
    _motion.start(_label.text, null);
    FocusScope.of(context).unfocus();
  }

  Future<void> _export(SavedMotionTrial trial) async {
    setState(() => _exporting = true);
    String? message;
    try {
      if (await _motion.store.export(trial.id)) message = 'Trial exported';
    } catch (_) {
      message = 'Could not export the trial';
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
    _motion.dispose();
    _label.dispose();
    _steps.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Motion Test')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListenableBuilder(
            listenable: _motion,
            builder: (context, _) => _readings(context),
          ),
          const SizedBox(height: 20),
          ListenableBuilder(
            listenable: _motion,
            builder: (context, _) => _recordingControls(context),
          ),
          const SizedBox(height: 20),
          ListenableBuilder(
            listenable: _motion,
            builder: (context, _) => _savedTrials(context),
          ),
        ],
      ),
    ),
  );

  Widget _readings(BuildContext context) {
    final state = _motion.state;
    final acceleration = _motion.latestAcceleration;
    final recent =
        acceleration != null &&
        _motion.nowNanos - acceleration.timestampNanos <=
            MotionTestController.liveAgeNanos;
    final vertical = recent ? acceleration.metersPerSecondSquared : null;
    final orientation = recent ? acceleration.orientation : null;
    final rotation = _motion.rotationRate;
    final source = _motion.accelerationSource;
    final colors = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(switch (state) {
          null when _motion.streamFailed =>
            'Android motion sensors unavailable',
          null => 'Checking sensors…',
          MotionState(session: null) => 'Collection paused',
          _ when !state.sensors.containsValue(SensorAvailability.streaming) =>
            'No motion sensors streaming',
          _ => 'Live sensor readings',
        }, style: Theme.of(context).textTheme.titleMedium),
        if (state != null)
          for (final sensor in MotionSensor.values)
            Text(
              '${_sensorLabel(sensor)} · ${_availabilityLabel(state.sensors[sensor])}',
            ),
        const SizedBox(height: 12),
        Text(
          'Vertical linear acceleration (+ up) · ${vertical == null ? '—' : '${vertical.toStringAsFixed(2)} m/s²'}',
        ),
        Text(switch (orientation) {
          OrientationStatus.aligned =>
            'Orientation aligned · ${(acceleration!.orientationAgeNanos! / 1000000).toStringAsFixed(0)} ms old',
          OrientationStatus.missing => 'Orientation missing at sample time',
          OrientationStatus.stale => 'Orientation stale at sample time',
          null when state?.session == null => 'Waiting for active collection',
          null when source == null => 'Acceleration unavailable',
          null when acceleration == null => 'Waiting for acceleration',
          null => 'Acceleration stale',
        }),
        if (recent && vertical == null)
          Text(
            '${source == MotionSensor.accelerometer ? 'Raw' : 'Linear'} acceleration magnitude · '
            '${acceleration.magnitudeMetersPerSecondSquared.toStringAsFixed(2)} m/s²',
          ),
        Text(
          'Phone rotation rate · ${rotation == null ? '—' : '${rotation.toStringAsFixed(2)} rad/s'}',
        ),
        const SizedBox(height: 8),
        const Text('Vertical acceleration trace · last 4 seconds'),
        RepaintBoundary(
          child: SizedBox(
            width: double.infinity,
            height: 88,
            child: CustomPaint(
              painter: _TracePainter(
                _motion.trace.toList(),
                _motion.nowNanos,
                colors,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _recordingControls(BuildContext context) {
    final trial = _motion.lastTrial;
    final steps = int.tryParse(_steps.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Record a trial', style: Theme.of(context).textTheme.titleMedium),
        const Text(
          'Up to 60 seconds. Enter the observed step count during or after the trial.',
        ),
        TextField(
          controller: _label,
          enabled: !_motion.recording,
          maxLength: 80,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: 'Trial label',
            counterText: '',
          ),
        ),
        TextField(
          controller: _steps,
          enabled: _motion.recording || trial != null,
          keyboardType: TextInputType.number,
          inputFormatters: [
            TextInputFormatter.withFunction((oldValue, newValue) {
              return RegExp(r'^\d{0,9}$').hasMatch(newValue.text)
                  ? newValue
                  : oldValue;
            }),
          ],
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: 'Actual steps'),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (_motion.recording)
              FilledButton(
                onPressed: _motion.stop,
                child: const Text('Stop recording'),
              )
            else
              FilledButton(
                onPressed:
                    !_exporting &&
                        _motion.canStart &&
                        _label.text.trim().isNotEmpty
                    ? _start
                    : null,
                child: const Text('Start recording'),
              ),
            if (trial != null)
              OutlinedButton(
                onPressed:
                    !_motion.saving &&
                        !_exporting &&
                        steps != null &&
                        steps != trial.actualSteps
                    ? () => _motion.saveSteps(steps)
                    : null,
                child: const Text('Save step count'),
              ),
            if (_motion.saveFailed)
              OutlinedButton(
                onPressed: _motion.retrySave,
                child: const Text('Retry save'),
              ),
          ],
        ),
        if (_motion.recording)
          Text('Recording · ${_motion.recordedSamples} samples'),
        if (_motion.saving) const Text('Saving trial…'),
        if (_motion.saveFailed) const Text('Could not save the trial'),
        if (trial != null && !_motion.saving && !_motion.saveFailed)
          Text(switch (trial.end) {
            TrialEnd.stopped => 'Trial saved',
            TrialEnd.interrupted => 'Trial saved when collection paused',
            TrialEnd.limitReached => 'Trial saved at the recording limit',
          }),
      ],
    );
  }

  Widget _savedTrials(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Saved trials', style: Theme.of(context).textTheme.titleMedium),
      if (_motion.listFailed)
        const Text('Could not load saved trials')
      else if (_motion.saved.isEmpty)
        const Text('No trials recorded')
      else
        const Text('The 10 most recent trials are kept on this phone.'),
      for (final trial in _motion.saved)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(trial.label),
          subtitle: Text(
            '${trial.sampleCount} samples · '
            '${trial.actualSteps == null ? 'Step count pending' : '${trial.actualSteps} actual steps'}',
          ),
          trailing: IconButton(
            tooltip: 'Export ${trial.label}',
            onPressed: _exporting || _motion.saving || _motion.recording
                ? null
                : () => _export(trial),
            icon: const Icon(Icons.download_outlined),
          ),
        ),
    ],
  );
}

String _sensorLabel(MotionSensor sensor) => switch (sensor) {
  MotionSensor.accelerometer => 'Accelerometer',
  MotionSensor.linearAcceleration => 'Linear acceleration sensor',
  MotionSensor.gyroscope => 'Gyroscope',
  MotionSensor.rotationVector => 'Rotation vector',
  MotionSensor.magnetometer => 'Magnetometer',
};

String _availabilityLabel(SensorAvailability? status) => switch (status) {
  SensorAvailability.streaming => 'Streaming',
  SensorAvailability.available => 'Available',
  SensorAvailability.failed => 'Could not start',
  _ => 'Unavailable',
};

class _TracePainter extends CustomPainter {
  const _TracePainter(this.points, this.now, this.colors);

  final List<MotionTracePoint> points;
  final int now;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.height / 2;
    canvas.drawLine(
      Offset(0, middle),
      Offset(size.width, middle),
      Paint()..color = colors.outlineVariant,
    );
    final scale = points.fold(
      2.0,
      (maxValue, point) => math.max(maxValue, point.vertical?.abs() ?? 0),
    );
    final path = Path();
    Offset? previous;
    int? lastTime;
    for (final point in points) {
      final time = point.timestampNanos;
      final value = point.vertical;
      final fraction =
          1 - (now - time) / MotionTestController.traceDurationNanos;
      if (fraction < 0 || value == null) {
        previous = null;
        continue;
      }
      final offset = Offset(
        fraction.clamp(0, 1) * size.width,
        middle - value / scale * (middle - 4),
      );
      if (previous == null ||
          time - lastTime! > MotionTestController.liveAgeNanos) {
        path.moveTo(offset.dx, offset.dy);
      } else {
        path.lineTo(offset.dx, offset.dy);
      }
      previous = offset;
      lastTime = time;
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = colors.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    if (previous != null) {
      canvas.drawCircle(previous, 2, Paint()..color = colors.primary);
    }
  }

  @override
  bool shouldRepaint(_TracePainter oldDelegate) => true;
}
