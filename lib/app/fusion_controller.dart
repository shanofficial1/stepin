import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../config/navigation_tuning.dart';
import '../config/positioning_options.dart';
import '../config/site_config.dart';
import '../domain/path_segment.dart';
import '../engine/fusion/ble_reliability.dart';
import '../engine/fusion/sensor_fusion_service.dart';
import '../engine/localization/corridor_localizer.dart';
import '../engine/localization/nearest_two_beacon_estimator.dart';
import '../engine/localization/simple_two_beacon_tracking.dart';
import '../engine/motion/motion_processor.dart';
import '../engine/motion/phone_heading.dart';
import '../engine/motion/revision3_step_classifier.dart';
import '../engine/motion/step_detector.dart';
import '../engine/motion/step_detector_config.dart';
import '../engine/motion/step_motion_session.dart';
import '../engine/navigation/navigation_service.dart';
import '../engine/pdr/beacon_direction.dart';
import '../engine/pdr/movement_direction_estimator.dart';
import '../engine/pdr/pdr_service.dart';
import '../engine/pdr/step_direction.dart';
import '../engine/pdr/step_length_estimator.dart';
import '../engine/rssi/log_distance_ranging.dart';
import '../engine/rssi/rssi_filter.dart';
import '../infrastructure/ble/ble_scanner.dart';
import '../infrastructure/motion/motion_source.dart';
import '../infrastructure/motion/positioning_trace.dart';
import '../infrastructure/navigation_store.dart';
import 'ble_scan_controller.dart';
import 'corridor_position_controller.dart';

enum BleAcquisitionStatus {
  waitingForReadings('Waiting for fresh BLE readings'),
  permissionRequired('Bluetooth or location permission is required'),
  bluetoothOff('Bluetooth is off'),
  locationOff('Android location services are off'),
  restartingScan('Waiting to restart the BLE scan'),
  scanningUnavailable('BLE scanning is unavailable'),
  calibrationRequired('Distance calibration required'),
  excessiveRange('Beacon ranges exceed the usable calibration limits'),
  ambiguous('BLE position is ambiguous'),
  inconsistent('BLE readings disagree with the calibrated corridor'),
  weakGeometry('Available beacons do not constrain a reliable position'),
  insufficientEvidence('BLE readings are too uncertain for a position'),
  reducedSignal('Position signal reduced'),
  confirming('Confirming BLE position'),
  available('BLE position established');

  const BleAcquisitionStatus(this.label);
  final String label;
}

/// Shares the scan, raw localization and Android IMU subscription with the
/// diagnostic pages. Only accepted display states reach the map notifiers.
final class FusionController {
  FusionController({
    required PathSegment path,
    required this.radio,
    required this.scanner,
    required this._reliability,
    Stream<MotionEvent>? motionEvents,
    this.stepConfig = const StepDetectorConfig(),
    this.tuning,
    this.site,
    this.store,
    this._options = const PositioningOptions(),
    this.headingAlignment,
  }) : service = SensorFusionService(
         path,
         settings: tuning?.fusion ?? const FusionSettings(),
       ),
       pdr = PdrService(
         path,
         lengthEstimator: tuning == null
             ? null
             : StepLengthEstimator(
                 settings: StepLengthSettings(
                   fixedMeters: tuning['step'],
                   minimumMeters: .20,
                 ),
               ),
       ) {
    _restoringPosition = store != null && site != null;
    _configurePositioningMode();
    radio.tracking.addListener(_onRadio);
    _motionSubscription = motionEvents?.listen(
      _onMotion,
      onError: (Object _) {
        _motion = null;
        _revision3Preview = null;
        _revision4Preview = null;
        _motionSession = null;
        _headingSession = null;
        _latestMotionState = null;
        _resetHeading();
        _flushRadio();
      },
    );
    _startStaleWindow();
    _onRadio();
    if (store != null && site != null) unawaited(_restore());
  }

  final CorridorPositionController radio;
  final BleScanController scanner;
  BleReliabilityEstimator _reliability;
  BleReliabilityEstimator get reliability => _reliability;
  final SensorFusionService service;
  final PdrService pdr;
  final StepDetectorConfig stepConfig;
  final NavigationTuning? tuning;
  final SiteConfig? site;
  final NavigationStore? store;
  final ({double? corridorDegrees, double? offsetDegrees}) Function()?
  headingAlignment;
  PositioningOptions _options;
  PositioningOptions get options => _options;
  bool get stepPositionUpdates =>
      !usesSimpleTracking && _options.stepDetection && _options.stepUpdates;
  bool get usesSimpleTracking => _options.simpleTwoBeaconTracking;
  final _simple = SimpleTwoBeaconTracking();
  NearestTwoFix? get simplePair => _simple.pair;
  SimpleTrackingDiagnostics get simpleTrackingDiagnostics =>
      _simple.diagnostics;
  Timer? _simpleTicker;
  int? _simplePositionNanos;
  late bool _restoringPosition;
  bool get usesStepPriority => _options.usesStepPriority;
  double get positioningStepMetres =>
      usesStepPriority ? stepPriorityLengthMetres : tuning?['step'] ?? .5;
  double? get mapCorridorHeading => headingAlignment?.call().corridorDegrees;
  double? get mapRelativePhoneHeading {
    final offset = headingAlignment?.call().offsetDegrees;
    final phone = phoneHeading.value;
    return offset == null || phone == null ? null : wrapHeading(phone + offset);
  }

  double? lastRequestedStepMetres;
  String? lastStepDisposition;
  StepDirectionEstimate? lastStepDirection;
  BeaconDirection? _beaconDirection;
  bool _disposed = false,
      _savingSnapshot = false,
      _flushSnapshotOnCompletion = false;
  int _lastSaveMicros = -3000000;
  PositionSnapshot? _savedPosition, _latestReliable;
  CorridorDirection _lastReliableDirection = CorridorDirection.uncertain;
  PositionSnapshot? get savedPosition => _savedPosition;
  double? get lastReliableMetres => (_latestReliable ?? _savedPosition)?.metres;
  CorridorDirectionEvidence? get directionEvidence =>
      _beaconDirection?.at(nowNanos);
  CorridorDirection get corridorDirection =>
      directionEvidence?.direction ?? CorridorDirection.uncertain;
  bool get usesRelaxedDetector => tuning?.relaxed == true;
  final displayedMetres = ValueNotifier<double?>(null);
  final heldAge = ValueNotifier<Duration?>(null);
  final navigationFix = ValueNotifier<NavigationFix>(noNavigationFix);
  final acquisitionStatus = ValueNotifier(
    BleAcquisitionStatus.waitingForReadings,
  );
  final debugUpdates = ValueNotifier<int>(0);
  final _clock = Stopwatch()..start();
  final _timing = Stopwatch();
  StreamSubscription<MotionEvent>? _motionSubscription;
  Timer? _ticker;
  Timer? _staleTimer;
  bool _staleExpired = false, _awaitingStartupFix = false;
  final _headingFilter = PhoneHeadingFilter();
  final phoneHeading = ValueNotifier<double?>(null);
  final headingDiagnostics = ValueNotifier<HeadingDiagnostics>(
    noHeadingDiagnostics,
  );
  int? _headingSession;
  Timer? _headingExpiry;
  int acceptedSteps = 0, rejectedSteps = 0;
  double acceptedWalkingMetres = 0;
  double? lastAppliedStepMetres;
  StepDecision? lastAcceptedStep;
  void Function(int nanos, String event, Map<String, Object?> values)?
  monitorEvent;
  StepMotionSession? _motion;
  StepMotionSession? _revision3Preview;
  StepMotionSession? _revision4Preview;
  bool _revision3Enabled = false;
  bool _revision4Enabled = false;
  MotionState? _latestMotionState;
  int? _motionSession;
  int? _epoch;
  bool _scanWasInactive = false;
  int _lastInactiveNanos = -1;
  bool _gyroAvailable = false;
  int _clockNanos = 0;
  int _anchorMicros = 0;
  int? _lastRadioTime;
  int? _lastRadioCount;
  FusionBleMeasurement? _pendingRadio;
  int _pendingCorrectionContributors = 0;
  FusionRadio? quality;
  int processingMicros = 0;
  PositioningTrace? _trace;
  StepDetector? get stepDetector => _motion?.detector;
  StepDetector? get revision3Preview => _revision3Preview?.detector;
  StepDetector? get revision4Preview => _revision4Preview?.detector;
  double? get bleMeasurementMetres => usesSimpleTracking
      ? _simple.target?.metres
      : quality?.measurement?.metres;

  void applyPositioningOptions(PositioningOptions next) {
    final detectionChanged = next.stepDetection != _options.stepDetection;
    final wasPredicting = stepPositionUpdates;
    final directionChanged = next.direction != _options.direction;
    final simpleChanged = next.simpleTwoBeaconTracking != usesSimpleTracking;
    final modeChanged =
        simpleChanged || next.usesStepPriority != usesStepPriority;
    _options = next;
    _configurePositioningMode();
    if (simpleChanged) {
      if (usesSimpleTracking) {
        _staleTimer?.cancel();
        _awaitingStartupFix = false;
        _simple.metres = displayedMetres.value ?? lastReliableMetres;
        _simplePositionNanos = nowNanos;
      } else {
        service.start(radio.radioClockMicros * 1000, keepDisplay: false);
        if (_simple.metres case final metres?) {
          service.restoreLastKnown(metres, nowNanos);
        }
        if (!active) service.pause();
        _startStaleWindow();
        _simple.metres = null;
      }
      _simple.resetEdge();
      _stopSimpleTimer();
      _lastRadioTime = _lastRadioCount = null;
      quality = null;
    }
    if (modeChanged) {
      _pendingRadio = null;
      monitorEvent?.call(nowNanos, 'positioning_mode_changed', {
        'positioning_mode': usesSimpleTracking
            ? 'simpleTwoBeaconTracking'
            : usesStepPriority
            ? PositioningMode.stepPriority.name
            : PositioningMode.normal.name,
      });
    }
    if (!next.stationaryHold) service.releaseStationaryHold();
    if (detectionChanged && active && _latestMotionState?.session != null) {
      _configureMotion(_latestMotionState!);
    }
    if ((wasPredicting && !stepPositionUpdates) || directionChanged) {
      service.clearStepPrediction();
    }
    debugUpdates.value++;
    _publish();
  }

  void _configurePositioningMode() {
    if (site case final deployment? when tuning != null || usesStepPriority) {
      _beaconDirection ??= BeaconDirection(
        deployment,
        deadband:
            tuning?['deadband'] ?? service.settings.stationaryDeadbandMeters,
        phoneHeight: reliability.localizer.phoneHeightMeters,
      );
    } else {
      _beaconDirection = null;
    }
    service.configureStepPriority(
      usesStepPriority
          ? (
              validationNanos:
                  options.correctionValidation.inMicroseconds * 1000,
              disagreementMetres: options.correctionDisagreementMetres,
              agreementMetres: options.correctionAgreementMetres,
            )
          : null,
    );
    radio.acquiringStepPriorityOrigin =
        usesStepPriority && service.posteriorVariance == null;
  }

  Map<String, Object?> get stepPriorityDiagnostics => usesStepPriority
      ? {
          'positioning_mode': PositioningMode.stepPriority.name,
          'step_priority_reason': service.stepPriorityCorrectionReason?.name,
          'step_priority_disagreement_m': service.stepPriorityDisagreement,
          'step_priority_validation_rounds':
              service.stepPriorityValidationRounds,
          'step_priority_validation_ms':
              service.stepPriorityValidationNanos / 1e6,
          'step_priority_required_ms':
              options.correctionValidation.inMilliseconds,
          'step_priority_disagreement_threshold_m':
              options.correctionDisagreementMetres,
          'step_priority_agreement_tolerance_m':
              options.correctionAgreementMetres,
          'step_priority_correction_m': service.stepPriorityAppliedCorrection,
        }
      : const {};

  void _startStaleWindow() {
    if (store == null || usesSimpleTracking) return;
    _staleTimer?.cancel();
    _staleExpired = false;
    _awaitingStartupFix = true;
    _staleTimer = Timer(const Duration(seconds: 3), () {
      _staleExpired = true;
      if (_startupStale && displayedMetres.value != null) {
        monitorEvent?.call(nowNanos, 'last_known_marker_expired', {});
      }
      _publish();
    });
  }

  bool get _startupStale => _awaitingStartupFix && service.held;

  void _resetHeading() {
    _headingExpiry?.cancel();
    _headingExpiry = null;
    _headingFilter.reset();
    _publishHeading();
  }

  void _publishHeading() {
    phoneHeading.value = _headingFilter.degrees;
    final sensors = _latestMotionState?.sensors;
    headingDiagnostics.value = (
      rotationVector: sensors?[MotionSensor.rotationVector],
      accelerometer: sensors?[MotionSensor.accelerometer],
      magnetometer: sensors?[MotionSensor.magnetometer],
      rotationAccuracy: _headingFilter.rotationAccuracy,
      magneticAccuracy: _headingFilter.magneticAccuracy,
      rotationErrorDegrees: _headingFilter.rotationErrorDegrees,
      source: _headingFilter.source,
    );
  }

  void _scheduleHeadingExpiry() {
    final stamp = _headingFilter.timestampNanos;
    if (_headingExpiry != null || stamp == null) return;
    final delay = PhoneHeadingFilter.freshnessNanos - (nowNanos - stamp);
    if (delay <= 0) {
      _headingFilter.expire();
      _publishHeading();
      return;
    }
    _headingExpiry = Timer(Duration(microseconds: (delay / 1000).ceil()), () {
      _headingExpiry = null;
      _scheduleHeadingExpiry();
    });
  }

  void replaceRadioCalibration(
    BleReliabilityEstimator estimator,
    int afterMicros, {
    bool filterChanged = false,
    bool estimatorChanged = false,
    bool distanceFilterChanged = false,
  }) {
    _reliability = estimator;
    _lastRadioTime = _lastRadioCount = null;
    _pendingRadio = null;
    quality = null;
    _beaconDirection?.reset();
    scanner.confirmedMovement = false;
    _lastReliableDirection = CorridorDirection.uncertain;
    final epoch = afterMicros * 1000;
    final wasActive = active;
    service.start(epoch);
    radio.acquiringStepPriorityOrigin = usesStepPriority;
    if (wasActive) {
      _epoch = epoch;
      pdr.start(epoch, synchronizeWithMotion: true);
    } else {
      service.pause();
      pdr.pause();
    }
    final change = filterChanged
        ? 'ble_filter_changed'
        : estimatorChanged
        ? 'position_estimator_selected'
        : distanceFilterChanged
        ? 'distance_filter_changed'
        : 'distance_calibration_changed';
    _trace?.record(change, epoch, {
      'distance_calibration_mode': scanner.calibrationMode?.name,
      'ble_filter': options.filter.name,
      'distance_filter': options.distanceFilter.name,
      'position_estimator': options.estimator.name,
    });
    monitorEvent?.call(epoch, change, {
      'profile': scanner.calibrationMode?.name,
      'ble_filter': options.filter.name,
      'distance_filter': options.distanceFilter.name,
      'position_estimator': options.estimator.name,
    });
    _publish();
    debugUpdates.value++;
  }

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
    final source =
        _motion?.accelerationSensor ?? _latestMotionState?.accelerationSource;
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
      'distance_calibration_mode': scanner.calibrationMode?.name,
      'raw_rssi_dbm': packet.rssiDbm,
      'filtered_rssi_dbm': reading?.filteredRssiDbm,
      'raw_range_m': reading?.rawDistance?.metres,
      'range_m': reading?.distance?.metres,
      'beacon_range_extrapolated': reading?.distance?.outsideCalibrationRange,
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
    monitorEvent?.call(epoch, 'relocalization_started', {});
    _lastRadioTime = _lastRadioCount = null;
    _pendingRadio = null;
    service.start(epoch);
    radio.acquiringStepPriorityOrigin = usesStepPriority;
    pdr.start(epoch, synchronizeWithMotion: true);
    reliability.reset();
    _beaconDirection?.reset();
    _ticker = Timer.periodic(
      tuning?.updateInterval ?? const Duration(milliseconds: 500),
      (_) {
        if (usesSimpleTracking) return;
        final direction = corridorDirection;
        scanner.confirmedMovement =
            direction == CorridorDirection.towardB1 ||
            direction == CorridorDirection.towardB3;
        _flushRadio();
        service.tick(nowNanos);
        _publish();
        _persist();
        _tracePosition('snapshot', nowNanos);
        debugUpdates.value++;
      },
    );
    _publish();
  }

  void _pause() {
    _clearSimpleTarget();
    if (_epoch == null) return;
    _epoch = null;
    _ticker?.cancel();
    _ticker = null;
    _pendingRadio = null;
    _motion = null;
    _revision3Preview = null;
    _revision4Preview = null;
    _motionSession = null;
    _beaconDirection?.reset();
    scanner.confirmedMovement = false;
    quality = null;
    service.markRadioUnavailable();
    service.pause();
    radio.acquiringStepPriorityOrigin = usesStepPriority;
    pdr.pause();
    _persist(force: true);
    _publish();
    debugUpdates.value++;
  }

  void _onRadio() {
    final status = scanner.status;
    if (_scanWasInactive && status != BleScanStatus.inactive) {
      _startStaleWindow();
      _publish();
    }
    if (status == BleScanStatus.inactive && !_scanWasInactive) {
      _lastInactiveNanos = math.max(
        _lastInactiveNanos,
        radio.radioClockMicros * 1000,
      );
    }
    _scanWasInactive = status == BleScanStatus.inactive;
    if (status == BleScanStatus.inactive) {
      _staleTimer?.cancel();
      _pause();
      if (usesSimpleTracking) {
        _publishSimple();
      } else {
        _publishAcquisitionStatus();
      }
      return;
    }
    if (status != BleScanStatus.scanning) {
      if (usesSimpleTracking) {
        _clearSimpleTarget();
        _publish();
        return;
      }
      final native = _latestMotionState;
      if (_epoch == null &&
          native?.session != null &&
          native!.clockNanos >= _lastInactiveNanos) {
        _start(native.startNanos ?? native.clockNanos);
        _configureMotion(native);
      }
      quality = null;
      _pendingRadio = null;
      service.markRadioUnavailable(reacquire: options.stationaryHold);
      pdr.markBleUnreliable();
      _publishAcquisitionStatus();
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
    if (usesSimpleTracking) {
      _updateSimpleTarget(clockMicros);
      _publish();
      return;
    }
    final readings = radio.radioReadings;
    if (readings.isEmpty) {
      quality = null;
      _pendingRadio = null;
      service.markRadioUnavailable(reacquire: options.stationaryHold);
      pdr.markBleUnreliable();
      _publishAcquisitionStatus();
      return;
    }
    var latest = 0;
    var observationCount = 0;
    for (final stamp in radio.positionObservationMicros) {
      latest = math.max(latest, stamp);
      observationCount++;
    }
    if (_lastRadioCount == observationCount &&
        _lastRadioTime != null &&
        latest - _lastRadioTime! <
            (options.filter == BleFilterMode.raw
                ? 1
                : tuning?.updateInterval.inMicroseconds ?? 150000)) {
      return;
    }
    _lastRadioTime = latest;
    _lastRadioCount = observationCount;

    _timing
      ..reset()
      ..start();
    final raw = radio.tracking.value.estimate;
    final nearestTwoReadings = radio.nearestTwoReadings;
    final evaluated = quality = reliability.evaluate(
      readings,
      raw,
      nowMicros: clockMicros,
      predictedMetres: service.positionMetres,
      varianceFor: scanner.varianceFor,
      isOutlier: (id) => scanner.readingFor(id)?.isOutlier ?? false,
      unfiltered: options.filter == BleFilterMode.raw,
      positionReadings: radio.positionReadings,
      nearestTwoReadings: nearestTwoReadings,
      pairMethod: scanner.positionEstimator,
    );
    if (stepPositionUpdates) {
      _readPdrReference(
        nearestTwoReadings == null ? raw : evaluated.estimate,
        clockMicros * 1000,
      );
    }
    final fix = evaluated.measurement;
    final trend = _beaconDirection;
    if (trend != null && fix != null && evaluated.availableBeacons >= 2) {
      final ranges = <String, BeaconRange>{};
      for (final id in evaluated.estimate.contributors.keys) {
        final weight = evaluated.beacons[id]?.weight;
        final filtered = readings[id];
        if (weight == null || weight < .30 || filtered == null) continue;
        final reading = scanner.readingFor(id);
        final range = radio.usedImmediateRanges
            ? scanner
                  .distanceReadingFor(id, clockMicros, useIncrement: false)
                  ?.estimate
            : reading?.distance;
        final distance = range?.metres;
        if (reading?.isOutlier == false &&
            distance != null &&
            (scanner.calibrationMode == null ||
                range?.outsideCalibrationRange == false)) {
          ranges[id] = (
            distance: distance,
            weight: weight,
            timestampNanos: evaluated.estimate.contributors[id]! * 1000,
          );
        }
      }
      trend.observe(fix.metres, fix.newestNanos, ranges);
    }
    final trace = _trace;
    if (trace != null && !trace.full) {
      for (final entry in evaluated.beacons.entries) {
        trace.record('ble_quality', clockMicros * 1000, {
          'beacon_id': entry.key,
          'beacon_weight': entry.value.weight,
          'beacon_available': entry.value.available,
          'beacon_range_extrapolated': entry.value.extrapolated,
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
      _publishAcquisitionStatus();
    } else if (_pendingRadio == null ||
        fix.newestNanos >= _pendingRadio!.newestNanos) {
      _pendingRadio = fix;
      _pendingCorrectionContributors = usesStepPriority
          ? evaluated.usedBeaconIds
                .where(
                  (id) =>
                      (evaluated.beacons[id]?.weight ?? 0) >= .30 &&
                      scanner.readingFor(id)?.isOutlier == false,
                )
                .length
          : 0;
      _flushRadio();
    }
    _timing.stop();
    processingMicros = _timing.elapsedMicroseconds;
  }

  Duration get _simpleFreshness =>
      radio.staleTimeout ?? scanner.freshnessWindow;

  void _updateSimpleTarget(int nowMicros) {
    final estimator = reliability.localizer.nearestTwoEstimator;
    final ranges = radio.nearestTwoReadings ?? const <String, BeaconDistance>{};
    final fresh = <String, BeaconDistance>{};
    for (final entry in ranges.entries) {
      final age = nowMicros - entry.value.timestampMicros;
      if (age >= 0 &&
          age < _simpleFreshness.inMicroseconds &&
          estimator.anchorFor(entry.key) != null) {
        fresh[entry.key] = entry.value;
      }
    }
    var pair = radio.tracking.value.estimate.nearestTwo;
    if (pair != null && !pair.contributors.keys.every(fresh.containsKey)) {
      pair = estimator.estimate(
        fresh,
        nowMicros: nowMicros,
        freshness: _simpleFreshness,
      );
    }
    final single = fresh.length == 1 ? fresh.entries.single : null;
    _simple.update(
      availableBeacons: fresh.length,
      pair: pair,
      single: single == null
          ? null
          : (
              id: single.key,
              reading: single.value,
              anchor: estimator.anchorFor(single.key)!,
            ),
      allowInitialFix: !_restoringPosition,
    );
    if (_simple.target == null) {
      _stopSimpleTimer();
      return;
    }
    _simpleTicker ??= Timer.periodic(SimpleTwoBeaconTracking.interval, (_) {
      final now = math.max(nowNanos ~/ 1000, radio.radioClockMicros);
      if (scanner.status != BleScanStatus.scanning) {
        _clearSimpleTarget();
      } else if (_simple.target case final current?
          when now - current.timestampMicros >=
              _simpleFreshness.inMicroseconds) {
        _updateSimpleTarget(now);
      }
      if (!_restoringPosition) {
        _simple.advance();
      }
      _publish();
    });
  }

  void _clearSimpleTarget() {
    _simple.update(availableBeacons: 0);
    _stopSimpleTimer();
  }

  void _stopSimpleTimer() {
    _simpleTicker?.cancel();
    _simpleTicker = null;
  }

  void _readPdrReference(CorridorEstimate raw, int time) {
    final position = raw.positionMeters;
    final residual = raw.pdrResidualInNoiseUnits;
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
    final expired =
        nowNanos - fix.oldestNanos > service.settings.radioFreshnessNanos;
    if (expired && !usesStepPriority) {
      _pendingRadio = null;
      return;
    }
    final detector = _motion?.detector;
    final resolved = detector?.resolvedThroughNanos;
    if (!expired &&
        stepPositionUpdates &&
        service.posteriorVariance != null &&
        detector != null &&
        detector.stateAt(time) != StepMotionState.unavailable &&
        (resolved == null || resolved < fix.newestNanos)) {
      return;
    }
    _pendingRadio = null;
    final pendingLarge = service.pendingLargeCorrection;
    final outcome = service.observe(
      fix,
      nowNanos: usesStepPriority ? math.max(nowNanos, time) : time,
      motion: options.stationaryHold && _recentWalkingStep(fix.newestNanos)
          ? FusionMotion.walking
          : _sensorMotion(fix.newestNanos),
      unfilteredRadio: options.filter == BleFilterMode.raw,
      stationaryPositionHold: options.stationaryHold,
      correctionContributors: _pendingCorrectionContributors,
    );
    monitorEvent?.call(fix.newestNanos, 'ble_correction', {
      'decision': outcome.name,
      'ble_m': fix.metres,
      'reliability': fix.reliability,
      'pending_m': service.pendingCorrectionMetres,
      'fused_m': service.positionMetres,
      'stationary_position_held': service.stationaryPositionHeld,
      if (usesStepPriority)
        'step_priority_usable_beacons': _pendingCorrectionContributors,
      ...stepPriorityDiagnostics,
    });
    if (outcome == FusionDecision.initialized) {
      if (usesStepPriority) {
        scanner.seedDistanceFilters();
        radio.acquiringStepPriorityOrigin = false;
      }
      monitorEvent?.call(fix.newestNanos, 'relocalization_completed', {
        'fused_m': service.positionMetres,
      });
    }
    if (!pendingLarge && service.pendingLargeCorrection) {
      monitorEvent?.call(fix.newestNanos, 'position_jump_candidate', {
        'pending_m': service.pendingCorrectionMetres,
      });
    } else if (pendingLarge && outcome == FusionDecision.recovered) {
      monitorEvent?.call(fix.newestNanos, 'large_correction_approved', {
        'fused_m': service.positionMetres,
      });
    }
    if (const {
          FusionDecision.initialized,
          FusionDecision.recovered,
          FusionDecision.corrected,
          FusionDecision.directionResolved,
          FusionDecision.stationaryHold,
        }.contains(outcome) &&
        !service.held) {
      _rememberReliablePosition();
    }
    _publish();
    _tracePosition('fusion_observe', fix.newestNanos, measurement: fix);
  }

  FusionMotion _sensorMotion(int time) {
    final direction = _beaconDirection?.at(time)?.direction;
    if (direction == CorridorDirection.stationary) {
      return FusionMotion.stationary;
    }
    if (direction == CorridorDirection.towardB1 ||
        direction == CorridorDirection.towardB3) {
      return FusionMotion.walking;
    }
    return switch (_motion?.detector.stateAt(time)) {
      StepMotionState.stationary => FusionMotion.stationary,
      _ => FusionMotion.unknown,
    };
  }

  bool _recentWalkingStep(int time) {
    final step = lastAcceptedStep;
    return options.stepDetection &&
        step != null &&
        step.decisionNanos >= (_epoch ?? 0) &&
        time >= step.decisionNanos &&
        time - step.decisionNanos <= service.settings.motionHoldNanos &&
        (step.gyroscopeEnergy ?? 0) <= 6.25;
  }

  void _onMotion(MotionEvent event) {
    _anchor(event.clockNanos);
    switch (event) {
      case MotionState():
        _latestMotionState = event;
        final generation = event.session;
        if (_headingSession != generation || generation == null) {
          _headingSession = generation;
          _resetHeading();
        } else {
          _publishHeading();
        }
        if (generation == null) {
          if (scanner.status == BleScanStatus.scanning) {
            _motion = _revision3Preview = _revision4Preview = null;
            _motionSession = null;
            _gyroAvailable = false;
            _flushRadio();
          } else {
            _pause();
          }
          return;
        }
        if (scanner.status == BleScanStatus.inactive) return;
        _start(event.startNanos ?? event.clockNanos);
        _configureMotion(event);
      case MotionBatch():
        final samples = event.inTimestampOrder();
        final headingActive = event.session == _headingSession;
        if (scanner.status == BleScanStatus.inactive ||
            event.session != _motionSession) {
          if (headingActive) {
            for (final sample in samples) {
              _headingFilter.add(sample);
            }
            _publishHeading();
            _scheduleHeadingExpiry();
          }
          return;
        }
        final session = _motion;
        final preview = _revision3Preview;
        final revision4 = _revision4Preview;
        final trace = _trace;
        final onFrame = trace?.frame;
        for (final sample in samples) {
          if (headingActive) _headingFilter.add(sample);
          if (sample.sensor == MotionSensor.magnetometer) continue;
          trace?.raw(sample);
          final step = session?.add(sample, onFrame: onFrame);
          if (step != null) trace?.decision(step, stepConfig);
          if (step != null) {
            if (step.outcome == StepOutcome.accepted) {
              acceptedSteps++;
              lastAcceptedStep = step;
              if (!usesSimpleTracking &&
                  options.stationaryHold &&
                  _recentWalkingStep(step.decisionNanos)) {
                service.releaseStationaryHold();
              }
              acceptedWalkingMetres += positioningStepMetres;
              _predict(step);
            } else {
              rejectedSteps++;
            }
            monitorEvent?.call(
              step.decisionNanos,
              'step_${step.outcome.name}',
              {
                'reason': step.reason.name,
                'confidence': step.confidence,
                if (step.outcome == StepOutcome.accepted) ...{
                  'requested_displacement_m': lastRequestedStepMetres,
                  'displacement_m': lastAppliedStepMetres,
                  'position_update': lastStepDisposition,
                  'direction_source': lastStepDirection?.source,
                  'direction_sign': lastStepDirection?.sign,
                },
              },
            );
          }
          if (preview?.add(sample) case final decision?) {
            trace?.decision(decision, stepConfig, revision: 3);
          }
          if (revision4?.add(sample) case final decision?) {
            trace?.decision(decision, stepConfig, revision: 4);
          }
        }
        if (headingActive) {
          _publishHeading();
          _scheduleHeadingExpiry();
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
    final source =
        usesRelaxedDetector &&
            state.isStreaming(MotionSensor.linearAcceleration)
        ? MotionSensor.linearAcceleration
        : state.accelerationSource;
    _gyroAvailable = state.isStreaming(MotionSensor.gyroscope);
    _motion =
        options.stepDetection &&
            source != null &&
            (usesRelaxedDetector ||
                state.isStreaming(MotionSensor.rotationVector))
        ? StepMotionSession(
            accelerationSensor: source,
            config: stepConfig,
            relaxed: usesRelaxedDetector,
          )
        : null;
    _resetPreviews();
  }

  void _predict(StepDecision event) {
    lastAppliedStepMetres = null;
    lastRequestedStepMetres = null;
    lastStepDirection = null;
    if (!stepPositionUpdates) {
      lastStepDisposition = 'Step-based position updates disabled';
      return;
    }
    _timing
      ..reset()
      ..start();
    final before =
        event.startNanos ?? event.decisionNanos - event.durationNanos;
    final context = pdr.directionAt(before);
    final evidence = pdr.directionEvidenceNanos;
    final previous = service.directionPriorAt(before);
    final production = tuning != null || headingAlignment != null;
    final radioDirection = _beaconDirection?.at(
      production ? event.decisionNanos : before,
      forStep: true,
    );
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
      final handling =
          usesRelaxedDetector || (event.gyroscopeEnergy ?? 0) <= 6.25
          ? 1.0
          : .75;
      final liveSign = switch (radioDirection?.direction) {
        CorridorDirection.towardB1 => -1,
        CorridorDirection.towardB3 => 1,
        CorridorDirection.stationary => 0,
        _ => null,
      };
      final rotating = (event.gyroscopeEnergy ?? 0) > 6.25;
      final direction = lastStepDirection = (production || usesStepPriority)
          ? estimateStepDirection(
              radio: radioDirection,
              headingProjection: rotating || usesStepPriority
                  ? null
                  : _headingProjectionAt(event.decisionNanos),
              minimumConfidence: service.settings.minimumDirectionConfidence,
            )
          : (
              sign: _beaconDirection == null
                  ? pdrSign ?? previous?.sign
                  : liveSign,
              scale: 1.0,
              confidence:
                  (_beaconDirection == null
                      ? confidence
                      : radioDirection?.confidence ?? 0) *
                  handling,
              radioNanos: _beaconDirection == null
                  ? (pdrSign == null ? previous?.radioNanos : evidence)
                  : radioDirection?.timestampNanos,
              source: 'BLE direction',
            );
      final positionLength = usesStepPriority
          ? stepPriorityLengthMetres
          : length;
      final projected = positionLength * direction.scale;
      lastRequestedStepMetres = direction.sign == null
          ? null
          : direction.sign! * projected;
      final sigma =
          0.08 + 0.18 * positionLength + 0.28 * (1 - event.confidence);
      service.predict((
        timestampNanos: event.decisionNanos,
        onsetNanos: before,
        lengthMeters: projected == 0 ? positionLength : projected,
        lengthVariance: sigma * sigma,
        stepConfidence: event.confidence,
        directionConfidence: direction.confidence,
        sign: direction.sign,
        directionEvidenceNanos: direction.radioNanos,
        gyroAvailable: _gyroAvailable && event.gyroscopeEnergy != null,
        orientationReliable: true,
      ), immediateKnownDirection: production);
      lastAppliedStepMetres = service.lastStepDelta;
      lastStepDisposition = switch (service.lastStepStatus) {
        StepPredictionStatus.applied => 'Applied to fused position',
        StepPredictionStatus.noAlongCorridorMotion => direction.source,
        StepPredictionStatus.corridorBoundary => 'Stopped at corridor boundary',
        StepPredictionStatus.directionUncertain when usesStepPriority =>
          'Step counted. Waiting for fresh BLE travel direction',
        StepPredictionStatus.directionUncertain when rotating => 'Phone rotating too quickly for heading assistance and no reliable BLE direction',
        StepPredictionStatus.directionUncertain =>
          'No reliable BLE direction or calibrated heading',
        StepPredictionStatus.positionUncertain =>
          'Prediction uncertainty exceeds display limit',
        StepPredictionStatus.awaitingBleOrigin =>
          'Waiting for an initial BLE position',
        StepPredictionStatus.pendingRelocation =>
          'A large position correction is being verified',
        _ => 'Step timestamp is duplicate or out of order',
      };
      _publish();
      _tracePosition(
        'pdr_predict',
        event.decisionNanos,
        candidateId: event.candidateId,
      );
    } else {
      lastStepDisposition = 'PDR rejected the event timestamp or step length';
    }
    _timing.stop();
    processingMicros = _timing.elapsedMicroseconds;
  }

  double? _headingProjectionAt(int time) {
    if (options.direction != StepDirectionMode.headingAssisted) return null;
    final calibration = headingAlignment?.call();
    final axis = calibration?.corridorDegrees;
    final offset = calibration?.offsetDegrees;
    final heading = _headingFilter.degrees;
    final stamp = _headingFilter.timestampNanos;
    if (axis == null ||
        offset == null ||
        heading == null ||
        stamp == null ||
        time < stamp ||
        time - stamp > 750000000) {
      return null;
    }
    return corridorHeadingProjection(heading, offset, axis);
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
      'distance_calibration_mode': scanner.calibrationMode?.name,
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
      'corridor_direction': corridorDirection.name,
      'corridor_direction_confidence': directionEvidence?.confidence,
      'pending_correction_m': service.pendingCorrectionMetres,
      'saved_position_m': savedPosition?.metres,
      'relocalizing': service.relocalizing,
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
      ...stepPriorityDiagnostics,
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

  String get trackingStatus => usesSimpleTracking
      ? _simple.method.label
      : !active
      ? 'paused'
      : service.relocalizing && tuning != null
      ? acquisitionStatus.value.label
      : service.held
      ? 'held'
      : service.displayedMetres == null
      ? 'waiting for fix'
      : 'tracking';

  Map<String, Object?> get motionDevice =>
      _latestMotionState?.device ?? const {};

  void _publish() {
    if (usesSimpleTracking) {
      _publishSimple();
      return;
    }
    _publishAcquisitionStatus();
    if (_awaitingStartupFix &&
        !service.held &&
        service.displayedMetres != null) {
      _awaitingStartupFix = false;
      _staleTimer?.cancel();
    }
    final visible = _staleExpired && _startupStale
        ? null
        : service.displayedMetres;
    final displayTime = visible == null ? null : service.lastDisplayNanos;
    heldAge.value = service.held && displayTime != null
        ? Duration(
            seconds: service.positionMetres == null && _savedPosition != null
                ? math.max(
                    0,
                    DateTime.now()
                        .difference(_savedPosition!.timestamp)
                        .inSeconds,
                  )
                : math.max(0, nowNanos - displayTime) ~/ 1000000000,
          )
        : null;
    displayedMetres.value = visible;
    final now = math.max(
      navigationFix.value.nowNanos,
      math.max(nowNanos, displayTime ?? 0),
    );
    navigationFix.value = (
      metres: visible,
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

  void _publishSimple() {
    final target = _restoringPosition ? null : _simple.target;
    final metres = _simple.metres;
    final now = math.max(navigationFix.value.nowNanos, nowNanos);
    final held = metres != null && target == null;
    if (metres != displayedMetres.value) _simplePositionNanos = now;
    acquisitionStatus.value =
        _scannerAcquisitionIssue ??
        (target != null && _simple.method == SimpleTrackingMethod.twoBeacon
            ? BleAcquisitionStatus.available
            : metres != null
            ? BleAcquisitionStatus.reducedSignal
            : BleAcquisitionStatus.waitingForReadings);
    heldAge.value = held ? Duration.zero : null;
    displayedMetres.value = metres;
    navigationFix.value = (
      metres: metres,
      confidence: target?.confidence ?? 0,
      uncertaintyMetres: target?.uncertaintyMetres,
      held: held,
      walking: false,
      reanchored: false,
      nowNanos: now,
      positionNanos: metres == null ? null : _simplePositionNanos,
      radioNanos:
          target != null &&
              target.supportsArrival &&
              metres != null &&
              (metres - target.metres).abs() <= .5
          ? target.timestampMicros * 1000
          : null,
    );
    if (target != null && metres != null) {
      _rememberReliablePosition(
        simpleMetres: metres,
        simpleConfidence: target.confidence,
      );
    }
  }

  BleAcquisitionStatus? get _scannerAcquisitionIssue =>
      switch (scanner.status) {
        BleScanStatus.permissionRequired =>
          BleAcquisitionStatus.permissionRequired,
        BleScanStatus.bluetoothOff => BleAcquisitionStatus.bluetoothOff,
        BleScanStatus.locationOff => BleAcquisitionStatus.locationOff,
        BleScanStatus.cooldown => BleAcquisitionStatus.restartingScan,
        BleScanStatus.noBeacons ||
        BleScanStatus.failed ||
        BleScanStatus.unsupported => BleAcquisitionStatus.scanningUnavailable,
        _ => null,
      };

  void _publishAcquisitionStatus() {
    final measured = quality;
    final fix = measured?.measurement;
    final scannerIssue = _scannerAcquisitionIssue;
    acquisitionStatus.value = switch (measured?.estimate.status) {
      _ when active && service.displayedMetres != null && !service.held =>
        BleAcquisitionStatus.available,
      _ when scannerIssue != null => scannerIssue,
      _
          when scanner.beaconIds.isNotEmpty &&
              scanner.beaconIds.every(scanner.needsCalibration) =>
        BleAcquisitionStatus.calibrationRequired,
      CorridorEstimateStatus.noFreshEvidence when radio.hasRejectedRange =>
        BleAcquisitionStatus.excessiveRange,
      CorridorEstimateStatus.ambiguous => BleAcquisitionStatus.ambiguous,
      CorridorEstimateStatus.poorFit => BleAcquisitionStatus.inconsistent,
      CorridorEstimateStatus.weakEvidence => BleAcquisitionStatus.weakGeometry,
      CorridorEstimateStatus.reliable
          when fix != null &&
              (!service.relocalizing ||
                  !service.settings.validateOrigin ||
                  service.canInitializeFrom(fix)) =>
        BleAcquisitionStatus.confirming,
      null || CorridorEstimateStatus.noFreshEvidence =>
        BleAcquisitionStatus.waitingForReadings,
      _ => BleAcquisitionStatus.insufficientEvidence,
    };
  }

  Future<void> _restore() async {
    final restored = await store!.loadPosition(site!);
    _restoringPosition = false;
    if (!_disposed && usesSimpleTracking) {
      if (restored != null) {
        _savedPosition = restored;
        _simple.metres ??= restored.metres;
      }
      if (scanner.status == BleScanStatus.scanning) {
        _updateSimpleTarget(radio.radioClockMicros);
      }
      _publish();
      return;
    }
    if (_disposed || restored == null || _latestReliable != null) return;
    _savedPosition = restored;
    if (restored.calibrationMode == scanner.calibrationMode?.name) {
      _lastReliableDirection = restored.direction;
    }
    service.restoreLastKnown(restored.metres, nowNanos);
    _publish();
  }

  void _rememberReliablePosition({
    double? simpleMetres,
    double? simpleConfidence,
  }) {
    final position = simpleMetres ?? service.displayedMetres;
    if (store == null || site == null || position == null) {
      return;
    }
    final now = DateTime.now().toUtc();
    final previous = _latestReliable;
    final currentDirection = corridorDirection;
    if (currentDirection != CorridorDirection.uncertain &&
        (directionEvidence?.confidence ?? 0) >= (tuning?['direction'] ?? .52)) {
      _lastReliableDirection = currentDirection;
    }
    final direction = _lastReliableDirection;
    if (previous != null &&
        (previous.metres - position).abs() < .15 &&
        now.difference(previous.timestamp) < const Duration(seconds: 10) &&
        previous.calibrationMode == scanner.calibrationMode?.name &&
        previous.direction == direction) {
      return;
    }
    _latestReliable = PositionSnapshot(
      metres: position,
      timestamp: now,
      confidence: simpleConfidence ?? service.confidence,
      direction: direction,
      calibrationMode: scanner.calibrationMode?.name,
      beacons: {
        for (final id in scanner.beaconIds)
          if (scanner.readingFor(id) case final value?
              when value.isFresh && value.filteredRssiDbm != null)
            id: {
              'rawRssi': scanner.validAdvertisementFor(id)?.rssiDbm,
              'filteredRssi': value.filteredRssiDbm,
              'distanceMetres': value.distance?.metres,
              'extrapolated': value.distance?.outsideCalibrationRange,
              'elapsedRealtimeMicros': scanner
                  .validAdvertisementFor(id)
                  ?.timestampMicros,
              'ageMs':
                  (scanner.nowMicros -
                      (scanner.validAdvertisementFor(id)?.timestampMicros ??
                          scanner.nowMicros)) ~/
                  1000,
              'confidence': quality?.beacons[id]?.weight,
            },
      },
    );
    _persist();
  }

  void _persist({bool force = false}) {
    final next = _latestReliable;
    if (next == null || identical(next, _savedPosition)) return;
    if (_savingSnapshot) {
      _flushSnapshotOnCompletion |= force;
      return;
    }
    final now = _clock.elapsedMicroseconds;
    if (!force && now - _lastSaveMicros < 3000000) return;
    _lastSaveMicros = now;
    _savingSnapshot = true;
    unawaited(_writeSnapshot(next));
  }

  Future<void> _writeSnapshot(PositionSnapshot snapshot) async {
    try {
      await store!.savePosition(site!, snapshot);
      _savedPosition = snapshot;
    } catch (_) {
      // The next active interval can retry a transient storage failure.
    } finally {
      _savingSnapshot = false;
      if (_flushSnapshotOnCompletion) {
        _flushSnapshotOnCompletion = false;
        _persist(force: true);
      }
    }
  }

  void dispose() {
    _disposed = true;
    _persist(force: true);
    if (_trace case final trace?) detachTrace(trace);
    radio.tracking.removeListener(_onRadio);
    unawaited(_motionSubscription?.cancel());
    _ticker?.cancel();
    _simpleTicker?.cancel();
    _staleTimer?.cancel();
    _headingExpiry?.cancel();
    headingDiagnostics.dispose();
    phoneHeading.dispose();
    displayedMetres.dispose();
    heldAge.dispose();
    navigationFix.dispose();
    acquisitionStatus.dispose();
    debugUpdates.dispose();
  }
}
