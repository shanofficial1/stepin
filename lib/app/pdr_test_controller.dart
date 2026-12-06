import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../engine/localization/corridor_fix_gate.dart';
import '../engine/localization/corridor_localizer.dart';
import '../engine/motion/motion_processor.dart';
import '../engine/motion/step_detector.dart';
import '../engine/motion/step_motion_session.dart';
import '../engine/pdr/pdr_service.dart';
import '../infrastructure/motion/motion_source.dart';
import '../infrastructure/motion/pdr_csv_store.dart';

class PdrTestController extends ChangeNotifier {
  PdrTestController({
    required this.service,
    required Stream<MotionEvent> Function() motionEvents,
    required this.tracking,
    required this.store,
    this.isRadioOutlier,
  }) : _events = motionEvents {
    unawaited(_loadTrials());
  }

  final PdrService? service;
  final ValueListenable<CorridorTrackingState>? tracking;
  final PdrCsvStore store;
  final Stream<MotionEvent> Function() _events;
  final bool Function(String)? isRadioOutlier;
  final readings = ValueNotifier<int>(0);

  static const _durationNanos = 120000000000;
  static const _maxRows = 1600;
  static const _tiltAgeNanos = 350000000;
  final _clock = Stopwatch()..start();
  Timer? _refresh;
  StreamSubscription<MotionEvent>? _subscription;
  StepMotionSession? _motion;
  int? _nativeSession;
  int _sessionStart = 0;
  int _operation = 0;
  int _readRevision = 0;
  int _motionClock = 0;
  int _arrivalMicros = 0;
  int _finishedAt = 0;
  DateTime? _startedAt;
  var _rows = <List<Object?>>[];
  PdrCsvTrial? _unsaved;
  List<SavedPdrTrial> _saved = [];
  bool _disposed = false;
  bool running = false;
  bool saving = false;
  bool listFailed = false;
  String? status;
  double? _bleMeters;
  String _bleState = 'Waiting for BLE';
  int? _bleOldest;
  int? _bleNewest;
  int? _bleContributors;
  double? _bleMaxResidual;
  int? _lastLoggedBleTimestamp;
  String? _lastLoggedBleState;

  bool get saveFailed => _unsaved != null && !saving;
  List<SavedPdrTrial> get saved => _saved;
  double? get bleMeters => _bleMeters;
  String get bleState {
    final newest = _bleNewest;
    if (newest != null &&
        timeNanos - newest > service!.settings.fixFreshnessNanos) {
      return 'BLE estimate stale';
    }
    return _bleState;
  }

  int get _now =>
      _motionClock + (_clock.elapsedMicroseconds - _arrivalMicros) * 1000;
  int get timeNanos => running ? _now : _finishedAt;
  double? get phoneTiltRadians =>
      _motion?.phoneTiltRadiansAt(timeNanos, maxAgeNanos: _tiltAgeNanos);

  void start() {
    if (service == null || running || saving || saveFailed) return;
    _clear();
    running = true;
    status = 'Starting sensors…';
    final operation = ++_operation;
    _subscription = _events().listen(
      (event) {
        if (_operation == operation) _receive(event);
      },
      onError: (Object error) => _streamEnded(operation),
      onDone: () => _streamEnded(operation),
    );
    _notify();
  }

  void stop() => _finish('stop', 'PDR test stopped', _now);

  void reset() {
    if (running || saving || saveFailed) return;
    _clear();
    status = null;
    _notify();
  }

  void retrySave() {
    if (saveFailed) unawaited(_save(_unsaved!));
  }

  void _clear() {
    service?.reset();
    _motion = null;
    _bleMeters = null;
    _bleState = 'Waiting for BLE';
    _bleOldest = _bleNewest = _lastLoggedBleTimestamp = null;
    _bleContributors = null;
    _bleMaxResidual = null;
    _lastLoggedBleState = null;
    _sessionStart = _motionClock = _finishedAt = 0;
    _arrivalMicros = _clock.elapsedMicroseconds;
  }

  void _receive(MotionEvent event) {
    switch (event) {
      case MotionState():
        if (event.session == null ||
            (_nativeSession != null && _nativeSession != event.session)) {
          _finish('pause', 'Collection paused', event.clockNanos);
          return;
        }
        if (_nativeSession != null) return;
        final source = event.accelerationSource;
        if (source == null) {
          _finish(
            'sensor_unavailable',
            'Acceleration sensor unavailable',
            event.clockNanos,
          );
          return;
        }
        _nativeSession = event.session;
        _sessionStart = event.startNanos ?? event.clockNanos;
        _anchor(event.clockNanos);
        _startedAt = DateTime.now();
        service!.start(_sessionStart, synchronizeWithMotion: true);
        _motion = StepMotionSession(accelerationSensor: source);
        status = switch (event) {
          _ when !event.isStreaming(MotionSensor.rotationVector) =>
            'Rotation vector unavailable · Waiting for aligned acceleration',
          _ when !event.isStreaming(MotionSensor.gyroscope) =>
            'Recording · Gyroscope unavailable',
          _ => 'Recording',
        };
        _record('start', event.clockNanos);
        tracking?.addListener(_readBle);
        _readBle();
        _refresh = Timer.periodic(const Duration(milliseconds: 100), (_) {
          if (_now - _sessionStart >= _durationNanos) {
            _finish('limit', 'Recording limit reached', _now);
          } else {
            readings.value++;
          }
        });
        _notify();
      case MotionBatch():
        final motion = _motion;
        if (_nativeSession != event.session || motion == null) return;
        _anchor(event.clockNanos);
        for (final sample in event.inTimestampOrder()) {
          if (sample.timestampNanos < _sessionStart ||
              sample.timestampNanos > event.clockNanos) {
            continue;
          }
          final step = motion.add(sample);
          if (step != null && service!.addStep(step)) {
            _record('step', step.decisionNanos, step: step);
            if (_rows.length >= _maxRows) {
              _finish('limit', 'Recording limit reached', event.clockNanos);
              break;
            }
          }
        }
        final resolvedThrough = motion.detector.resolvedThroughNanos;
        if (running &&
            resolvedThrough != null &&
            service!.confirmMotionThrough(resolvedThrough)) {
          _record('resolved_steps', event.clockNanos);
          if (_rows.length >= _maxRows) {
            _finish('limit', 'Recording limit reached', event.clockNanos);
          }
        }
    }
  }

  void _anchor(int nanos) {
    _motionClock = nanos;
    _arrivalMicros = _clock.elapsedMicroseconds;
  }

  void _readBle() {
    final state = tracking?.value;
    final pdr = service;
    if (_nativeSession == null || state == null || pdr == null) return;
    final estimate = state.estimate;
    _bleMeters = estimate.positionMeters;
    _bleOldest = _bleNewest = null;
    for (final timestamp in estimate.contributors.values) {
      final nanos = timestamp * 1000;
      _bleOldest = math.min(_bleOldest ?? nanos, nanos);
      _bleNewest = math.max(_bleNewest ?? nanos, nanos);
    }
    final oldest = _bleOldest;
    final newest = _bleNewest;
    final metres = _bleMeters;
    final residual = estimate.maxResidualInNoiseUnits;
    _bleContributors = estimate.contributors.length;
    _bleMaxResidual = residual;
    final now = math.max(_now, newest ?? 0);
    if (state.decision != CorridorFixDecision.accepted ||
        estimate.status != CorridorEstimateStatus.reliable ||
        metres == null ||
        oldest == null ||
        newest == null ||
        residual == null) {
      _bleState = switch (estimate.status) {
        CorridorEstimateStatus.noFreshEvidence => 'Waiting for BLE',
        CorridorEstimateStatus.ambiguous => 'Ambiguous BLE estimate',
        _ => 'BLE fix held or unreliable',
      };
      // On initial acquisition the Phase 4 estimator may briefly have only
      // one contributor. There is no PDR history to invalidate yet.
      if (pdr.latestBle != null || pdr.positionMeters != null) {
        pdr.markBleUnreliable();
      }
    } else if (estimate.contributors.length <
            pdr.settings.minimumBleContributors ||
        residual > pdr.settings.maximumRadioResidualSigma ||
        estimate.contributors.keys.any(
          (id) => isRadioOutlier?.call(id) == true,
        )) {
      _bleState = 'Insufficient clean BLE evidence';
      pdr.markBleUnreliable();
    } else if (oldest < _sessionStart) {
      _bleState = 'Waiting for a new BLE round';
    } else if (newest - oldest > pdr.settings.maximumRoundSpanNanos ||
        now - newest > pdr.settings.fixFreshnessNanos) {
      _bleState = 'BLE samples too old or spread out';
      pdr.markBleUnreliable();
    } else {
      final accepted = pdr.addBle((
        positionMeters: metres,
        oldestNanos: oldest,
        newestNanos: newest,
        contributors: estimate.contributors.length,
        residualSigma: residual,
      ), nowNanos: now);
      _bleState = accepted
          ? 'Independent BLE round'
          : 'BLE rounds share observations';
    }

    if (_lastLoggedBleTimestamp != newest || _lastLoggedBleState != _bleState) {
      _lastLoggedBleTimestamp = newest;
      _lastLoggedBleState = _bleState;
      _record('ble', now);
      if (_rows.length >= _maxRows) {
        _finish('limit', 'Recording limit reached', now);
      }
    }
  }

  void _record(String event, int time, {StepDecision? step}) {
    final pdr = service!;
    final decision = pdr.directionAt(time);
    final point = pdr.sitePoint;
    _rows.add([
      1,
      event,
      time,
      pdr.path.id,
      pdr.acceptedSteps,
      step?.timestampNanos,
      step?.amplitude,
      step?.durationNanos,
      step?.confidence,
      step?.horizontalRms,
      step?.gyroscopeEnergy,
      pdr.latestLengthMeters,
      pdr.averageLengthMeters,
      pdr.totalWalkingMeters,
      pdr.coefficient,
      decision.direction.name,
      decision.confidence,
      decision.reason.name,
      _motion?.phoneTiltRadiansAt(time, maxAgeNanos: _tiltAgeNanos),
      _bleMeters,
      bleState,
      _bleOldest,
      _bleNewest,
      _bleContributors,
      _bleMaxResidual,
      pdr.positionMeters,
      point?.x,
      point?.y,
      pdr.uncertaintyAt(time),
    ]);
  }

  void _streamEnded(int operation) {
    if (operation == _operation) {
      _finish('disconnected', 'Sensor stream disconnected', _now);
    }
  }

  void _finish(String event, String message, int time) {
    if (!running) return;
    _operation++;
    running = false;
    status = message;
    _finishedAt = math.max(_motionClock, time);
    _refresh?.cancel();
    _refresh = null;
    tracking?.removeListener(_readBle);
    _nativeSession = null;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) unawaited(_cancel(subscription));
    service?.pause();
    final startedAt = _startedAt;
    _startedAt = null;
    if (startedAt != null) {
      _record(event, _finishedAt);
      final completed = PdrCsvTrial(startedAt, _rows);
      _rows = [];
      unawaited(_save(completed));
    } else {
      _notify();
    }
  }

  Future<void> _cancel(StreamSubscription<MotionEvent> subscription) async {
    try {
      await subscription.cancel();
    } catch (_) {
      // The operation identity has already retired these callbacks.
    }
  }

  Future<void> _save(PdrCsvTrial trial) async {
    saving = true;
    _unsaved = trial;
    _notify();
    try {
      await store.save(trial);
      _unsaved = null;
      if (!_disposed) await _loadTrials(notify: false);
    } catch (_) {
      // Keep the bounded trial available for Retry save.
    } finally {
      saving = false;
      _notify();
    }
  }

  Future<void> _loadTrials({bool notify = true}) async {
    final revision = ++_readRevision;
    try {
      final saved = await store.list();
      if (_disposed || revision != _readRevision) return;
      _saved = saved;
      listFailed = false;
    } catch (_) {
      if (_disposed || revision != _readRevision) return;
      listFailed = true;
    }
    if (notify) _notify();
  }

  void _notify() {
    if (_disposed) return;
    readings.value++;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _finish('close', 'PDR Test closed', _now);
    readings.dispose();
    super.dispose();
  }
}
