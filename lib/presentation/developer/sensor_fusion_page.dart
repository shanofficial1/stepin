import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/fusion_controller.dart';
import '../../app/navigation_controller.dart';
import '../../config/site_config.dart';
import '../../engine/motion/step_detector.dart';
import '../../engine/fusion/sensor_fusion_service.dart';
import '../../infrastructure/motion/pdr_csv_store.dart';
import '../../infrastructure/motion/positioning_trace.dart';
import '../map/corridor_map.dart';
import '../map/floor_plan_projection.dart';
import 'step_test_page.dart';

class SensorFusionPage extends StatefulWidget {
  const SensorFusionPage({
    required this.controller,
    this.site,
    this.navigation,
    super.key,
  });

  final FusionController? controller;
  final SiteConfig? site;
  final NavigationController? navigation;

  @override
  State<SensorFusionPage> createState() => _SensorFusionPageState();
}

class _SensorFusionPageState extends State<SensorFusionPage> {
  final _store = DiagnosticCsvStore<DiagnosticCsvTrial>(
    DiagnosticCsvKind.fusion,
  );
  List<SavedPdrTrial> _saved = [];
  PositioningTrace? _trace;
  final _activity = TextEditingController();
  final _groundTruth = TextEditingController();
  bool _showMap = false;
  bool _compareRevision3 = false;
  bool _compareRevision4 = false;
  StepDetector? _baselineDetector;
  int _stepAcceptedBase = 0, _stepRejectedBase = 0;
  DiagnosticCsvTrial? _unsaved;
  bool _saving = false;
  bool _exporting = false;
  bool _listFailed = false;
  int _acceptedBase = 0;
  int _rejectedBase = 0;
  int? _baselineEpoch;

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
    final controller = widget.controller!;
    final trace = PositioningTrace(DateTime.now(), controller.nowNanos);
    if (!controller.attachTrace(trace)) return;
    if (widget.site case final site?) {
      final projection = FloorPlanProjection(site);
      for (final beacon in site.beacons.where((beacon) => beacon.enabled)) {
        final point = projection.svgAtSite((
          x: beacon.position.x,
          y: beacon.position.y,
        ));
        trace.record('beacon_map_reference', trace.startNanos, {
          'beacon_id': beacon.id,
          'map_x_mm': point?.x,
          'map_y_mm': point?.y,
          'map_target_m': beacon.longitudinalMeters,
        });
      }
    }
    setState(() => _trace = trace);
    _sample();
  }

  void _sample() {
    final trace = _trace;
    final controller = widget.controller;
    if (trace == null || controller == null) return;
    final now = controller.nowNanos;
    if (!controller.active) {
      _stop('pause');
    } else if (trace.full ||
        now - trace.startNanos >= PositioningTrace.durationNanos) {
      _stop('limit');
    } else {
      final site = widget.site;
      final marker = _markerMetres(controller);
      final point = _svgAt(marker);
      final session = widget.navigation?.session;
      trace.record('map', now, {
        'site_version': site?.siteVersion,
        'map_x_mm': point?.x,
        'map_y_mm': point?.y,
        'map_target_m': marker,
        'corridor_start_svg_mm': _point(site?.references.start),
        'corridor_end_svg_mm': _point(site?.references.end),
        'destination_id': session?.destination?.config.id,
        'remaining_m': _remainingMetres,
        'navigation_state': session?.guidance.state.name,
      });
    }
  }

  void _stop(String reason, {bool closing = false}) {
    final trace = _trace;
    final controller = widget.controller;
    if (trace == null || controller == null) return;
    controller.detachTrace(trace);
    final steps = int.tryParse(_groundTruth.text.trim());
    final trial = trace.finish(
      DiagnosticCsvKind.fusion,
      controller.nowNanos,
      reason,
      label: _activity.text.trim(),
      actualSteps: steps != null && steps >= 0 ? steps : null,
      device: controller.motionDevice,
    );
    _trace = null;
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
    if (_trace == null) {
      if (_compareRevision3) widget.controller?.setRevision3Preview(true);
      if (_compareRevision4) widget.controller?.setRevision4Preview(true);
    }
    setState(() {
      _baselineEpoch = widget.controller?.epochNanos;
      _acceptedBase = service?.acceptedMeasurements ?? 0;
      _rejectedBase = service?.rejectedMeasurements ?? 0;
      _baselineDetector = widget.controller?.stepDetector;
      _stepAcceptedBase = _baselineDetector?.acceptedCount ?? 0;
      _stepRejectedBase = _baselineDetector?.rejectedCount ?? 0;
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
    if (_compareRevision3) widget.controller?.setRevision3Preview(false);
    if (_compareRevision4) widget.controller?.setRevision4Preview(false);
    _activity.dispose();
    _groundTruth.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return Scaffold(
      appBar: AppBar(title: const Text('System Test')),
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
                            _trace == null &&
                            !_saving &&
                            !_exporting &&
                            _unsaved == null
                        ? _start
                        : null,
                    child: const Text('Start'),
                  ),
                  OutlinedButton(
                    onPressed: _trace == null ? null : () => _stop('stop'),
                    child: const Text('Stop'),
                  ),
                  TextButton(
                    onPressed: _trace == null && !_saving ? _reset : null,
                    child: const Text('Reset diagnostic counters'),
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
                if (_trace != null)
                  Text('Recording · ${_trace!.rowCount} rows'),
                if (_saving) const Text('Saving recording…'),
                if (_unsaved != null && !_saving)
                  const Text('Could not save the recording'),
                const SizedBox(height: 16),
                TextField(
                  controller: _activity,
                  maxLength: 80,
                  decoration: const InputDecoration(labelText: 'Test activity'),
                ),
                TextField(
                  controller: _groundTruth,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Manually counted genuine steps',
                  ),
                ),
                SwitchListTile(
                  title: const Text('Preview experimental Revision 3'),
                  subtitle: const Text(
                    'Comparison steps are for diagnostics only',
                  ),
                  contentPadding: EdgeInsets.zero,
                  value: _compareRevision3,
                  onChanged: _trace != null
                      ? null
                      : (enabled) {
                          controller.setRevision3Preview(enabled);
                          setState(() => _compareRevision3 = enabled);
                        },
                ),
                if (_compareRevision3) ...[
                  if (controller.revision3Preview case final experimental?) ...[
                    Text(
                      'Revision 3 · ${experimental.acceptedCount} accepted · '
                      '${experimental.rejectedCount} rejected',
                    ),
                    if (experimental.latest case final decision?)
                      Text('Revision 3 · ${stepDecisionLabel(decision)}'),
                    if (experimental.latest?.revision3Evidence
                        case final evidence?)
                      Text(
                        'Wrist fit · ${_value(evidence.rotationExplained)} · '
                        'Coverage · ${_value(evidence.rotationFitCoverage)}',
                      ),
                  ] else
                    const Text('Waiting for aligned motion'),
                ],
                SwitchListTile(
                  title: const Text('Preview experimental Revision 4'),
                  subtitle: const Text(
                    'Comparison steps are for diagnostics only',
                  ),
                  contentPadding: EdgeInsets.zero,
                  value: _compareRevision4,
                  onChanged: _trace != null
                      ? null
                      : (enabled) {
                          controller.setRevision4Preview(enabled);
                          setState(() => _compareRevision4 = enabled);
                        },
                ),
                if (_compareRevision4)
                  if (controller.revision4Preview case final experimental?) ...[
                    Text(
                      'Revision 4 · ${experimental.acceptedCount} accepted · '
                      '${experimental.rejectedCount} rejected',
                    ),
                    if (experimental.latest case final decision?)
                      Text('Revision 4 · ${stepDecisionLabel(decision)}'),
                    if (experimental.latest?.revision4Evidence
                        case final evidence?)
                      Text(
                        'Context · ${evidence.context.name} · '
                        'Wrist fit · ${_value(evidence.fitExplained)} · '
                        'Residual RMS · ${_value(evidence.residualRms)} m/s²',
                      ),
                  ] else
                    const Text('Waiting for aligned motion'),
                if (widget.site case final site?) ...[
                  SwitchListTile(
                    title: const Text('Show map preview'),
                    value: _showMap,
                    onChanged: (value) => setState(() => _showMap = value),
                    subtitle: site.hasCorridorAlignment
                        ? null
                        : const Text('Corridor alignment pending'),
                  ),
                  if (_showMap)
                    SizedBox(
                      height: 260,
                      child: CorridorMap(
                        site: site,
                        destination:
                            widget.navigation?.session.destination?.config,
                        route: widget.navigation?.route,
                        destinationAccess: widget.navigation?.access,
                        reliablePositionMeters: _navigating
                            ? widget.navigation?.markerPosition
                            : controller.displayedMetres,
                        heldPositionAge: _navigating
                            ? widget.navigation?.markerHeldAge
                            : controller.heldAge,
                        showBeacons: true,
                      ),
                    ),
                ],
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
                    onPressed: _exporting || _saving || _trace != null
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

  bool get _navigating => widget.navigation?.session.access != null;

  double? _markerMetres(FusionController controller) => _navigating
      ? widget.navigation?.markerPosition.value
      : controller.displayedMetres.value;

  double? get _remainingMetres {
    final decimetres = widget.navigation?.session.guidance.remainingDecimetres;
    return decimetres == null ? null : decimetres / 10;
  }

  MapPixel? _svgAt(double? metres) {
    final site = widget.site;
    if (site == null || metres == null) return null;
    return FloorPlanProjection(site).svgAtSite(site.corridor.pointAt(metres));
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
    final detector = controller.stepDetector;
    final latest = detector?.latest;
    final sameDetector = identical(detector, _baselineDetector);
    final steps =
        (detector?.acceptedCount ?? 0) - (sameDetector ? _stepAcceptedBase : 0);
    final rejects =
        (detector?.rejectedCount ?? 0) - (sameDetector ? _stepRejectedBase : 0);
    final pending = detector?.pendingCount ?? 0;
    final pdr = controller.pdr;
    final direction = pdr.directionAt(controller.nowNanos);
    final marker = _markerMetres(controller);
    final site = widget.site;
    final measurement = quality?.measurement;
    return [
      Text('Tracking · ${controller.trackingStatus}'),
      if (controller.scanner.calibrationMode case final mode?)
        Text('Distance calibration · ${mode.label}'),
      Text(
        controller.usesRelaxedDetector
            ? 'Navigation detector · Relaxed Adaptive'
            : 'Navigation detector · Revision 2',
      ),
      Text(
        'Production direction · ${switch (controller.corridorDirection.name) {
          'towardB1' => 'Toward B1',
          'towardB3' => 'Toward B3',
          'stationary' => 'Stationary',
          _ => 'Uncertain',
        }} · Confidence ${_value(controller.directionEvidence?.confidence)}',
      ),
      Text(
        'Last saved reliable position · ${_value(controller.savedPosition?.metres, 'm')}',
      ),
      Text(
        'Pending correction · ${_value(service.pendingCorrectionMetres, 'm')}',
      ),
      if (controller.usesStepPriority)
        Text(
          'Step-Priority · ${service.stepPriorityCorrectionReason?.label ?? 'Waiting for BLE'} · ${service.stepPriorityValidationRounds} independent rounds',
        ),
      Text(
        'Relocalization · ${service.relocalizing
            ? controller.acquisitionStatus.value.label
            : controller.active
            ? 'ready'
            : 'paused'}',
      ),
      Text(
        'Candidates · ${steps + rejects + pending} total · $pending pending',
      ),
      Text('Accepted steps · $steps · Rejected candidates · $rejects'),
      Text(
        'Step motion · ${detector?.stateAt(controller.nowNanos).name ?? 'unavailable'}',
      ),
      Text('Step confidence · ${_value(latest?.confidence)}'),
      if (latest != null)
        Text(
          '${stepDecisionLabel(latest)} · ${_value(latest.latencyNanos / 1000000, 'ms')}',
        ),
      Text(
        'Step length · ${_value(pdr.latestLengthMeters, 'm')} · Coefficient ${_value(pdr.coefficient)}',
      ),
      Text('Walking distance · ${_value(pdr.totalWalkingMeters, 'm')}'),
      Text(
        'Signed PDR displacement · ${_value(pdr.longitudinalDisplacementMeters, 'm')}',
      ),
      Text(
        'PDR direction · ${direction.direction.name} · Confidence ${_value(direction.confidence)}',
      ),
      Text(
        'PDR uncertainty · ${_value(pdr.uncertaintyAt(controller.nowNanos), 'm')}',
      ),
      Text('BLE measurement · ${_value(controller.bleMeasurementMetres, 'm')}'),
      Text(
        'BLE uncertainty · ${_value(measurement == null ? null : math.sqrt(measurement.variance), 'm')}',
      ),
      Text('BLE-only position · ${_value(controller.rawBleMetres, 'm')}'),
      Text(
        'BLE-only compatible span · ${_value(controller.radio.tracking.value.estimate.compatibleSpanMeters, 'm')}',
      ),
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
      for (final id in controller.scanner.beaconIds) _beacon(controller, id),
      Text('Motion · ${controller.motion.name}'),
      Text(
        'Map target · ${_value(marker, 'm')} · SVG ${_point(_svgAt(marker))}',
      ),
      if (site != null) ...[
        Text('B1 endpoint · ${_point(site.references.start)}'),
        Text('B3 endpoint · ${_point(site.references.end)}'),
        for (final beacon in site.beacons.where((beacon) => beacon.enabled))
          Text(
            '${beacon.id} map marker · ${_point(FloorPlanProjection(site).svgAtSite((x: beacon.position.x, y: beacon.position.y)))}',
          ),
      ],
      Text(
        'Destination · ${widget.navigation?.session.destination?.config.name ?? '—'}',
      ),
      Text('Remaining distance · ${_value(_remainingMetres, 'm')}'),
      Text('Accepted measurements · $accepted'),
      Text('Rejected measurements · $rejected'),
      Text('Latest correction · ${_reason(service.decision)}'),
      Text(
        'Latest positioning calculation · ${controller.processingMicros} µs',
      ),
    ];
  }

  Widget _beacon(FusionController controller, String id) {
    final reading = controller.scanner.readingFor(id);
    final quality = controller.quality?.beacons[id];
    final rangeLabel = controller.scanner.hasProvisionalCalibration(id)
        ? 'Provisional range'
        : 'Estimated range';
    return Text(
      '$id · RSSI ${_value(reading?.rssiDbm.toDouble(), 'dBm')} · '
      'Filtered ${_value(reading?.filteredRssiDbm, 'dBm')} · '
      '$rangeLabel ${_value(reading?.distance?.metres, 'm')} · '
      '${reading?.distance?.outsideCalibrationRange == true && !controller.scanner.hasProvisionalCalibration(id) ? 'Extrapolated · ' : ''}'
      'Raw range ${_value(reading?.rawDistance?.metres, 'm')}${reading?.rawDistance?.outsideCalibrationRange == true && !controller.scanner.hasProvisionalCalibration(id) ? ' (extrapolated)' : ''} · '
      '${reading?.isFresh == true ? 'fresh' : 'stale or missing'} · '
      'Age ${_value(reading?.age.inMilliseconds.toDouble(), 'ms')} · '
      'Weight ${_value(quality?.weight)}',
    );
  }
}

String _point(MapPixel? point) => point == null
    ? '—'
    : '${point.x.toStringAsFixed(1)}, ${point.y.toStringAsFixed(1)} mm';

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
  FusionDecision.radioLaggingStep => 'BLE is still near the pre-step position',
  FusionDecision.oldEvent => 'Expired or out-of-order evidence',
  FusionDecision.paused => 'Acquisition paused',
};
