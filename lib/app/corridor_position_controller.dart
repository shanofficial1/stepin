import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../engine/localization/corridor_fix_gate.dart';
import '../engine/localization/corridor_localizer.dart';
import '../engine/rssi/rssi_filter.dart';
import '../infrastructure/ble/ble_scanner.dart';
import 'ble_scan_controller.dart';

/// Coalesces filtered samples and publishes positions without notifying the map
/// about packet traffic. A one-shot timer expires evidence during radio silence.
final class CorridorPositionController {
  CorridorPositionController(
    this._scanner, {
    required this.localizer,
    CorridorFixGate? gate,
  }) : _gate = gate ?? CorridorFixGate() {
    _scanner.addListener(_evaluate);
    _updates = _scanner.filteredUpdates.listen(_onFiltered);
    _evaluate();
  }

  static const _updateInterval = Duration(milliseconds: 100);
  final BleScanController _scanner;
  final CorridorEstimator localizer;
  final CorridorFixGate _gate;
  late final StreamSubscription<FilteredRssi> _updates;
  Timer? _evaluation;
  Timer? _expiry;
  Timer? _ageUpdates;
  int _newestPacketMicros = 0;
  Map<String, FilteredRssi> _radioReadings = const {};
  Map<String, FilteredRssi> get radioReadings => _radioReadings;
  int get radioClockMicros => _now;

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

  void _onFiltered(FilteredRssi reading) {
    _newestPacketMicros = math.max(
      _newestPacketMicros,
      reading.timestampMicros,
    );
    _evaluation ??= Timer(_updateInterval, _evaluate);
  }

  void _evaluate() {
    _evaluation?.cancel();
    _evaluation = null;
    _expiry?.cancel();
    _expiry = null;
    final now = _now;
    final window = _scanner.freshnessWindow;
    final readings = <String, FilteredRssi>{};
    int? nextExpiry;
    if (_scanner.status == BleScanStatus.scanning) {
      for (final id in _scanner.beaconIds) {
        final reading = _scanner.filteredReadingFor(id, now);
        if (reading == null) continue;
        readings[id] = reading;
        final expires = reading.timestampMicros + window.inMicroseconds;
        nextExpiry = math.min(nextExpiry ?? expires, expires);
      }
    }
    if (nextExpiry != null) {
      _expiry = Timer(Duration(microseconds: nextExpiry - now), _evaluate);
    }

    _radioReadings = readings;
    final state = _gate.update(
      localizer.estimate(readings, nowMicros: now, freshnessWindow: window),
      nowMicros: now,
      freshnessWindow: window,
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
