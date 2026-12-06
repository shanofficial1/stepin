import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/ble_scan_controller.dart';
import '../../app/corridor_position_controller.dart';
import '../../app/pdr_test_controller.dart';
import '../../domain/path_segment.dart';
import '../../engine/pdr/movement_direction_estimator.dart';
import '../../engine/pdr/pdr_service.dart';
import '../../infrastructure/motion/android_motion_source.dart';
import '../../infrastructure/motion/pdr_csv_store.dart';

class PdrTestPage extends StatefulWidget {
  const PdrTestPage({
    required this.path,
    required this.position,
    required this.scanner,
    super.key,
  });

  final PathSegment? path;
  final CorridorPositionController? position;
  final BleScanController scanner;

  @override
  State<PdrTestPage> createState() => _PdrTestPageState();
}

class _PdrTestPageState extends State<PdrTestPage> {
  late final _test = PdrTestController(
    service: switch (widget.path) {
      final path? => PdrService(path),
      null => null,
    },
    tracking: widget.position?.tracking,
    motionEvents: androidMotionEvents,
    store: PdrCsvStore(),
    isRadioOutlier: (id) => widget.scanner.readingFor(id)?.isOutlier ?? false,
  );
  bool _exporting = false;

  Future<void> _export(SavedPdrTrial trial) async {
    setState(() => _exporting = true);
    String? message;
    try {
      if (await _test.store.export(trial.id)) message = 'PDR CSV exported';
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
    appBar: AppBar(title: const Text('PDR Test')),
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
            valueListenable: _test.readings,
            builder: (context, _, _) => _readings(),
          ),
          const SizedBox(height: 24),
          ListenableBuilder(
            listenable: _test,
            builder: (context, _) => _recordings(context),
          ),
        ],
      ),
    ),
  );

  Widget _controls() {
    final idle = !_test.running && !_test.saving && !_test.saveFailed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed: idle && !_exporting && _test.service != null
                  ? _test.start
                  : null,
              child: const Text('Start'),
            ),
            OutlinedButton(
              onPressed: _test.running ? _test.stop : null,
              child: const Text('Stop'),
            ),
            TextButton(
              onPressed: idle ? _test.reset : null,
              child: const Text('Reset'),
            ),
            if (_test.saveFailed)
              TextButton(
                onPressed: _test.retrySave,
                child: const Text('Retry save'),
              ),
          ],
        ),
        if (_test.service == null)
          const Text('A configured corridor is required to start.'),
        if (_test.status case final status?) Text(status),
        if (_test.saving) const Text('Saving recording…'),
        if (_test.saveFailed) const Text('Could not save the recording'),
      ],
    );
  }

  Widget _readings() {
    final service = _test.service;
    final time = _test.timeNanos;
    final direction = service?.directionAt(time);
    final tilt = _test.phoneTiltRadians;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Accepted steps · ${service?.acceptedSteps ?? 0}'),
        Text('Latest step length · ${_metres(service?.latestLengthMeters)}'),
        Text('Average step length · ${_metres(service?.averageLengthMeters)}'),
        Text(
          'Estimated walking distance · ${_metres(service?.totalWalkingMeters)}',
        ),
        Text('Movement direction · ${_direction(direction?.direction)}'),
        Text(
          'Direction confidence · ${direction?.confidence.toStringAsFixed(2) ?? '—'}',
        ),
        Text(
          'Phone tilt from face-up · ${tilt == null ? '—' : '${(tilt * 180 / math.pi).toStringAsFixed(0)}°'}',
        ),
        Text('BLE position estimate · ${_metres(_test.bleMeters)}'),
        Text(_test.bleState),
        Text('PDR position estimate · ${_metres(service?.positionMeters)}'),
        Text('PDR uncertainty · ${_metres(service?.uncertaintyAt(time))}'),
        Text(
          'Step-length coefficient · ${service?.coefficient.toStringAsFixed(3) ?? '—'}',
        ),
        Text('Direction decision · ${_reason(direction?.reason)}'),
      ],
    );
  }

  Widget _recordings(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Saved recordings', style: Theme.of(context).textTheme.titleMedium),
      if (_test.listFailed)
        const Text('Could not load saved recordings')
      else if (_test.saved.isEmpty)
        const Text('No PDR recordings'),
      for (final trial in _test.saved)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            MaterialLocalizations.of(context).formatShortDate(trial.startedAt),
          ),
          subtitle: Text(
            MaterialLocalizations.of(context)
                .formatTimeOfDay(TimeOfDay.fromDateTime(trial.startedAt)),
          ),
          trailing: IconButton(
            tooltip: 'Export CSV',
            icon: const Icon(Icons.download_outlined),
            onPressed: _test.running || _test.saving || _exporting
                ? null
                : () => _export(trial),
          ),
        ),
    ],
  );
}

String _metres(double? value) =>
    value == null ? '—' : '${value.toStringAsFixed(2)} m';

String _direction(MovementDirection? value) => switch (value) {
  MovementDirection.towardStart => 'Toward corridor start',
  MovementDirection.towardEnd => 'Toward corridor end',
  MovementDirection.noAlongCorridorMovement =>
    'No significant along-corridor movement',
  _ => 'Unknown',
};

String _reason(DirectionReason? value) => switch (value) {
  DirectionReason.waitingForFix => 'Waiting for a reliable BLE origin',
  DirectionReason.waitingForStep => 'Waiting for a validated step',
  DirectionReason.waitingForBracket =>
    'Waiting for independent BLE readings before and after the steps',
  DirectionReason.unreliableBle => 'BLE evidence unavailable or unreliable',
  DirectionReason.competingHypotheses => 'Multiple directions fit the evidence',
  DirectionReason.inconsistentBle =>
    'BLE change is inconsistent with the step predictions',
  DirectionReason.alongCorridorDisplacement =>
    'BLE change supports signed corridor displacement',
  DirectionReason.noAlongDisplacement =>
    'BLE supports little net along-corridor movement',
  null => '—',
};
