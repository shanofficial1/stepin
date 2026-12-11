import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../config/site_config.dart';
import '../engine/rssi/log_distance_ranging.dart';
import '../engine/rssi/rssi_filter.dart';
import '../infrastructure/ble/ble_scanner.dart';

typedef BeaconReading = ({
  int rssiDbm,
  Duration age,
  bool isFresh,
  bool isOutlier,
  double? filteredRssiDbm,
  DistanceEstimate? distance,
});

/// Owns the raw and filtered readings for one scan stream. Only scanner
/// lifecycle changes notify listeners, so packet processing stays off the UI.
final class BleScanController extends ChangeNotifier {
  BleScanController({
    required Iterable<BeaconConfig> beacons,
    required BleScanner? scanner,
    RssiFilterSettings? filterSettings,
    Stopwatch? clock,
  }) : _scanner = scanner,
       _filterSettings = filterSettings ?? RssiFilterSettings(),
       _clock = (clock ?? Stopwatch())..start() {
    _signals = {
      for (final beacon in beacons.where((beacon) => beacon.enabled))
        beacon.id: _BeaconSignal(
          RssiFilter(_filterSettings),
          LogDistanceRanging.fromCalibration(beacon.calibration),
          provisional: beacon.calibration?.provisional ?? false,
        ),
    };
    _macAddresses = {
      for (final beacon in beacons)
        if (beacon.macAddress case final String mac when beacon.enabled)
          beacon.id: mac,
    };
    beaconIds = List.unmodifiable(_signals.keys);
    if (beaconIds.isEmpty) {
      _status = BleScanStatus.noBeacons;
    } else if (scanner == null) {
      _status = BleScanStatus.unsupported;
    } else {
      _connect();
    }
  }

  late final List<String> beaconIds;
  final BleScanner? _scanner;
  final RssiFilterSettings _filterSettings;
  final Stopwatch _clock;
  late final Map<String, _BeaconSignal> _signals;
  late final Map<String, String> _macAddresses;
  final _filteredUpdates = StreamController<FilteredRssi>.broadcast(sync: true);
  StreamSubscription<BleScanEvent>? _subscription;
  BleScanStatus _status = BleScanStatus.starting;
  int? _errorCode;
  int? _activeSession;
  int _lastSession = 0;
  int _startMicros = 0;
  int _clockOffset = 0;
  void Function(BleAdvertisement, RssiSampleResult)? onDiagnosticAdvertisement;

  BleScanStatus get status => _status;
  int? get errorCode => _errorCode;
  Stream<FilteredRssi> get filteredUpdates => _filteredUpdates.stream;
  Duration get freshnessWindow => _filterSettings.freshnessWindow;
  int? get scanStartMicros => _activeSession == null ? null : _startMicros;
  double varianceFor(String id) => _signals[id]?.filter.varianceDbSquared ?? 0;
  int get nowMicros => _clock.elapsedMicroseconds + _clockOffset;

  FilteredRssi? filteredReadingFor(String id, int atMicros) {
    final signal = _signals[id];
    if (signal == null ||
        _activeSession == null ||
        signal.raw?.session != _activeSession) {
      return null;
    }
    return signal.filter.valueAt(atMicros);
  }

  bool needsCalibration(String id) {
    final beacon = _signals[id];
    return beacon != null && beacon.ranging == null;
  }

  bool hasProvisionalCalibration(String id) =>
      _signals[id]?.provisional ?? false;

  int get detectedBeaconCount {
    if (_activeSession == null) return 0;
    final now = nowMicros;
    return _signals.values.where((signal) {
      final raw = signal.raw;
      return raw != null &&
          raw.session == _activeSession &&
          now - raw.timestampMicros <
              _filterSettings.freshnessWindow.inMicroseconds;
    }).length;
  }

  BeaconReading? readingFor(String id) {
    final signal = _signals[id];
    final result = signal?.raw;
    if (signal == null || result == null) return null;
    final now = nowMicros;
    final age = Duration(
      microseconds: math.max(0, now - result.timestampMicros),
    );
    final isFresh =
        result.session == _activeSession &&
        age < _filterSettings.freshnessWindow;
    final filtered = isFresh ? filteredReadingFor(id, now) : null;
    return (
      rssiDbm: result.rssiDbm,
      age: age,
      isFresh: isFresh,
      isOutlier: isFresh && signal.lastWasOutlier,
      filteredRssiDbm: filtered?.rssiDbm,
      distance: filtered == null
          ? null
          : signal.ranging?.estimate(filtered.rssiDbm),
    );
  }

  void _connect() {
    _lastSession = 0;
    for (final signal in _signals.values) {
      signal.raw = null;
      signal.filter.reset();
    }
    _subscription = _scanner!
        .events(BleBeaconFilter(beaconIds, macAddresses: _macAddresses))
        .listen(
          _receive,
          onError: (Object error) => _setUnavailable(BleScanStatus.failed),
          onDone: () {
            _subscription = null;
            _setUnavailable(BleScanStatus.failed);
          },
        );
  }

  void _receive(BleScanEvent event) {
    switch (event) {
      case BleScanState():
        if (event.status == BleScanStatus.scanning) {
          final session = event.session;
          final start = event.startMicros;
          if (session == null ||
              session <= _lastSession ||
              start == null ||
              start < 0 ||
              start > event.clockMicros) {
            return;
          }
          _activeSession = _lastSession = session;
          _startMicros = start;
          for (final signal in _signals.values) {
            signal.filter.reset();
          }
        } else {
          _activeSession = null;
        }
        _clockOffset = event.clockMicros - _clock.elapsedMicroseconds;
        _status = event.status;
        _errorCode = event.errorCode;
        notifyListeners();
      case BleAdvertisement():
        final signal = _signals[event.beaconId];
        final previous = signal?.raw?.timestampMicros;
        if (event.session != _activeSession ||
            signal == null ||
            event.timestampMicros < _startMicros ||
            (previous != null && event.timestampMicros <= previous)) {
          return;
        }
        final result = signal.filter.add(event.rssiDbm, event.timestampMicros);
        if (result == RssiSampleResult.invalid) return;
        signal.raw = event;
        signal.lastWasOutlier = result == RssiSampleResult.outlier;
        onDiagnosticAdvertisement?.call(event, result);
        if (result == RssiSampleResult.accepted &&
            _filteredUpdates.hasListener) {
          _filteredUpdates.add(signal.filter.valueAt(event.timestampMicros)!);
        }
    }
  }

  void _setUnavailable(BleScanStatus status) {
    _activeSession = null;
    _status = status;
    _errorCode = null;
    notifyListeners();
  }

  Future<void> perform(BleScanAction action) async {
    if (action == BleScanAction.retry && _subscription == null) {
      _setUnavailable(BleScanStatus.starting);
      _connect();
      return;
    }
    await _scanner?.perform(action);
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    unawaited(_filteredUpdates.close());
    _clock.stop();
    super.dispose();
  }
}

final class _BeaconSignal {
  _BeaconSignal(this.filter, this.ranging, {required this.provisional});

  final RssiFilter filter;
  final LogDistanceRanging? ranging;
  final bool provisional;
  BleAdvertisement? raw;
  bool lastWasOutlier = false;
}
