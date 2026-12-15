import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../config/positioning_options.dart';
import '../engine/localization/corridor_fix_gate.dart';
import '../engine/localization/corridor_localizer.dart';
import '../engine/localization/nearest_two_beacon_estimator.dart';
import '../engine/rssi/log_distance_ranging.dart';
import '../engine/rssi/rssi_filter.dart';
import '../infrastructure/ble/ble_scanner.dart';
import 'ble_scan_controller.dart';

/// Coalesces filtered samples and publishes positions without notifying the map
/// about packet traffic. A one-shot timer expires evidence during radio silence.
final class CorridorPositionController {
  CorridorPositionController(
    this._scanner, {
    required this._localizer,
    CorridorFixGate? gate,
    this.updateInterval = const Duration(milliseconds: 100),
    this.staleTimeout,
  }) : _gate = gate ?? CorridorFixGate() {
    _scanner.addListener(_evaluate);
    _updates = _scanner.filteredUpdates.listen(_onFiltered);
    _evaluate();
  }

  final Duration updateInterval;
  final Duration? staleTimeout;
  final BleScanController _scanner;
  CorridorEstimator _localizer;
  CorridorEstimator get localizer => _localizer;
  final CorridorFixGate _gate;
  late final StreamSubscription<FilteredRssi> _updates;
  Timer? _evaluation;
  Timer? _expiry;
  Timer? _ageUpdates;
  int _newestPacketMicros = 0;
  int _requireReadingsAfterMicros = -1;
  Map<String, FilteredRssi> _radioReadings = const {};
  Map<String, FilteredRssi> get radioReadings => _radioReadings;
  Map<String, FilteredRssi>? _positionReadings;
  Map<String, FilteredRssi>? get positionReadings => _positionReadings;
  Map<String, BeaconDistance>? _distanceReadings;
  final _pairSelection = BeaconPairSelection();
  bool acquiringStepPriorityOrigin = false;
  bool _usedImmediateRanges = false;
  bool get usedImmediateRanges => _usedImmediateRanges;
  Map<String, BeaconDistance>? get nearestTwoReadings =>
      _scanner.positionEstimator.usesBeaconPair ? _distanceReadings : null;
  Iterable<int> get positionObservationMicros =>
      _distanceReadings?.values.map((range) => range.timestampMicros) ??
      _radioReadings.entries
          .where((entry) => _scanner.canRange(entry.key, entry.value))
          .map((entry) => entry.value.timestampMicros);

  bool get hasRejectedRange => _radioReadings.entries.any(
    (entry) =>
        !_scanner.needsCalibration(entry.key) &&
        !_scanner.canRange(entry.key, entry.value),
  );
  int get radioClockMicros => _now;

  CorridorEstimate estimateRawRssi() {
    final now = _now;
    final window = staleTimeout ?? _scanner.freshnessWindow;
    return localizer.estimate(
      {
        for (final id in _scanner.beaconIds)
          id: ?_scanner.rawReadingFor(id, now),
      },
      nowMicros: now,
      freshnessWindow: window,
    );
  }

  final _acceptedMeters = ValueNotifier<double?>(null);
  final _heldAge = ValueNotifier<Duration?>(null);
  final _tracking = ValueNotifier(
    const CorridorTrackingState(
      estimate: CorridorEstimate(
        status: CorridorEstimateStatus.noFreshEvidence,
      ),
      decision: CorridorFixDecision.evidenceHeld,
    ),
  );

  ValueListenable<double?> get acceptedMeters => _acceptedMeters;
  ValueListenable<Duration?> get heldAge => _heldAge;
  ValueListenable<CorridorTrackingState> get tracking => _tracking;
  int get requiredConfirmations => _gate.requiredConfirmations;

  // A fresh packet can be slightly ahead of the bridged clock estimate.
  int get _now => math.max(_scanner.nowMicros, _newestPacketMicros);

  void replaceEstimator(
    CorridorEstimator estimator, {
    required int afterMicros,
  }) {
    _localizer = estimator;
    _requireReadingsAfterMicros = afterMicros;
    _gate.reset();
    _pairSelection.reset();
    _evaluate();
  }

  void refreshTrackingMode() {
    _gate.reset();
    _pairSelection.reset();
    _evaluate();
  }

  void _onFiltered(FilteredRssi reading) {
    _newestPacketMicros = math.max(
      _newestPacketMicros,
      reading.timestampMicros,
    );
    // Gather an initial arrival burst without the steady-state UI cadence.
    const startupBurst = Duration(milliseconds: 80);
    final interval =
        _tracking.value.fix == null && startupBurst < updateInterval
        ? startupBurst
        : updateInterval;
    _evaluation ??= Timer(interval, _evaluate);
  }

  void _evaluate() {
    _evaluation?.cancel();
    _evaluation = null;
    _expiry?.cancel();
    _expiry = null;
    final now = _now;
    final window = staleTimeout ?? _scanner.freshnessWindow;
    final readings = <String, FilteredRssi>{};
    int? nextExpiry;
    if (_scanner.status == BleScanStatus.scanning) {
      for (final id in _scanner.beaconIds) {
        final reading = _scanner.filteredReadingFor(id, now);
        if (reading == null ||
            reading.timestampMicros <= _requireReadingsAfterMicros ||
            now - reading.timestampMicros >= window.inMicroseconds) {
          continue;
        }
        readings[id] = reading;
        final expires = reading.timestampMicros + window.inMicroseconds;
        nextExpiry = math.min(nextExpiry ?? expires, expires);
      }
    }
    if (nextExpiry != null) {
      _expiry = Timer(Duration(microseconds: nextExpiry - now), _evaluate);
    }

    final method = _scanner.positionEstimator;
    final usePair = method.usesBeaconPair;
    if (!usePair) _pairSelection.reset();
    _usedImmediateRanges = acquiringStepPriorityOrigin;
    final useLimitedDistance =
        !_usedImmediateRanges &&
        _scanner.distanceFilterMode != EstimatedDistanceMode.normal;
    final distances = <String, BeaconDistance>{
      if (usePair || useLimitedDistance)
        for (final id in readings.keys)
          if (_scanner.distanceReadingFor(
                id,
                now,
                useIncrement: !_usedImmediateRanges,
              )
              case final range?
              when range.timestampMicros > _requireReadingsAfterMicros &&
                  now - range.timestampMicros < window.inMicroseconds &&
                  (!usePair || _scanner.readingFor(id)?.isOutlier == false))
            id: range,
    };
    _distanceReadings = usePair || useLimitedDistance ? distances : null;
    _positionReadings = useLimitedDistance && !usePair
        ? {
            for (final entry in distances.entries)
              entry.key: ?_scanner.distanceAsRssi(entry.key, entry.value),
          }
        : null;
    _radioReadings = readings;
    final estimator = localizer;
    final estimate = usePair && estimator is CorridorLocalizer
        ? estimator.estimateNearestTwo(
            distances,
            nowMicros: now,
            freshnessWindow: window,
            method: method,
            selection: _scanner.simpleTracking ? null : _pairSelection,
          )
        : estimator.estimate(
            positionReadings ?? readings,
            nowMicros: now,
            freshnessWindow: window,
          );
    final state = _gate.update(
      estimate,
      nowMicros: now,
      freshnessWindow: window,
      acceptImmediately:
          _scanner.simpleTracking || _scanner.filterMode == BleFilterMode.raw,
    );
    _tracking.value = state;
    if (state.isHeld) {
      _updateHeldAge();
      if (_scanner.status != BleScanStatus.inactive) {
        _ageUpdates ??= Timer.periodic(
          const Duration(seconds: 1),
          (_) => _updateHeldAge(),
        );
      } else {
        _stopAgeUpdates();
      }
    } else {
      _stopAgeUpdates();
      _heldAge.value = null;
    }
    _acceptedMeters.value = state.fix?.positionMeters;
  }

  void _updateHeldAge() {
    final ageMicros = _now - _tracking.value.fix!.timestampMicros;
    _heldAge.value = Duration(seconds: math.max(0, ageMicros) ~/ 1000000);
  }

  void _stopAgeUpdates() {
    _ageUpdates?.cancel();
    _ageUpdates = null;
  }

  void dispose() {
    _scanner.removeListener(_evaluate);
    unawaited(_updates.cancel());
    _evaluation?.cancel();
    _expiry?.cancel();
    _stopAgeUpdates();
    _acceptedMeters.dispose();
    _heldAge.dispose();
    _tracking.dispose();
  }
}
