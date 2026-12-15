import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../config/distance_calibration.dart';
import '../config/positioning_options.dart';
import '../config/site_config.dart';
import '../engine/rssi/estimated_distance_filter.dart';
import '../engine/rssi/log_distance_ranging.dart';
import '../engine/rssi/increment_rssi_filter.dart';
import '../engine/rssi/rssi_filter.dart';
import '../infrastructure/ble/ble_scanner.dart';

typedef BeaconReading = ({
  int rssiDbm,
  int timestampMicros,
  Duration age,
  bool isFresh,
  bool isOutlier,
  double? filteredRssiDbm,
  double? incrementDb,
  DistanceEstimate? rawDistance,
  DistanceEstimate? convertedDistance,
  DistanceEstimate? distance,
  double? distanceChangeMetres,
  String? rangeRejection,
});

/// Owns the raw and filtered readings for one scan stream. Only scanner
/// lifecycle changes notify listeners, so packet processing stays off the UI.
final class BleScanController extends ChangeNotifier {
  BleScanController({
    required Iterable<BeaconConfig> beacons,
    required BleScanner? scanner,
    RssiFilterSettings? filterSettings,
    this._options = const PositioningOptions(),
    this._staleTimeout,
    Stopwatch? clock,
    this._calibrationMode,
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
    _resetFilters();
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
  final Duration? _staleTimeout;
  PositioningOptions _options;
  Timer? _incrementTimer;
  final Stopwatch _clock;
  late final Map<String, _BeaconSignal> _signals;
  late final Map<String, String> _macAddresses;
  DistanceCalibrationMode? _calibrationMode;
  DistanceCalibrationMode? get calibrationMode => _calibrationMode;
  final _filteredUpdates = StreamController<FilteredRssi>.broadcast(sync: true);
  final _rawUpdates = StreamController<BleAdvertisement>.broadcast(sync: true);
  StreamSubscription<BleScanEvent>? _subscription;
  BleScanStatus _status = BleScanStatus.starting;
  int? _errorCode;
  int? _activeSession;
  int _lastSession = 0;
  int _startMicros = 0;
  int _clockOffset = 0;
  void Function(BleAdvertisement, RssiSampleResult)? onDiagnosticAdvertisement;
  void Function(BleAdvertisement, RssiSampleResult)? onMonitorAdvertisement;

  BleScanStatus get status => _status;
  BleFilterMode get filterMode => _options.filter;
  bool get simpleTracking => _options.simpleTwoBeaconTracking;
  EstimatedDistanceMode get distanceFilterMode =>
      simpleTracking ? EstimatedDistanceMode.normal : _options.distanceFilter;
  PositionEstimationMode get positionEstimator =>
      simpleTracking ? PositionEstimationMode.nearestTwo : _options.estimator;
  int? get errorCode => _errorCode;
  Stream<FilteredRssi> get filteredUpdates => _filteredUpdates.stream;
  Stream<BleAdvertisement> get rawUpdates => _rawUpdates.stream;
  Duration get freshnessWindow => _filterSettings.freshnessWindow;
  int? get scanStartMicros => _activeSession == null ? null : _startMicros;
  double varianceFor(String id) => _signals[id]?.filter.varianceDbSquared ?? 0;
  List<int> historyFor(String id) => _signals[id]?.filter.history ?? const [];

  void applyFilterOptions(PositioningOptions options) {
    final intervalChanged =
        options.incrementInterval != _options.incrementInterval;
    final resetRssi =
        options.filter != _options.filter ||
        (options.filter.incrementDb != null && intervalChanged);
    final resetDistance =
        options.simpleTwoBeaconTracking != simpleTracking ||
        options.distanceFilter != _options.distanceFilter ||
        (options.distanceFilter.incrementMetres != null && intervalChanged);
    _options = options;
    if (resetRssi) {
      _resetFilters();
      _configureIncrementTimer();
    } else if (resetDistance) {
      _resetDistanceFilters(seed: true);
      if (filterMode.incrementDb == null) _configureIncrementTimer();
    }
  }

  void _resetFilters() {
    final limit = filterMode.incrementDb;
    for (final signal in _signals.values) {
      signal.filter.reset();
      signal.lastValid = null;
      signal.lastWasOutlier = false;
      signal.incrementDb = null;
      signal.increment = limit == null
          ? null
          : IncrementRssiFilter(
              limitDb: limit,
              interval: _options.incrementInterval,
              freshness: _staleTimeout ?? freshnessWindow,
            );
    }
    _resetDistanceFilters();
  }

  void _resetDistanceFilters({bool seed = false}) {
    final limit = distanceFilterMode.incrementMetres;
    final freshness = _staleTimeout ?? freshnessWindow;
    final now = nowMicros;
    for (final entry in _signals.entries) {
      final signal = entry.value;
      signal.distanceFilter = limit == null
          ? null
          : EstimatedDistanceFilter(
              limitMetres: limit,
              interval: _options.incrementInterval,
              freshness: freshness,
            );
      if (filteredReadingFor(entry.key, now) case final reading?
          when seed && limit != null) {
        if (now - reading.timestampMicros < freshness.inMicroseconds) {
          _offerDistance(signal, reading);
        }
      }
    }
  }

  BeaconDistance? _convert(_BeaconSignal signal, FilteredRssi reading) {
    final estimate = signal.ranging?.estimate(reading.rssiDbm);
    return estimate == null
        ? null
        : (estimate: estimate, timestampMicros: reading.timestampMicros);
  }

  void _offerDistance(_BeaconSignal signal, FilteredRssi reading) {
    final filter = signal.distanceFilter;
    if (filter == null) return;
    final range = _convert(signal, reading);
    if (range == null ||
        !signal.ranging!.isUsableDistance(range.estimate.metres)) {
      filter.reset();
    } else {
      filter.offer(range);
    }
  }

  BeaconDistance? distanceReadingFor(
    String id,
    int now, {
    bool useIncrement = true,
  }) {
    final signal = _signals[id];
    final rssi = filteredReadingFor(id, now);
    if (signal == null ||
        rssi == null ||
        signal.ranging?.isUsableRssi(rssi.rssiDbm) != true) {
      return null;
    }
    final range = !useIncrement || signal.distanceFilter == null
        ? _convert(signal, rssi)
        : signal.distanceFilter!.valueAt(now);
    if (range == null ||
        range.estimate.outsideCalibrationRange ||
        signal.distanceFilter == null) {
      return range;
    }
    final metres = range.estimate.metres;
    final model = signal.ranging!;
    return metres < model.minimumModelDistance ||
            metres > model.maximumModelDistance
        ? (
            estimate: (metres: metres, outsideCalibrationRange: true),
            timestampMicros: range.timestampMicros,
          )
        : range;
  }

  void seedDistanceFilters() {
    if (distanceFilterMode.incrementMetres != null) {
      _resetDistanceFilters(seed: true);
    }
  }

  FilteredRssi? distanceAsRssi(String id, BeaconDistance reading) {
    final rssi = _signals[id]?.ranging?.equivalentRssiDbm(
      reading.estimate.metres,
    );
    return rssi == null
        ? null
        : (rssiDbm: rssi, timestampMicros: reading.timestampMicros);
  }

  void _configureIncrementTimer() {
    _incrementTimer?.cancel();
    _incrementTimer = null;
    if (_activeSession == null ||
        (filterMode.incrementDb == null &&
            distanceFilterMode.incrementMetres == null)) {
      return;
    }
    _incrementTimer = Timer.periodic(_options.incrementInterval, (_) {
      final now = nowMicros;
      for (final entry in _signals.entries) {
        final signal = entry.value;
        final reading = signal.increment?.tick(now);
        if (reading != null) {
          signal.incrementDb = signal.increment?.lastIncrement;
          _offerDistance(signal, reading);
        }
        final advanced = signal.distanceFilter?.tick(now) ?? false;
        if (reading != null || advanced) {
          // An estimate changed, but its time is still the actual radio time.
          if (reading ?? filteredReadingFor(entry.key, now)
              case final update?) {
            _filteredUpdates.add(update);
          }
        }
      }
    });
  }

  FilteredRssi? rawReadingFor(String id, int now) {
    final raw = _signals[id]?.raw;
    if (raw == null ||
        raw.session != _activeSession ||
        now - raw.timestampMicros >= freshnessWindow.inMicroseconds) {
      return null;
    }
    return (
      rssiDbm: raw.rssiDbm.toDouble(),
      timestampMicros: raw.timestampMicros,
    );
  }

  BleAdvertisement? validAdvertisementFor(String id) {
    final packet = _signals[id]?.lastValid;
    return packet != null && packet.session == _activeSession ? packet : null;
  }

  bool confirmedMovement = false;
  int get nowMicros => _clock.elapsedMicroseconds + _clockOffset;

  FilteredRssi? filteredReadingFor(String id, int atMicros) {
    final signal = _signals[id];
    if (signal == null ||
        _activeSession == null ||
        signal.raw?.session != _activeSession) {
      return null;
    }
    return switch (filterMode) {
      BleFilterMode.adaptive => signal.filter.valueAt(atMicros),
      BleFilterMode.raw =>
        signal.lastValid == null ? null : rawReadingFor(id, atMicros),
      _ => signal.increment?.valueAt(atMicros),
    };
  }

  bool needsCalibration(String id) {
    final beacon = _signals[id];
    return beacon != null && beacon.ranging == null;
  }

  LogDistanceCalibration? calibrationFor(String id) =>
      _signals[id]?.ranging?.calibration;

  bool canRange(String id, FilteredRssi reading) =>
      _signals[id]?.ranging?.isUsableRssi(reading.rssiDbm) ?? false;

  bool hasProvisionalCalibration(String id) =>
      _signals[id]?.provisional ?? false;

  /// RSSI filters use only radio packets, so their histories survive a model change.
  void applyCalibration(
    DistanceCalibrationMode mode,
    Iterable<BeaconConfig> beacons,
  ) {
    _calibrationMode = mode;
    for (final beacon in beacons) {
      final signal = _signals[beacon.id];
      if (signal == null) continue;
      signal.ranging = LogDistanceRanging.fromCalibration(beacon.calibration);
      signal.provisional = beacon.calibration?.provisional ?? false;
    }
    _resetDistanceFilters(seed: true);
  }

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
    final converted = filtered == null
        ? null
        : _convert(signal, filtered)?.estimate;
    final model = signal.ranging;
    final rangeRejection = switch ((model, filtered, converted)) {
      (null, _, _) => 'No usable calibration',
      (_, null, _) => 'No fresh filtered RSSI',
      (_, _, null) => 'Invalid calculated range',
      (final model?, _, final converted?)
          when !model.isUsableDistance(converted.metres) =>
        'Range exceeds the ${model.maximumUsableDistance.toStringAsFixed(1)} m positioning limit',
      _ => null,
    };
    return (
      rssiDbm: result.rssiDbm,
      timestampMicros: result.timestampMicros,
      age: age,
      isFresh: isFresh,
      isOutlier: isFresh && signal.lastWasOutlier,
      filteredRssiDbm: filtered?.rssiDbm,
      incrementDb: filtered == null ? null : signal.incrementDb,
      rawDistance: isFresh
          ? signal.ranging?.estimate(result.rssiDbm.toDouble())
          : null,
      convertedDistance: converted,
      distance: rangeRejection != null || filtered == null
          ? null
          : signal.distanceFilter == null
          ? converted
          : distanceReadingFor(id, now)?.estimate,
      distanceChangeMetres:
          rangeRejection != null || signal.distanceFilter?.valueAt(now) == null
          ? null
          : signal.distanceFilter?.lastChangeMetres,
      rangeRejection: rangeRejection,
    );
  }

  void _connect() {
    _lastSession = 0;
    _resetFilters();
    for (final signal in _signals.values) {
      signal.raw = null;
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
          _resetFilters();
        } else {
          _activeSession = null;
        }
        _clockOffset = event.clockMicros - _clock.elapsedMicroseconds;
        _status = event.status;
        _errorCode = event.errorCode;
        _configureIncrementTimer();
        notifyListeners();
      case BleAdvertisement():
        final signal = _signals[event.beaconId];
        final previous = signal?.raw?.timestampMicros;
        if (event.session != _activeSession ||
            signal == null ||
            event.timestampMicros < _startMicros ||
            event.rssiDbm < -127 ||
            event.rssiDbm > 126 ||
            (previous != null && event.timestampMicros <= previous)) {
          return;
        }
        final before = filteredReadingFor(
          event.beaconId,
          event.timestampMicros,
        );
        final result = filterMode == BleFilterMode.adaptive
            ? signal.filter.add(
                event.rssiDbm,
                event.timestampMicros,
                moving: confirmedMovement,
              )
            : RssiSampleResult.accepted;
        if (result == RssiSampleResult.invalid) return;
        signal.raw = event;
        signal.lastWasOutlier = result == RssiSampleResult.outlier;
        if (result == RssiSampleResult.accepted) signal.lastValid = event;
        final reading = signal.increment != null
            ? signal.increment!.offer(event.rssiDbm, event.timestampMicros)
            : result == RssiSampleResult.accepted
            ? filteredReadingFor(event.beaconId, event.timestampMicros)
            : null;
        if (reading != null) {
          _offerDistance(signal, reading);
          signal.incrementDb = before == null || signal.increment != null
              ? null
              : reading.rssiDbm - before.rssiDbm;
        }
        if (_rawUpdates.hasListener) _rawUpdates.add(event);
        onDiagnosticAdvertisement?.call(event, result);
        onMonitorAdvertisement?.call(event, result);
        if (reading != null && _filteredUpdates.hasListener) {
          _filteredUpdates.add(reading);
        }
    }
  }

  void _setUnavailable(BleScanStatus status) {
    _activeSession = null;
    _status = status;
    _errorCode = null;
    _configureIncrementTimer();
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
    _incrementTimer?.cancel();
    unawaited(_subscription?.cancel());
    unawaited(_filteredUpdates.close());
    unawaited(_rawUpdates.close());
    _clock.stop();
    super.dispose();
  }
}

final class _BeaconSignal {
  _BeaconSignal(this.filter, this.ranging, {required this.provisional});

  final RssiFilter filter;
  IncrementRssiFilter? increment;
  EstimatedDistanceFilter? distanceFilter;
  double? incrementDb;
  LogDistanceRanging? ranging;
  bool provisional;
  BleAdvertisement? raw;
  BleAdvertisement? lastValid;
  bool lastWasOutlier = false;
}
