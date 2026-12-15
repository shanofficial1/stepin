enum BleFilterMode {
  raw('No Filtering'),
  adaptive('Existing Adaptive Filter'),
  halfDb('0.5 dB Increment Filter', .5),
  oneDb('1.0 dB Increment Filter', 1);

  const BleFilterMode(this.label, [this.incrementDb]);
  final String label;
  final double? incrementDb;
}

enum StepDirectionMode {
  headingAssisted('Heading-assisted direction with BLE correction'),
  ble('BLE-based direction');

  const StepDirectionMode(this.label);
  final String label;
}

enum EstimatedDistanceMode {
  normal('Normal'),
  tenthMetre('0.1 m increment/decrement', .1),
  halfMetre('0.5 m increment/decrement', .5),
  oneMetre('1.0 m increment/decrement', 1);

  const EstimatedDistanceMode(this.label, [this.incrementMetres]);
  final String label;
  final double? incrementMetres;
}

enum PositionEstimationMode {
  normal('Normal'),
  nearestBeacon('Nearest Beacon Distance'),
  nearestTwo('Two-Beacon Distance Ratio');

  const PositionEstimationMode(this.label);
  final String label;

  bool get usesBeaconPair => this != normal;
}

enum PositioningMode {
  normal('Normal'),
  stepPriority('Step-Priority (experimental)');

  const PositioningMode(this.label);
  final String label;
}

final class PositioningOptions {
  const PositioningOptions({
    this.stepDetection = true,
    this.stepUpdates = true,
    this.direction = StepDirectionMode.headingAssisted,
    this.filter = BleFilterMode.adaptive,
    this.incrementInterval = const Duration(milliseconds: 100),
    this.distanceFilter = EstimatedDistanceMode.normal,
    this.estimator = PositionEstimationMode.normal,
    this.stationaryHold = false,
    this.simpleTwoBeaconTracking = false,
    this.mode = PositioningMode.normal,
    this.correctionValidation = const Duration(milliseconds: 2400),
    this.correctionDisagreementMetres = 1.5,
    this.correctionAgreementMetres = .6,
  });

  final bool stepDetection, stepUpdates;
  final StepDirectionMode direction;
  final BleFilterMode filter;
  final Duration incrementInterval;
  final EstimatedDistanceMode distanceFilter;
  final PositionEstimationMode estimator;
  final bool stationaryHold;
  final bool simpleTwoBeaconTracking;
  final PositioningMode mode;
  final Duration correctionValidation;
  final double correctionDisagreementMetres, correctionAgreementMetres;

  bool get usesStepPriority =>
      !simpleTwoBeaconTracking &&
      mode == PositioningMode.stepPriority &&
      stepDetection &&
      stepUpdates;

  factory PositioningOptions.fromJson(Object? data) {
    if (data is! Map || data['version'] != 1) return const PositioningOptions();
    final interval = data['incrementMs'];
    final validation = data['correctionValidationMs'];
    return PositioningOptions(
      stepDetection: data['stepDetection'] != false,
      stepUpdates: data['stepUpdates'] != false,
      direction:
          StepDirectionMode.values
              .where((mode) => mode.name == data['direction'])
              .firstOrNull ??
          StepDirectionMode.headingAssisted,
      filter:
          BleFilterMode.values
              .where((mode) => mode.name == data['filter'])
              .firstOrNull ??
          BleFilterMode.adaptive,
      distanceFilter:
          EstimatedDistanceMode.values
              .where((mode) => mode.name == data['distanceFilter'])
              .firstOrNull ??
          EstimatedDistanceMode.normal,
      estimator:
          PositionEstimationMode.values
              .where((mode) => mode.name == data['estimator'])
              .firstOrNull ??
          PositionEstimationMode.normal,
      stationaryHold: data['stationaryHold'] == true,
      simpleTwoBeaconTracking: data['simpleTwoBeaconTracking'] == true,
      mode:
          PositioningMode.values
              .where((mode) => mode.name == data['mode'])
              .firstOrNull ??
          PositioningMode.normal,
      correctionValidation: Duration(
        milliseconds:
            validation is int && validation >= 1000 && validation <= 8000
            ? validation
            : 2400,
      ),
      correctionDisagreementMetres: _metres(
        data['correctionDisagreementMetres'],
        .75,
        5,
        1.5,
      ),
      correctionAgreementMetres: _metres(
        data['correctionAgreementMetres'],
        .2,
        1.5,
        .6,
      ),
      incrementInterval: Duration(
        milliseconds: interval is int && interval >= 50 && interval <= 500
            ? interval
            : 100,
      ),
    );
  }

  static double _metres(
    Object? value,
    double min,
    double max,
    double fallback,
  ) => value is num && value.isFinite && value >= min && value <= max
      ? value.toDouble()
      : fallback;

  PositioningOptions copyWith({
    bool? stepDetection,
    bool? stepUpdates,
    StepDirectionMode? direction,
    BleFilterMode? filter,
    Duration? incrementInterval,
    EstimatedDistanceMode? distanceFilter,
    PositionEstimationMode? estimator,
    bool? stationaryHold,
    bool? simpleTwoBeaconTracking,
    PositioningMode? mode,
    Duration? correctionValidation,
    double? correctionDisagreementMetres,
    double? correctionAgreementMetres,
  }) => PositioningOptions(
    stepDetection: stepDetection ?? this.stepDetection,
    stepUpdates: stepUpdates ?? this.stepUpdates,
    direction: direction ?? this.direction,
    filter: filter ?? this.filter,
    incrementInterval: incrementInterval ?? this.incrementInterval,
    distanceFilter: distanceFilter ?? this.distanceFilter,
    estimator: estimator ?? this.estimator,
    stationaryHold: stationaryHold ?? this.stationaryHold,
    simpleTwoBeaconTracking:
        simpleTwoBeaconTracking ?? this.simpleTwoBeaconTracking,
    mode: mode ?? this.mode,
    correctionValidation: correctionValidation ?? this.correctionValidation,
    correctionDisagreementMetres:
        correctionDisagreementMetres ?? this.correctionDisagreementMetres,
    correctionAgreementMetres:
        correctionAgreementMetres ?? this.correctionAgreementMetres,
  );

  Map<String, Object> toJson() => {
    'version': 1,
    'stepDetection': stepDetection,
    'stepUpdates': stepUpdates,
    'direction': direction.name,
    'filter': filter.name,
    'incrementMs': incrementInterval.inMilliseconds,
    'distanceFilter': distanceFilter.name,
    'estimator': estimator.name,
    'stationaryHold': stationaryHold,
    'simpleTwoBeaconTracking': simpleTwoBeaconTracking,
    'mode': mode.name,
    'correctionValidationMs': correctionValidation.inMilliseconds,
    'correctionDisagreementMetres': correctionDisagreementMetres,
    'correctionAgreementMetres': correctionAgreementMetres,
  };
}
