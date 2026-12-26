import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/distance_calibration_provider.dart';
import '../../app/fingerprint_reference.dart';
import '../../app/fusion_controller.dart';
import '../../config/positioning_options.dart';
import '../../config/site_config.dart';
import '../../engine/localization/simple_two_beacon_tracking.dart';
import '../../engine/motion/relaxed_step_detector.dart';
import '../../engine/rssi/rssi_filter.dart';
import '../../infrastructure/ble/ble_scanner.dart';
import '../../infrastructure/motion/pdr_csv_store.dart';
import '../../infrastructure/motion/positioning_trace.dart';

const _estimator =
    'Calibrated corridor RSSI grid (Huber loss) → reliability-weighted BLE + PDR fusion';

class PositioningMonitorPage extends StatefulWidget {
  const PositioningMonitorPage({
    required this.controller,
    this.site,
    this.calibration,
    super.key,
  });
  final FusionController controller;
  final SiteConfig? site;
  final DistanceCalibrationProvider? calibration;

  @override
  State<PositioningMonitorPage> createState() => _PositioningMonitorPageState();
}

class _PositioningMonitorPageState extends State<PositioningMonitorPage> {
  static const _kind = DiagnosticCsvKind.monitor;
  final _store = DiagnosticCsvStore<DiagnosticCsvTrial>(_kind);
  final _actual = TextEditingController();
  final _log =
      ListQueue<({DateTime at, String event, Map<String, Object?> fields})>();
  final _available = <String>{};
  final _lastRanges =
      <String, ({double? range, String? rejection, String? profile})>{};
  late final Timer _timer;
  List<SavedPdrTrial> _saved = [];
  FingerprintReference? _reference;
  FingerprintMatch? _fingerprint;
  PositioningTrace? _recording;
  String? _direction, _tracking, _message;
  bool _saving = false;
  int _acceptedBase = 0, _rejectedBase = 0;
  double _walkingBase = 0;

  FusionController get _controller => widget.controller;
  String get _activeEstimator {
    if (_controller.usesSimpleTracking) {
      return _controller.simpleTrackingDiagnostics.method.label;
    }
    final method = _controller.options.estimator;
    return method.usesBeaconPair
        ? '${method.label} → reliability-weighted BLE + PDR fusion'
        : _estimator;
  }

  int get _accepted => _controller.acceptedSteps - _acceptedBase;
  int get _rejected => _controller.rejectedSteps - _rejectedBase;
  double? get _known {
    final value = double.tryParse(_actual.text.trim());
    return value != null &&
            value.isFinite &&
            value >= 0 &&
            value <= _controller.service.path.lengthMeters
        ? value
        : null;
  }

  double? get _error {
    final estimated = _controller.service.positionMetres;
    final known = _known;
    return estimated == null || known == null || _controller.service.held
        ? null
        : (estimated - known).abs();
  }

  @override
  void initState() {
    super.initState();
    _resetCounters();
    _controller.monitorEvent = _event;
    _controller.scanner.onMonitorAdvertisement = _packet;
    _event(_controller.nowNanos, 'position_estimator_selected', {
      'estimator': _activeEstimator,
    });
    _timer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => _sample(),
    );
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final saved = await _store.list();
      if (mounted) setState(() => _saved = saved);
    } catch (_) {
      // Live diagnostics are available without working export storage.
    }
    if (widget.site case final site?
        when widget.calibration?.fingerprintPreview ?? true) {
      try {
        final reference = await FingerprintReference.load(site);
        if (mounted) _reference = reference;
      } catch (_) {
        // The preview requires a matching bundled fingerprint reference.
      }
    }
  }

  void _resetCounters() {
    _acceptedBase = _controller.acceptedSteps;
    _rejectedBase = _controller.rejectedSteps;
    _walkingBase = _controller.acceptedWalkingMetres;
  }

  void _packet(BleAdvertisement packet, RssiSampleResult result) {
    if (result == RssiSampleResult.outlier) {
      _event(packet.timestampMicros * 1000, 'rssi_rejected', {
        'beacon': packet.beaconId,
        'raw_dbm': packet.rssiDbm,
        'reason': 'transient_outlier',
      });
    }
  }

  void _event(int nanos, String event, Map<String, Object?> fields) {
    final at = DateTime.now().toUtc().subtract(
      Duration(microseconds: math.max(0, _controller.nowNanos - nanos) ~/ 1000),
    );
    if (_log.length >= 200) _log.removeFirst();
    _log.add((at: at, event: event, fields: fields));
    _recording?.record(event, nanos, {'utc': at.toIso8601String(), ...fields});
  }

  void _sample() {
    final now = _controller.nowNanos;
    final radio = _controller.radio.radioReadings;
    for (final id in _controller.scanner.beaconIds) {
      if (radio.containsKey(id)) {
        if (_available.add(id)) _event(now, 'beacon_detected', {'beacon': id});
        final scanner = _controller.scanner;
        final reading = scanner.readingFor(id);
        final state = (
          range: reading?.distance?.metres,
          rejection: reading?.rangeRejection,
          profile: scanner.calibrationMode?.name,
        );
        if (_lastRanges[id] != state) {
          _lastRanges[id] = state;
          final fit = scanner.calibrationFor(id);
          final quality = _controller.quality?.beacons[id];
          _event(
            now,
            state.rejection == null ? 'distance_updated' : 'distance_rejected',
            {
              'beacon': id,
              'profile': state.profile,
              'reference_dbm': fit?.referenceRssiDbm,
              'path_loss_exponent': fit?.pathLossExponent,
              'r_squared': fit?.rSquared,
              'rmse_db': fit?.fitRmseDb,
              'raw_dbm': reading?.rssiDbm,
              'filtered_dbm': reading?.filteredRssiDbm,
              'raw_distance_m': reading?.rawDistance?.metres,
              'converted_distance_m': reading?.convertedDistance?.metres,
              'distance_m': state.range,
              'distance_change_m': reading?.distanceChangeMetres,
              'reason': state.rejection,
              'signal_confidence': quality?.signalConfidence,
              'weight': quality?.weight,
            },
          );
        }
      } else if (_available.remove(id)) {
        _lastRanges.remove(id);
        _event(now, 'beacon_lost', {'beacon': id});
      }
    }
    final direction = _controller.corridorDirection.name;
    if (direction != _direction) {
      _direction = direction;
      _event(now, 'movement_direction_changed', {'direction': direction});
    }
    final tracking = _controller.trackingStatus;
    if (tracking != _tracking) {
      _tracking = tracking;
      _event(now, 'tracking_status_changed', {'status': tracking});
    }
    _fingerprint = _reference?.match(_controller.scanner);
    final trace = _recording;
    if (trace != null) {
      final quality = _controller.quality;
      final pair = _controller.simplePair ?? quality?.estimate.nearestTwo;
      final simple = _controller.simpleTrackingDiagnostics;
      trace.record('position_snapshot', now, {
        'utc': DateTime.now().toUtc().toIso8601String(),
        'raw_ble_m': _controller.radio.estimateRawRssi().positionMeters,
        'unweighted_filtered_ble_m': _controller.rawBleMetres,
        'ble_m': _controller.bleMeasurementMetres,
        'pdr_m': _controller.service.predictedMetres,
        'fused_m': _controller.service.positionMetres,
        'marker_m': _controller.displayedMetres.value,
        'fingerprint_m': _fingerprint?.metres,
        'known_m': _known,
        'absolute_error_m': _error,
        'confidence': _controller.usesSimpleTracking
            ? simple.confidence
            : _controller.service.confidence,
        'accepted_steps': _accepted,
        'rejected_steps': _rejected,
        'ble_filter': _controller.options.filter.name,
        'distance_filter': _controller.scanner.distanceFilterMode.name,
        'estimator': _controller.scanner.positionEstimator.name,
        if (_controller.usesSimpleTracking) ...{
          'simple_method': simple.method.label,
          'simple_available_beacons': simple.availableBeacons,
          'simple_last_edge_start_id': simple.edge?.startId,
          'simple_last_edge_end_id': simple.edge?.endId,
          'simple_last_edge_start_m': simple.edge?.startMetres,
          'simple_last_edge_end_m': simple.edge?.endMetres,
          'simple_remaining_beacon_id': simple.remainingBeaconId,
          'simple_remaining_range_m': simple.remainingRangeMetres,
          'simple_target_m': simple.targetMetres,
          'simple_displayed_m': simple.displayedMetres,
          'simple_increment_m': simple.appliedIncrementMetres,
          'simple_confidence': simple.confidence,
          'simple_reason': simple.reason,
        },
        'nearest_pair': pair == null
            ? null
            : '${pair.startBeaconId} + ${pair.endBeaconId}',
        'closest_beacon': pair?.measuredClosestBeaconId,
        'reference_beacon': pair?.closestBeaconId,
        'pair_segment_m': pair?.segmentLengthMetres,
        'pair_position_m': pair?.metres,
        'pair_confidence': pair?.confidence,
        'pair_measurement_confidence': pair == null
            ? null
            : quality?.measurement?.reliability,
        'pair_provisional': pair?.provisional,
        'pair_disagreement_m': pair?.rangeDisagreementMetres,
        'pair_beyond_segment': pair?.beyondSegmentBeaconIds.join(' + '),
        'pair_clamped': pair?.rangeClamped,
        'stationary_hold_enabled': _controller.options.stationaryHold,
        'stationary_position_held': _controller.service.stationaryPositionHeld,
        'step_detection': _controller.options.stepDetection,
        'step_position_updates': _controller.stepPositionUpdates,
        'phone_heading_deg': _controller.phoneHeading.value,
        'map_corridor_heading_deg': _controller.mapCorridorHeading,
        'requested_displacement_m': _controller.lastRequestedStepMetres,
        'applied_displacement_m': _controller.lastAppliedStepMetres,
        'position_update': _controller.lastStepDisposition,
        ..._controller.stepPriorityDiagnostics,
      });
      if (trace.full) unawaited(_stop('buffer_limit'));
    }
    setState(() {});
  }

  void _start() {
    setState(() {
      _recording = PositioningTrace(
        DateTime.now().toUtc(),
        _controller.nowNanos,
        rowLimit: 6000,
      );
      _message = 'Recording positioning events';
    });
    _event(_controller.nowNanos, 'position_estimator_selected', {
      'estimator': _activeEstimator,
      'profile': _controller.scanner.calibrationMode?.name,
    });
  }

  Future<void> _stop(String reason) async {
    final trace = _recording;
    if (trace == null) return;
    setState(() {
      _recording = null;
      _saving = true;
    });
    try {
      await _store.save(trace.finish(_kind, _controller.nowNanos, reason));
      final saved = await _store.list();
      if (mounted) {
        setState(() {
          _saved = saved;
          _message = 'Recording saved';
        });
      }
    } catch (_) {
      if (mounted) setState(() => _message = 'Could not save recording');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _export(String id) async {
    try {
      await _store.export(id);
    } catch (_) {
      if (mounted) setState(() => _message = 'Could not export CSV');
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    _controller.monitorEvent = null;
    _controller.scanner.onMonitorAdvertisement = null;
    if (_recording case final trace?) {
      unawaited(
        _store
            .save(trace.finish(_kind, _controller.nowNanos, 'page_closed'))
            .catchError((Object _) {}),
      );
    }
    _actual.dispose();
    super.dispose();
  }

  String _fmt(num? value, [String unit = '']) =>
      value == null ? '—' : '${value.toStringAsFixed(2)}$unit';

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final site = widget.site;
    final activeSite = site == null
        ? null
        : widget.calibration?.apply(site) ?? site;
    final service = controller.service;
    final raw = controller.radio.estimateRawRssi();
    final filtered = controller.radio.tracking.value.estimate;
    final quality = controller.quality;
    final direction = controller.corridorDirection.name;
    final stepDirection = switch (controller.lastStepDirection?.sign) {
      -1 => 'Toward B1',
      1 => 'Toward B3',
      0 => 'No along-corridor movement',
      _ => 'Uncertain',
    };
    final last = controller.lastAcceptedStep;
    return Scaffold(
      appBar: AppBar(title: const Text('Positioning Monitor')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _section(context, 'Live beacon readings'),
          Text(
            'Scanner ${controller.scanner.status.name} · ${controller.scanner.calibrationMode?.label ?? 'Configured calibration'}',
          ),
          Text('BLE filter ${controller.scanner.filterMode.label}'),
          Text(
            'Estimated distance filter ${controller.scanner.distanceFilterMode.label}',
          ),
          for (final beacon in activeSite?.beacons ?? const <BeaconConfig>[])
            _beacon(beacon),
          _section(context, 'Position estimator'),
          Text(
            'Positioning mode ${controller.usesSimpleTracking
                ? 'Simple Two-Beacon Tracking'
                : controller.usesStepPriority
                ? PositioningMode.stepPriority.label
                : PositioningMode.normal.label}',
          ),
          Text(_activeEstimator),
          if (controller.usesSimpleTracking) ..._simpleReadout(),
          if ((controller.simplePair ?? quality?.estimate.nearestTwo)
              case final pair?) ...[
            Text(
              'Selected pair ${pair.startBeaconId} → ${pair.endBeaconId} · Segment ${_fmt(pair.segmentLengthMetres, ' m')}',
            ),
            Text(
              'Closest beacon ${pair.measuredClosestBeaconId}${pair.closestBeaconId == pair.measuredClosestBeaconId ? '' : ' · Retained reference ${pair.closestBeaconId}'}',
            ),
            Text(
              'Pair estimate ${_fmt(pair.metres, ' m')} · Confidence ${_fmt(quality?.measurement?.reliability ?? pair.confidence)}${pair.provisional ? ' · Provisional' : ''}',
            ),
            Text(
              'Range disagreement ${_fmt(pair.rangeDisagreementMetres, ' m')}',
            ),
            if (pair.beyondSegmentBeaconIds.isNotEmpty)
              Text(
                'Ranges beyond the segment ${pair.beyondSegmentBeaconIds.join(', ')}',
              ),
            if (pair.rangeClamped)
              const Text('Nearest distance clamped to the segment endpoint'),
          ] else if (!controller.usesSimpleTracking &&
              controller.options.estimator.usesBeaconPair)
            const Text(
              'Awaiting a usable pair of fresh beacons on the corridor',
            ),
          if (!controller.usesSimpleTracking)
            Text(
              'Stationary hold ${service.stationaryPositionHeld
                  ? 'holding position'
                  : controller.options.stationaryHold
                  ? 'enabled'
                  : 'off'}',
            ),
          const Text(
            'Distance profiles are selectable in Settings. Fingerprint preview is diagnostic.',
          ),
          if (!controller.usesSimpleTracking)
            Text(
              'Available ${quality?.availableBeacons ?? 0} · Usable ${quality?.usedBeaconIds.length ?? 0}',
            ),
          if (!controller.usesSimpleTracking)
            Text(
              'Used for BLE measurement ${quality?.measurement == null ? '—' : quality!.usedBeaconIds.join(' + ')}',
            ),
          Text(
            'Raw BLE (raw RSSI) ${_fmt(raw.positionMeters, ' m')} · ${raw.status.name}',
          ),
          Text(
            'Raw BLE alternative ${_fmt(raw.alternativeMeters, ' m')} · Compatible span ${_fmt(raw.compatibleSpanMeters, ' m')}',
          ),
          Text(
            'Weighted candidate ${_fmt(quality?.estimate.positionMeters, ' m')} · Alternative ${_fmt(quality?.estimate.alternativeMeters, ' m')}',
          ),
          Text(
            'Filtered BLE ${_fmt(filtered.positionMeters, ' m')} · Qualified measurement ${_fmt(controller.bleMeasurementMetres, ' m')}',
          ),
          Text(
            'PDR prediction ${_fmt(service.predictedMetres, ' m')} · Candidates ${service.alternatives.map((m) => _fmt(m, ' m')).join(' / ')}',
          ),
          Text(
            'Fingerprint preview ${_fmt(_fingerprint?.metres, ' m')} · Score ${_fmt(_fingerprint?.score)}',
          ),
          if (!controller.usesSimpleTracking) ...[
            Text(
              'Final fused position ${_fmt(service.positionMetres, ' m')} · Marker ${_fmt(controller.displayedMetres.value, ' m')}',
            ),
            Text(
              'Confidence ${_fmt(service.confidence)} · ${controller.motion.name} · $direction',
            ),
          ],
          Text(
            'Relocalization ${controller.acquisitionStatus.value.label} · ${service.decision.name}',
          ),
          Text(
            'Pending position correction ${_fmt(service.pendingCorrectionMetres, ' m')}',
          ),
          if (controller.usesStepPriority) ...[
            if (controller.radio.acquiringStepPriorityOrigin)
              const Text(
                'Origin uses fresh calibrated ranges before the distance increment filter',
              ),
            Text(
              service.stepPriorityCorrectionReason?.label ??
                  'Waiting for BLE correction evidence',
            ),
            Text(
              'BLE disagreement ${_fmt(service.stepPriorityDisagreement, ' m')} · Threshold ${_fmt(controller.options.correctionDisagreementMetres, ' m')} · Agreement tolerance ${_fmt(controller.options.correctionAgreementMetres, ' m')}',
            ),
            Text(
              'Independent rounds ${service.stepPriorityValidationRounds} · Evidence ${_fmt(service.stepPriorityValidationNanos / 1e9, ' s')} of ${_fmt(controller.options.correctionValidation.inMilliseconds / 1000, ' s')} · Applied correction ${_fmt(service.stepPriorityAppliedCorrection, ' m')}',
            ),
          ],
          Text(
            'Last reliable position ${_fmt(controller.lastReliableMetres, ' m')}',
          ),
          TextField(
            controller: _actual,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Actual corridor position from B1 (m)',
              errorText: _actual.text.trim().isNotEmpty && _known == null
                  ? 'Enter a distance on the corridor'
                  : null,
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          Text('Absolute position error ${_fmt(_error, ' m')}'),
          _section(context, 'Live step counter'),
          Text(
            '$_accepted',
            key: const Key('positioning-monitor-step-count'),
            style: Theme.of(context).textTheme.displayMedium,
          ),
          Text(
            controller.usesRelaxedDetector
                ? RelaxedAdaptiveStepDetector.name
                : 'Adaptive Peak–Valley Revision 2',
          ),
          Text('Accepted $_accepted · Rejected $_rejected'),
          Text(
            'Step detection ${controller.options.stepDetection ? 'enabled' : 'disabled'} · PDR position updates ${controller.stepPositionUpdates ? 'enabled' : 'disabled'}',
          ),
          Text(
            'Heading ${_fmt(controller.phoneHeading.value, '°')} · On map ${_fmt(controller.mapRelativePhoneHeading, '°')} · B1 → B3 ${_fmt(controller.mapCorridorHeading, '°')}',
          ),
          Text(controller.options.direction.label),
          Text(
            'Positioning step length ${_fmt(controller.positioningStepMetres, ' m')} · Estimated walking distance ${_fmt(controller.acceptedWalkingMetres - _walkingBase, ' m')}',
          ),
          Text(
            'Last accepted step ${last?.timestampNanos ?? '—'} ns since boot · Confidence ${_fmt(last?.confidence)}',
          ),
          Text(
            'Selected movement $stepDirection · ${controller.lastStepDirection?.source ?? '—'} · BLE $direction',
          ),
          Text(
            'Requested displacement ${_fmt(controller.lastRequestedStepMetres, ' m')} · Applied ${_fmt(controller.lastAppliedStepMetres, ' m')}',
          ),
          Text(
            'Position update ${controller.lastStepDisposition ?? 'Awaiting a counted step'}',
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: () => setState(_resetCounters),
              child: const Text('Reset Counter'),
            ),
          ),
          _section(context, 'Positioning event log'),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              FilledButton(
                onPressed: _recording != null || _saving ? null : _start,
                child: const Text('Start recording'),
              ),
              OutlinedButton(
                onPressed: _recording == null ? null : () => _stop('stopped'),
                child: const Text('Stop recording'),
              ),
              TextButton(
                onPressed: () => setState(_log.clear),
                child: const Text('Clear displayed logs'),
              ),
            ],
          ),
          if (_message case final message?) Text(message),
          for (final trial in _saved)
            ListTile(
              title: Text(trial.startedAt.toLocal().toString()),
              trailing: IconButton(
                tooltip: 'Export positioning CSV',
                onPressed: () => _export(trial.id),
                icon: const Icon(Icons.download),
              ),
            ),
          for (final row in _log.toList().reversed.take(35))
            Text(
              '${row.at.toLocal().toIso8601String().substring(11, 23)} · ${row.event} · ${row.fields.entries.map((entry) => '${entry.key} ${entry.value ?? '—'}').join(', ')}',
            ),
        ],
      ),
    );
  }

  List<Widget> _simpleReadout() {
    final state = _controller.simpleTrackingDiagnostics;
    final edge = state.edge;
    return [
      Text('Usable beacons ${state.availableBeacons}'),
      Text(
        'Last active edge ${edge == null ? '—' : '${edge.startId} → ${edge.endId} (${_fmt(edge.startMetres, ' m')} to ${_fmt(edge.endMetres, ' m')})'}',
      ),
      if (state.remainingBeaconId case final id?)
        Text(
          'Remaining beacon $id · Range ${_fmt(state.remainingRangeMetres, ' m')}',
        ),
      Text(
        'Target ${_fmt(state.targetMetres, ' m')} · Displayed ${_fmt(state.displayedMetres, ' m')}',
      ),
      Text(
        'Applied increment ${_fmt(state.appliedIncrementMetres, ' m')} · Confidence ${_fmt(state.confidence)}',
      ),
      Text(state.reason),
    ];
  }

  Widget _section(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 8),
    child: Text(title, style: Theme.of(context).textTheme.titleLarge),
  );

  Widget _beacon(BeaconConfig beacon) {
    final path = widget.site!.corridor;
    final longitudinal =
        beacon.longitudinalMeters ??
        ((beacon.position.x - path.start.x) * (path.end.x - path.start.x) +
                (beacon.position.y - path.start.y) *
                    (path.end.y - path.start.y)) /
            path.lengthMeters;
    final scanner = _controller.scanner;
    final reading = scanner.readingFor(beacon.id);
    final quality = _controller.quality?.beacons[beacon.id];
    final calibration = scanner.calibrationFor(beacon.id);
    final fresh = _controller.radio.radioReadings.containsKey(beacon.id);
    final simple = _controller.simpleTrackingDiagnostics;
    final used = _controller.usesSimpleTracking
        ? switch (simple.method) {
            SimpleTrackingMethod.twoBeacon =>
              _controller.simplePair?.contributors.containsKey(beacon.id) ??
                  false,
            SimpleTrackingMethod.singleBeacon =>
              simple.remainingBeaconId == beacon.id,
            SimpleTrackingMethod.hold => false,
          }
        : _controller.quality?.measurement != null &&
              (_controller.quality?.usedBeaconIds.contains(beacon.id) ?? false);
    final reason = !beacon.enabled
        ? 'Disabled'
        : reading == null
        ? 'Awaiting advertisement'
        : !reading.isFresh
        ? 'Lost or stale'
        : reading.rangeRejection != null
        ? reading.rangeRejection!
        : reading.isOutlier
        ? 'Latest raw RSSI rejected by outlier filter'
        : calibration == null
        ? 'RSSI accepted · calibration unavailable'
        : !fresh
        ? 'Filtered reading expired'
        : used
        ? reading.distance?.outsideCalibrationRange == true
              ? 'Accepted with reduced weight for extrapolation'
              : 'Accepted for BLE measurement'
        : 'RSSI accepted · no qualifying contribution';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${beacon.id} · ${beacon.name ?? beacon.id} · ${beacon.macAddress ?? '—'} · ${_fmt(longitudinal, ' m')}',
            ),
            Text('Broadcast ${fresh ? 'fresh' : 'unavailable'} · $reason'),
            Text(
              'Raw RSSI ${_fmt(reading?.rssiDbm, ' dBm')} · Filtered RSSI ${_fmt(reading?.filteredRssiDbm, ' dBm')}',
            ),
            Text('Latest RSSI increment ${_fmt(reading?.incrementDb, ' dB')}'),
            Text(
              'Distance before range filter ${_fmt(reading?.convertedDistance?.metres, ' m')} · Latest distance change ${_fmt(reading?.distanceChangeMetres, ' m')}',
            ),
            Text(
              'Raw distance ${_fmt(reading?.rawDistance?.metres, ' m')} · Filtered distance ${_fmt(reading?.distance?.metres, ' m')}',
            ),
            Text(
              'RSSI at 1 m ${_fmt(calibration?.referenceRssiDbm, ' dBm')} · n ${calibration?.pathLossExponent.toStringAsFixed(3) ?? '—'}',
            ),
            Text(
              'Profile ${scanner.calibrationMode?.label ?? 'Configured calibration'} · R² ${calibration?.rSquared?.toStringAsFixed(4) ?? '—'} · RMSE ${_fmt(calibration?.fitRmseDb, ' dB')}',
            ),
            Text(
              'Signal σ ${fresh ? _fmt(math.sqrt(scanner.varianceFor(beacon.id)), ' dB') : '—'} · Signal confidence ${_fmt(quality?.signalConfidence)} · Positioning weight ${_fmt(quality?.weight)}',
            ),
            Text(
              'Last advertisement ${reading == null ? '—' : '${reading.timestampMicros} µs since boot · ${(reading.age.inMilliseconds / 1000).toStringAsFixed(2)} s ago'}',
            ),
          ],
        ),
      ),
    );
  }
}
