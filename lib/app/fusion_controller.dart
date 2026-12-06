import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../domain/path_segment.dart';
import '../engine/fusion/ble_reliability.dart';
import '../engine/fusion/sensor_fusion_service.dart';
import '../engine/localization/corridor_localizer.dart';
import '../engine/motion/motion_processor.dart';
import '../engine/motion/step_detector.dart';
import '../engine/motion/step_motion_session.dart';
import '../engine/pdr/movement_direction_estimator.dart';
import '../engine/pdr/pdr_service.dart';
import '../infrastructure/ble/ble_scanner.dart';
import '../infrastructure/motion/motion_source.dart';
import 'ble_scan_controller.dart';
import 'corridor_position_controller.dart';

/// Shares the scan, raw localization and Android IMU subscription with the
/// diagnostic pages. Only accepted display states reach the map notifiers.
final class FusionController {
  FusionController({
    required PathSegment path,
    required this.radio,
    required this.scanner,
    required this.reliability,
    Stream<MotionEvent>? motionEvents,
  }) : service = SensorFusionService(path),
       pdr = PdrService(path) {
    radio.tracking.addListener(_onRadio);
    _motionSubscription = motionEvents?.listen(
      _onMotion,
      onError: (Object _) {
        _motion = null;
        _imuPaused = false;
        _flushRadio();
      },
    );
    _onRadio();
  }

  final CorridorPositionController radio;
  final BleScanController scanner;
  final BleReliabilityEstimator reliability;
  final SensorFusionService service;
  final PdrService pdr;
  final displayedMetres = ValueNotifier<double?>(null);
  final heldAge = ValueNotifier<Duration?>(null);
  final debugUpdates = ValueNotifier<int>(0);
  final _clock = Stopwatch()..start();
  final _timing = Stopwatch();
  StreamSubscription<MotionEvent>? _motionSubscription;
  Timer? _ticker;
  StepMotionSession? _motion;
  MotionState? _latestMotionState;
  int? _motionSession;
  int? _epoch;
  bool _imuPaused = false;
  bool _scanWasInactive = false;
  int _lastInactiveNanos = -1;
  bool _gyroAvailable = false;
  int _clockNanos = 0;
  int _anchorMicros = 0;
  int? _lastRadioTime;
  int? _lastRadioCount;
  FusionBleMeasurement? _pendingRadio;
  FusionRadio? quality;
  int processingMicros = 0;

  bool get active => _epoch != null;
  int? get epochNanos => _epoch;
  int get nowNanos =>
      _clockNanos + (_clock.elapsedMicroseconds - _anchorMicros) * 1000;
  double? get rawBleMetres => radio.tracking.value.estimate.positionMeters;
  FusionMotion get motion => active
      ? service.motionAt(nowNanos, sensorMotion: _sensorMotion(nowNanos))
      : FusionMotion.unknown;

  void _anchor(int time) {
    if (time < _clockNanos) return;
    _clockNanos = time;
    _anchorMicros = _clock.elapsedMicroseconds;
  }

  void _start(int epoch) {
    if (_epoch != null) return;
    _epoch = epoch;
    _lastRadioTime = _lastRadioCount = null;
    _pendingRadio = null;
    service.start(epoch);
    pdr.start(epoch, synchronizeWithMotion: true);
    reliability.reset();
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
      _flushRadio();
      service.tick(nowNanos);
      _publish();
      debugUpdates.value++;
    });
    _publish();
  }

  void _pause() {
    if (_epoch == null) return;
    _epoch = null;
    _ticker?.cancel();
    _ticker = null;
    _pendingRadio = null;
    _motion = null;
    _motionSession = null;
    quality = null;
    service.markRadioUnavailable();
    service.pause();
    pdr.pause();
    _publish();
    debugUpdates.value++;
  }

  void _onRadio() {
    final status = scanner.status;
    if (status == BleScanStatus.inactive && !_scanWasInactive) {
      _lastInactiveNanos = math.max(_lastInactiveNanos, radio.radioClockMicros * 1000);
    }
    _scanWasInactive = status == BleScanStatus.inactive;
    if (status == BleScanStatus.inactive || _imuPaused) {
      _pause();
      return;
    }
    if (status != BleScanStatus.scanning) {
      final native = _latestMotionState;
      if (_epoch == null && native?.session != null && native!.clockNanos >= _lastInactiveNanos) {
        _start(native.startNanos ?? native.clockNanos);
        _configureMotion(native);
      }
      quality = null;
      _pendingRadio = null;
      service.markRadioUnavailable();
      pdr.markBleUnreliable();
      return;
    }
    final clockMicros = radio.radioClockMicros;
    _anchor(clockMicros * 1000);
    _start((scanner.scanStartMicros ?? clockMicros) * 1000);
    final native = _latestMotionState;
    if (_motionSession == null && native?.session != null && native!.clockNanos >= _lastInactiveNanos) {
      _configureMotion(native);
    }
    final readings = radio.radioReadings;
    if (readings.isEmpty) {
      quality = null;
      _pendingRadio = null;
      service.markRadioUnavailable();
      pdr.markBleUnreliable();
      return;
    }
    var latest = 0;
    for (final reading in readings.values) {
      latest = math.max(latest, reading.timestampMicros);
    }
    if (_lastRadioCount == readings.length &&
        _lastRadioTime != null &&
        latest - _lastRadioTime! < 150000) {
      return;
    }
    _lastRadioTime = latest;
    _lastRadioCount = readings.length;

    _timing
      ..reset()
      ..start();
    final raw = radio.tracking.value.estimate;
    final evaluated = quality = reliability.evaluate(
      readings,
      raw,
      nowMicros: clockMicros,
      predictedMetres: service.positionMetres,
      varianceFor: scanner.varianceFor,
      isOutlier: (id) => scanner.readingFor(id)?.isOutlier ?? false,
    );
    _readPdrReference(raw, clockMicros * 1000);
    final fix = evaluated.measurement;
    if (fix == null) {
      _pendingRadio = null;
      service.markRadioUnavailable();
    } else if (_pendingRadio == null ||
        fix.newestNanos >= _pendingRadio!.newestNanos) {
      _pendingRadio = fix;
      _flushRadio();
    }
    _timing.stop();
    processingMicros = _timing.elapsedMicroseconds;
  }

  void _readPdrReference(CorridorEstimate raw, int time) {
    final position = raw.positionMeters;
    final residual = raw.maxResidualInNoiseUnits;
    if (raw.status != CorridorEstimateStatus.reliable ||
        position == null ||
        residual == null ||
        raw.contributors.length < pdr.settings.minimumBleContributors ||
        raw.contributors.keys.any(
          (id) => scanner.readingFor(id)?.isOutlier == true,
        )) {
      pdr.markBleUnreliable();
      return;
    }
    var oldest = time;
    var newest = 0;
    for (final stamp in raw.contributors.values) {
      oldest = math.min(oldest, stamp * 1000);
      newest = math.max(newest, stamp * 1000);
    }
    pdr.addBle((
      positionMeters: position,
      oldestNanos: oldest,
      newestNanos: newest,
      contributors: raw.contributors.length,
      residualSigma: residual,
    ), nowNanos: time);
  }

  void _flushRadio() {
    final fix = _pendingRadio;
    if (fix == null || !active) return;
    final time = math.max(_clockNanos, fix.newestNanos);
    if (nowNanos - fix.oldestNanos > service.settings.radioFreshnessNanos) {
      _pendingRadio = null;
      return;
    }
    final detector = _motion?.detector;
    final resolved = detector?.resolvedThroughNanos;
    if (service.posteriorVariance != null &&
        detector != null &&
        detector.stateAt(time) != StepMotionState.unavailable &&
        (resolved == null || resolved < fix.newestNanos)) {
      return;
    }
    _pendingRadio = null;
    service.observe(
      fix,
      nowNanos: time,
      motion: _sensorMotion(fix.newestNanos),
    );
    _publish();
  }

  FusionMotion _sensorMotion(int time) =>
      switch (_motion?.detector.stateAt(time)) {
        StepMotionState.stationary => FusionMotion.stationary,
        _ => FusionMotion.unknown,
      };

  void _onMotion(MotionEvent event) {
    _anchor(event.clockNanos);
    switch (event) {
      case MotionState():
        _latestMotionState = event;
        final generation = event.session;
        if (generation == null) {
          _imuPaused = true;
          _lastInactiveNanos = math.max(_lastInactiveNanos, event.clockNanos);
          _pause();
          return;
        }
        _imuPaused = false;
        if (scanner.status == BleScanStatus.inactive) return;
        if (_motionSession != null && _motionSession != generation) _pause();
        _start(event.startNanos ?? event.clockNanos);
        _configureMotion(event);
      case MotionBatch():
        if (_imuPaused ||
            scanner.status == BleScanStatus.inactive ||
            event.session != _motionSession) {
          return;
        }
        final session = _motion;
        if (session == null) return;
        for (final sample in event.inTimestampOrder()) {
          final step = session.add(sample);
          if (step != null && step.outcome == StepOutcome.accepted) {
            _predict(step);
          }
        }
        if (session.detector.resolvedThroughNanos case final stamp?) {
          pdr.confirmMotionThrough(stamp);
        }
        _flushRadio();
    }
  }

  void _configureMotion(MotionState state) {
    _motionSession = state.session;
    final source = state.accelerationSource;
    _gyroAvailable = state.isStreaming(MotionSensor.gyroscope);
    _motion = source != null && state.isStreaming(MotionSensor.rotationVector)
        ? StepMotionSession(accelerationSensor: source)
        : null;
  }

  void _predict(StepDecision event) {
    _timing
      ..reset()
      ..start();
    final before = event.decisionNanos - event.durationNanos;
    final context = pdr.directionAt(before);
    final evidence = pdr.directionEvidenceNanos;
    final previous = service.directionPriorAt(before);
    final accepted = pdr.addStep(event);
    if (pdr.latestLengthMeters case final length? when accepted) {
      final pdrSign = switch (context.direction) {
        MovementDirection.towardStart => -1,
        MovementDirection.towardEnd => 1,
        MovementDirection.noAlongCorridorMovement => 0,
        MovementDirection.unknown => null,
      };
      final confidence = pdrSign == null
          ? previous?.confidence ?? 0
          : context.confidence;
      final handling = (event.gyroscopeEnergy ?? 0) > 6.25 ? 0.75 : 1.0;
      final sigma = 0.08 + 0.18 * length + 0.28 * (1 - event.confidence);
      service.predict((
        timestampNanos: event.decisionNanos,
        onsetNanos: before,
        lengthMeters: length,
        lengthVariance: sigma * sigma,
        stepConfidence: event.confidence,
        directionConfidence: confidence * handling,
        sign: pdrSign ?? previous?.sign,
        directionEvidenceNanos: pdrSign == null
            ? previous?.radioNanos
            : evidence,
        gyroAvailable: _gyroAvailable && event.gyroscopeEnergy != null,
        orientationReliable: true,
      ));
      _publish();
    }
    _timing.stop();
    processingMicros = _timing.elapsedMicroseconds;
  }

  void _publish() {
    final displayTime = service.lastDisplayNanos;
    heldAge.value = service.held && displayTime != null
        ? Duration(seconds: math.max(0, nowNanos - displayTime) ~/ 1000000000)
        : null;
    displayedMetres.value = service.displayedMetres;
  }

  void dispose() {
    radio.tracking.removeListener(_onRadio);
    unawaited(_motionSubscription?.cancel());
    _ticker?.cancel();
    displayedMetres.dispose();
    heldAge.dispose();
    debugUpdates.dispose();
  }
}
