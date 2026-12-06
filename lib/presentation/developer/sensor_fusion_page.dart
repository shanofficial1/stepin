import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/fusion_controller.dart';
import '../../engine/fusion/sensor_fusion_service.dart';
import '../../infrastructure/motion/pdr_csv_store.dart';

class SensorFusionPage extends StatefulWidget {
  const SensorFusionPage({required this.controller, super.key});

  final FusionController? controller;

  @override
  State<SensorFusionPage> createState() => _SensorFusionPageState();
}

class _SensorFusionPageState extends State<SensorFusionPage> {
  final _store = DiagnosticCsvStore<DiagnosticCsvTrial>(
    DiagnosticCsvKind.fusion,
  );
  List<SavedPdrTrial> _saved = [];
  List<List<Object?>>? _rows;
  DateTime? _started;
  DiagnosticCsvTrial? _unsaved;
  bool _saving = false;
  bool _exporting = false;
  bool _listFailed = false;
  int _acceptedBase = 0;
  int _rejectedBase = 0;
  int? _baselineEpoch;

  static const _header = [
    'schema',
    'event',
    'clock_nanos',
    'estimate_timestamp_nanos',
    'path_id',
    'ble_only_m',
    'pdr_only_m',
    'predicted_m',
    'fused_m',
    'displayed_m',
    'held',
    'gain',
    'process_variance_m2',
    'prediction_variance_m2',
    'measurement_variance_m2',
    'posterior_variance_m2',
    'uncertainty_m',
    'innovation_m',
    'nis',
    'decision',
    'ble_reliability',
    'pdr_reliability',
    'available_beacons',
    'beacon_weights',
    'motion',
    'accepted_measurements',
    'rejected_measurements',
    'processing_us',
  ];

  @override
  void initState() {
    super.initState();
    widget.controller?.debugUpdates.addListener(_sample);
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final trials = await _store.list();
      if (mounted) {
        setState(() {
          _saved = trials;
          _listFailed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _listFailed = true);
    }
  }

  void _start() {
    setState(() {
      _started = DateTime.now();
      _rows = [];
    });
    _append('start');
  }

  void _sample() {
    if (_rows == null) return;
    if (!widget.controller!.active) {
      _stop('pause');
    } else if (_rows!.length >= 240) {
      _stop('limit');
    } else {
      _append('sample');
    }
  }

  void _append(String event) {
    final controller = widget.controller!;
    final engine = controller.service;
    final beacons = controller.quality?.beacons;
    _rows!.add([
      1,
      event,
      controller.nowNanos,
      engine.timestampNanos,
      engine.path.id,
      controller.rawBleMetres,
      controller.pdr.positionMeters,
      engine.predictedMetres,
      engine.positionMetres,
      engine.displayedMetres,
      engine.held,
      engine.gain,
      engine.processVariance,
      engine.predictionVariance,
      engine.measurementVariance,
      engine.posteriorVariance,
      engine.uncertainty,
      engine.innovation,
      engine.nis,
      engine.decision.name,
      engine.bleReliability,
      engine.pdrReliability,
      controller.quality?.availableBeacons ?? 0,
      if (beacons == null)
        null
      else
        [
          for (final entry in beacons.entries)
            '${entry.key}=${entry.value.weight.toStringAsFixed(3)}',
        ].join('|'),
      controller.motion.name,
      engine.acceptedMeasurements,
      engine.rejectedMeasurements,
      controller.processingMicros,
    ]);
  }

  void _stop(String reason, {bool closing = false}) {
    final rows = _rows;
    if (rows == null) return;
    _append(reason);
    final trial = DiagnosticCsvTrial(
      _started!,
      rows,
      _header,
      DiagnosticCsvKind.fusion,
    );
    _rows = null;
    _started = null;
    if (closing) {
      unawaited(_saveOnClose(trial));
    } else {
      unawaited(_save(trial));
    }
  }

  Future<void> _saveOnClose(DiagnosticCsvTrial trial) async {
    try {
      await _store.save(trial);
    } catch (_) {
      /* The page has closed. */
    }
  }

  Future<void> _save(DiagnosticCsvTrial trial) async {
    setState(() {
      _saving = true;
      _unsaved = trial;
    });
    try {
      await _store.save(trial);
      _unsaved = null;
      if (mounted) await _load();
    } catch (_) {
      // Keep the trial for a retry.
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _reset() {
    final service = widget.controller?.service;
    setState(() {
      _baselineEpoch = widget.controller?.epochNanos;
      _acceptedBase = service?.acceptedMeasurements ?? 0;
      _rejectedBase = service?.rejectedMeasurements ?? 0;
    });
  }

  Future<void> _export(SavedPdrTrial trial) async {
    setState(() => _exporting = true);
    String? message;
    try {
      if (await _store.export(trial.id)) message = 'Sensor fusion CSV exported';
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
    widget.controller?.debugUpdates.removeListener(_sample);
    _stop('close', closing: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return Scaffold(
      appBar: AppBar(title: const Text('Sensor Fusion Debug')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable:
              controller?.debugUpdates ?? const AlwaysStoppedAnimation(0),
          builder: (context, _) => ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed:
                        controller?.active == true &&
                            _rows == null &&
                            !_saving &&
                            !_exporting &&
                            _unsaved == null
                        ? _start
                        : null,
                    child: const Text('Start'),
                  ),
                  OutlinedButton(
                    onPressed: _rows == null ? null : () => _stop('stop'),
                    child: const Text('Stop'),
                  ),
                  TextButton(
                    onPressed: _rows == null && !_saving ? _reset : null,
                    child: const Text('Reset'),
                  ),
                  if (_unsaved != null && !_saving)
                    TextButton(
                      onPressed: () => _save(_unsaved!),
                      child: const Text('Retry save'),
                    ),
                ],
              ),
              if (controller == null)
                const Text('A configured corridor is required for fusion.')
              else ...[
                if (_rows != null) Text('Recording · ${_rows!.length} rows'),
                if (_saving) const Text('Saving recording…'),
                if (_unsaved != null && !_saving)
                  const Text('Could not save the recording'),
                const SizedBox(height: 16),
                ..._readings(controller),
              ],
              const SizedBox(height: 16),
              Text(
                'Saved recordings',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (_listFailed)
                const Text('Could not load saved recordings')
              else if (_saved.isEmpty)
                const Text('No fusion recordings'),
              for (final trial in _saved)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    MaterialLocalizations.of(context)
                        .formatShortDate(trial.startedAt),
                  ),
                  subtitle: Text(
                    MaterialLocalizations.of(
                      context,
                    ).formatTimeOfDay(TimeOfDay.fromDateTime(trial.startedAt)),
                  ),
                  trailing: IconButton(
                    tooltip: 'Export CSV',
                    icon: const Icon(Icons.download_outlined),
                    onPressed: _exporting || _saving || _rows != null
                        ? null
                        : () => _export(trial),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _readings(FusionController controller) {
    final service = controller.service;
    final quality = controller.quality;
    final sameEpoch =
        controller.epochNanos == null ||
        controller.epochNanos == _baselineEpoch;
    final accepted = math.max(
      0,
      service.acceptedMeasurements - (sameEpoch ? _acceptedBase : 0),
    );
    final rejected = math.max(
      0,
      service.rejectedMeasurements - (sameEpoch ? _rejectedBase : 0),
    );
    return [
      Text('BLE-only position · ${_value(controller.rawBleMetres, 'm')}'),
      Text('PDR-only position · ${_value(controller.pdr.positionMeters, 'm')}'),
      Text('PDR prediction · ${_value(service.predictedMetres, 'm')}'),
      Text('Fused position · ${_value(service.positionMetres, 'm')}'),
      if (service.held)
        Text('Held map position · ${_value(service.displayedMetres, 'm')}'),
      if (service.alternatives.isNotEmpty)
        Text(
          'Motion hypotheses · ${service.alternatives.map((m) => _value(m, 'm')).join(' / ')}',
        ),
      Text('Kalman gain · ${_value(service.gain)}'),
      Text('Process variance · ${_value(service.processVariance, 'm²')}'),
      Text('Prediction variance · ${_value(service.predictionVariance, 'm²')}'),
      Text(
        'Measurement variance · ${_value(service.measurementVariance, 'm²')}',
      ),
      Text('Posterior variance · ${_value(service.posteriorVariance, 'm²')}'),
      Text('Position uncertainty · ${_value(service.uncertainty, 'm')}'),
      Text('Positioning confidence · ${_value(service.confidence)}'),
      Text(
        'Innovation · ${_value(service.innovation, 'm')} · NIS ${_value(service.nis)}',
      ),
      Text(
        'Innovation gate · ${service.nis == null
            ? '—'
            : service.nis! > service.settings.nisThreshold
            ? 'Outside gate'
            : 'Inside gate'}',
      ),
      Text('BLE reliability · ${_value(service.bleReliability)}'),
      Text('PDR reliability · ${_value(service.pdrReliability)}'),
      Text('Available beacons · ${quality?.availableBeacons ?? 0}'),
      if (quality != null)
        for (final entry in quality.beacons.entries)
          Text(
            '${entry.key} · ${entry.value.available ? _value(entry.value.weight) : 'Unavailable'}',
          ),
      Text('Motion · ${controller.motion.name}'),
      Text('Accepted measurements · $accepted'),
      Text('Rejected measurements · $rejected'),
      Text('Latest correction · ${_reason(service.decision)}'),
      Text(
        'Latest positioning calculation · ${controller.processingMicros} µs',
      ),
    ];
  }
}

String _value(double? value, [String? unit]) => value == null
    ? '—'
    : '${value.toStringAsFixed(2)}${unit == null ? '' : ' $unit'}';

String _reason(FusionDecision decision) => switch (decision) {
  FusionDecision.waitingForOrigin => 'Waiting for reliable BLE',
  FusionDecision.initialized => 'Initialized from BLE',
  FusionDecision.predicted => 'Validated PDR displacement',
  FusionDecision.ambiguousStep => 'Movement alternatives remain open',
  FusionDecision.uncertainPrediction =>
    'PDR uncertainty exceeds the display limit',
  FusionDecision.corrected => 'Kalman correction accepted',
  FusionDecision.directionResolved =>
    'BLE resolved and corrected a motion hypothesis',
  FusionDecision.stationaryHold => 'Stationary hold',
  FusionDecision.innovationRejected => 'Innovation rejected',
  FusionDecision.recoveryPending => 'Waiting for consistent fresh BLE',
  FusionDecision.recovered => 'Recovered from sustained BLE evidence',
  FusionDecision.weakRadio => 'BLE reliability below threshold',
  FusionDecision.dependentRound =>
    'BLE observations overlap or are too close together',
  FusionDecision.oldEvent => 'Expired or out-of-order evidence',
  FusionDecision.paused => 'Acquisition paused',
};
