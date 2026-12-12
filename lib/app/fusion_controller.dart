import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../domain/path_segment.dart';
import '../engine/fusion/ble_reliability.dart';
import '../engine/fusion/sensor_fusion_service.dart';
import '../engine/localization/corridor_localizer.dart';
import '../engine/motion/motion_processor.dart';
import '../engine/motion/revision3_step_classifier.dart';
import '../engine/motion/step_detector.dart';
import '../engine/motion/step_detector_config.dart';
import '../engine/motion/step_motion_session.dart';
import '../engine/navigation/navigation_service.dart';
import '../engine/pdr/movement_direction_estimator.dart';
import '../engine/pdr/pdr_service.dart';
import '../engine/rssi/rssi_filter.dart';
import '../infrastructure/ble/ble_scanner.dart';
import '../infrastructure/motion/motion_source.dart';
import '../infrastructure/motion/positioning_trace.dart';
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
    this.stepConfig = const StepDetectorConfig(),
  }) : service = SensorFusionService(path),
       pdr = PdrService(path) {
    radio.tracking.addListener(_onRadio);
    _motionSubscription = motionEvents?.listen(
      _onMotion,
      onError: (Object _) {
        _motion = null;
        _revision3Preview = null;
        _revision4Preview = null;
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
  final StepDetectorConfig stepConfig;
  final displayedMetres = ValueNotifier<double?>(null);
  final heldAge = ValueNotifier<Duration?>(null);
  final navigationFix = ValueNotifier<NavigationFix>(noNavigationFix);
  final debugUpdates = ValueNotifier<int>(0);
  final _clock = Stopwatch()..start();
  final _timing = Stopwatch();
  StreamSubscription<MotionEvent>? _motionSubscription;
  Timer? _ticker;
  StepMotionSession? _motion;
  StepMotionSession? _revision3Preview;
  StepMotionSession? _revision4Preview;
  bool _revision3Enabled = false;
  bool _revision4Enabled = false;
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
  PositioningTrace? _trace;
  StepDetector? get stepDetector => _motion?.detector;
  StepDetector? get revision3Preview => _revision3Preview?.detector;
  StepDetector? get revision4Preview => _revision4Preview?.detector;
  double? get bleMeasurementMetres => quality?.measurement?.metres;

  /// This observer deliberately has no route to PDR or fusion.
  void setRevision3Preview(bool enabled) {
    _revision3Enabled = enabled;
    _revision3Preview = _makePreview(enabled, 3);
  }

  void setRevision4Preview(bool enabled) {
    _revision4Enabled = enabled;
    _revision4Preview = _makePreview(enabled, 4);
  }

  StepMotionSession? _makePreview(bool enabled, int revision) {
    final source = _motion?.accelerationSensor;
    return enabled && source != null
        ? StepMotionSession(
            accelerationSensor: source,
            config: stepConfig,
            experimentalRevision3: revision == 3,
            experimentalRevision4: revision == 4,
          )
        : null;
  }

  void _resetPreviews() {
    _revision3Preview = _makePreview(_revision3Enabled, 3);
    _revision4Preview = _makePreview(_revision4Enabled, 4);
  }

  bool attachTrace(PositioningTrace trace) {
    if (!active || _trace != null) return false;
    _trace = trace;
    _resetPreviews();
    if (_revision3Enabled) {
      trace.record('experimental_step_settings', nowNanos, {
        'detector_revision': 3,
        for (final entry in Revision3StepClassifier.thresholds.entries)
          'r3_${entry.key}': entry.value,
      });
    }
    if (_revision4Enabled) {
      trace.record('experimental_step_settings', nowNanos, {
        'detector_revision': 4,
        for (final entry in Revision4StepDetector.thresholds.entries)
          'r4_${entry.key}': entry.value,
      });
    }
    scanner.onDiagnosticAdvertisement = _traceAdvertisement;
    return true;
  }

  void detachTrace(PositioningTrace trace) {
    if (!identical(_trace, trace)) return;
    _trace = null;
    scanner.onDiagnosticAdvertisement = null;
  }

  void _traceAdvertisement(BleAdvertisement packet, RssiSampleResult result) {
    final trace = _trace;
    if (trace == null || trace.full || !active) return;
    final reading = scanner.readingFor(packet.beaconId);
    trace.record('ble_packet', packet.timestampMicros * 1000, {
      'beacon_id': packet.beaconId,
      'raw_rssi_dbm': packet.rssiDbm,
      'filtered_rssi_dbm': reading?.filteredRssiDbm,
      'range_m': reading?.distance?.metres,
      'beacon_age_nanos': (reading?.age.inMicroseconds ?? 0) * 1000,
      'rssi_result': result.name,
    });
  }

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
      _tracePosition('snapshot', nowNanos);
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
    _revision3Preview = null;
    _revision4Preview = null;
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
      _lastInactiveNanos = math.max(
        _lastInactiveNanos,
        radio.radioClockMicros * 1000,
      );
    }
    _scanWasInactive = status == BleScanStatus.inactive;
    if (status == BleScanStatus.inactive || _imuPaused) {
      _pause();
      return;
    }
    if (status != BleScanStatus.scanning) {
      final native = _latestMotionState;
      if (_epoch == null &&
          native?.session != null &&
          native!.clockNanos >= _lastInactiveNanos) {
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
    if (_motionSession == null &&
        native?.session != null &&
        native!.clockNanos >= _lastInactiveNanos) {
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
    final trace = _trace;
    if (trace != null && !trace.full) {
      for (final entry in evaluated.beacons.entries) {
        trace.record('ble_quality', clockMicros * 1000, {
          'beacon_id': entry.key,
          'beacon_weight': entry.value.weight,
          'beacon_available': entry.value.available,
        });
      }
      trace.record('ble_estimate', clockMicros * 1000, {
        'ble_only_m': raw.positionMeters,
        'ble_only_status': raw.status.name,
        'ble_only_compatible_span_m': raw.compatibleSpanMeters,
        'ble_measurement_m': fix?.metres,
        'ble_measurement_variance_m2': fix?.variance,
        'ble_oldest_nanos': fix?.oldestNanos,
        'ble_newest_nanos': fix?.newestNanos,
      });
    }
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
    final before = pdr.positionMeters;
    pdr.addBle((
      positionMeters: position,
      oldestNanos: oldest,
      newestNanos: newest,
      contributors: raw.contributors.length,
      residualSigma: residual,
    ), nowNanos: time);
    if (pdr.positionMeters != before) _tracePosition('pdr_ble_reference', time);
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
    _tracePosition('fusion_observe', fix.newestNanos, measurement: fix);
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
        final preview = _revision3Preview;
        final revision4 = _revision4Preview;
        final trace = _trace;
        if (session == null && trace == null) return;
        final onFrame = trace?.frame;
        for (final sample in event.inTimestampOrder()) {
          trace?.raw(sample);
          final step = session?.add(sample, onFrame: onFrame);
          if (step != null) trace?.decision(step, stepConfig);
          if (step != null && step.outcome == StepOutcome.accepted) {
            _predict(step);
          }
          if (preview?.add(sample) case final decision?) {
            trace?.decision(decision, stepConfig, revision: 3);
          }
          if (revision4?.add(sample) case final decision?) {
            trace?.decision(decision, stepConfig, revision: 4);
          }
        }
        if (session?.detector.resolvedThroughNanos case final stamp?) {
          if (pdr.confirmMotionThrough(stamp)) {
            _tracePosition('pdr_radio_bracket', stamp);
          }
        }
        _flushRadio();
    }
  }

  void _configureMotion(MotionState state) {
    _motionSession = state.session;
    final source = state.accelerationSource;
    _gyroAvailable = state.isStreaming(MotionSensor.gyroscope);
    _motion = source != null && state.isStreaming(MotionSensor.rotationVector)
        ? StepMotionSession(accelerationSensor: source, config: stepConfig)
        : null;
    _resetPreviews();
  }

  void _predict(StepDecision event) {
    _timing
      ..reset()
      ..start();
    final before =
        event.startNanos ?? event.decisionNanos - event.durationNanos;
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
      _tracePosition(
        'pdr_predict',
        event.decisionNanos,
        candidateId: event.candidateId,
      );
    }
    _timing.stop();
    processingMicros = _timing.elapsedMicroseconds;
  }

  void _tracePosition(
    String event,
    int nanos, {
    int? candidateId,
    FusionBleMeasurement? measurement,
  }) {
    final trace = _trace;
    if (trace == null || trace.full) return;
    final direction = pdr.directionAt(nanos);
    final detector = stepDetector;
    trace.record(event, nanos, {
      'path_id': service.path.id,
      'candidate_id': candidateId,
      'total_candidates': detector?.detectedCount,
      'pending_candidates': detector?.pendingCount,
      'accepted_steps': detector?.acceptedCount,
      'rejected_candidates': detector?.rejectedCount,
      if (revision3Preview case final experimental?) ...{
        'r3_total_candidates': experimental.detectedCount,
        'r3_accepted_steps': experimental.acceptedCount,
        'r3_rejected_candidates': experimental.rejectedCount,
      },
      if (revision4Preview case final experimental?) ...{
        'r4_total_candidates': experimental.detectedCount,
        'r4_accepted_steps': experimental.acceptedCount,
        'r4_rejected_candidates': experimental.rejectedCount,
      },
      'motion_classification': detector?.stateAt(nanos).name,
      'step_length_m': pdr.latestLengthMeters,
      'step_length_coefficient': pdr.coefficient,
      'walking_distance_m': pdr.totalWalkingMeters,
      'pdr_signed_displacement_m': pdr.longitudinalDisplacementMeters,
      'pdr_direction': direction.direction.name,
      'pdr_direction_confidence': direction.confidence,
      'pdr_only_m': pdr.positionMeters,
      'pdr_sigma_m': pdr.uncertaintyAt(nanos),
      'ble_only_m': rawBleMetres,
      'ble_measurement_m': measurement?.metres ?? bleMeasurementMetres,
      'ble_measurement_variance_m2':
          measurement?.variance ?? quality?.measurement?.variance,
      'predicted_m': service.predictedMetres,
      'fused_m': service.positionMetres,
      'marker_m': service.displayedMetres,
      'held': service.held,
      'position_confidence': service.confidence,
      'fusion_sigma_m': service.uncertainty,
      'gain': service.gain,
      'process_variance_m2': service.processVariance,
      'prediction_variance_m2': service.predictionVariance,
      'measurement_variance_m2': service.measurementVariance,
      'posterior_variance_m2': service.posteriorVariance,
      'innovation_m': service.innovation,
      'nis': service.nis,
      'innovation_gate': service.nis == null
          ? null
          : service.nis! > service.settings.nisThreshold
          ? 'outside'
          : 'inside',
      'fusion_decision': service.decision.name,
      'fusion_motion': service
          .motionAt(nanos, sensorMotion: _sensorMotion(nanos))
          .name,
      'ble_reliability': service.bleReliability,
      'pdr_reliability': service.pdrReliability,
      'available_beacons': quality?.availableBeacons ?? 0,
      'accepted_measurements': service.acceptedMeasurements,
      'rejected_measurements': service.rejectedMeasurements,
      'estimate_timestamp_nanos': service.timestampNanos,
      if (event == 'snapshot') 'processing_us': processingMicros,
      'tracking_status': trackingStatus,
    });
  }

  String get trackingStatus => !active
      ? 'paused'
      : service.held
      ? 'held'
      : service.displayedMetres == null
      ? 'waiting for fix'
      : 'tracking';

  Map<String, Object?> get motionDevice =>
      _latestMotionState?.device ?? const {};

  void _publish() {
    final displayTime = service.lastDisplayNanos;
    heldAge.value = service.held && displayTime != null
        ? Duration(seconds: math.max(0, nowNanos - displayTime) ~/ 1000000000)
        : null;
    displayedMetres.value = service.displayedMetres;
    final now = math.max(
      navigationFix.value.nowNanos,
      math.max(nowNanos, displayTime ?? 0),
    );
    navigationFix.value = (
      metres: service.displayedMetres,
      confidence: service.confidence,
      uncertaintyMetres: service.uncertainty,
      held: service.held,
      walking: active && motion == FusionMotion.walking,
      reanchored:
          service.decision == FusionDecision.recovered ||
          service.decision == FusionDecision.initialized,
      nowNanos: now,
      positionNanos: displayTime,
      radioNanos:
          active &&
              service.bleReliability >= service.settings.minimumRadioQuality
          ? service.lastTrustedRadioNanos
          : null,
    );
  }

  void dispose() {
    if (_trace case final trace?) detachTrace(trace);
    radio.tracking.removeListener(_onRadio);
    unawaited(_motionSubscription?.cancel());
    _ticker?.cancel();
    displayedMetres.dispose();
    heldAge.dispose();
    navigationFix.dispose();
    debugUpdates.dispose();
  }
}
