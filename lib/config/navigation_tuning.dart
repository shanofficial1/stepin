import '../engine/fusion/ble_reliability.dart';
import '../engine/fusion/sensor_fusion_service.dart';
import '../engine/rssi/rssi_filter.dart';

typedef TuningField = ({
  String key,
  String label,
  double initial,
  double min,
  double max,
  bool whole,
});

/// Submission defaults. Values are local to this installation.
final class NavigationTuning {
  const NavigationTuning({this.relaxed = true, this.values = const {}});

  final bool relaxed;
  final Map<String, double> values;

  static const fields = <TuningField>[
    (
      key: 'step',
      label: 'Step length (m)',
      initial: .5,
      min: .2,
      max: 1.2,
      whole: false,
    ),
    (
      key: 'window',
      label: 'RSSI median window',
      initial: 5,
      min: 3,
      max: 15,
      whole: true,
    ),
    (
      key: 'outlier',
      label: 'RSSI outlier threshold (robust deviations)',
      initial: 3,
      min: 1.5,
      max: 6,
      whole: false,
    ),
    (
      key: 'smoothing',
      label: 'Stationary RSSI smoothing (s)',
      initial: .85,
      min: .2,
      max: 3,
      whole: false,
    ),
    (
      key: 'slew',
      label: 'Maximum RSSI change (dB/s)',
      initial: 5,
      min: 1,
      max: 20,
      whole: false,
    ),
    (
      key: 'deadband',
      label: 'Stationary position deadband (m)',
      initial: .38,
      min: .12,
      max: 1,
      whole: false,
    ),
    (
      key: 'direction',
      label: 'Minimum direction confidence',
      initial: .52,
      min: .3,
      max: .9,
      whole: false,
    ),
    (
      key: 'speed',
      label: 'Maximum walking speed (m/s)',
      initial: 2.2,
      min: .6,
      max: 4,
      whole: false,
    ),
    (
      key: 'innovation',
      label: 'Large position change threshold (m)',
      initial: 1.5,
      min: .7,
      max: 5,
      whole: false,
    ),
    (
      key: 'validation',
      label: 'Jump and relocalization validation (s)',
      initial: 2.4,
      min: 1.5,
      max: 8,
      whole: false,
    ),
    (
      key: 'cooldown',
      label: 'Large correction cooldown (s)',
      initial: 4,
      min: 1,
      max: 15,
      whole: false,
    ),
    (
      key: 'stale',
      label: 'Beacon stale timeout (s)',
      initial: 2.2,
      min: .8,
      max: 6,
      whole: false,
    ),
    (
      key: 'lost',
      label: 'Beacon lost timeout (s)',
      initial: 5,
      min: 2,
      max: 15,
      whole: false,
    ),
    (
      key: 'update',
      label: 'Position update interval (ms)',
      initial: 200,
      min: 100,
      max: 600,
      whole: true,
    ),
    (
      key: 'animation',
      label: 'Marker animation duration (ms)',
      initial: 210,
      min: 80,
      max: 650,
      whole: true,
    ),
    (
      key: 'minZoom',
      label: 'Minimum map zoom',
      initial: .8,
      min: .5,
      max: 1,
      whole: false,
    ),
    (
      key: 'maxZoom',
      label: 'Maximum map zoom',
      initial: 4,
      min: 2,
      max: 8,
      whole: false,
    ),
  ];

  factory NavigationTuning.fromJson(Object? json) {
    if (json case {
      'version': 1,
      'relaxed': final bool relaxed,
      'values': final Map raw,
    }) {
      final values = <String, double>{};
      for (final field in fields) {
        final value = raw[field.key];
        if (value == null) continue;
        if (value is! num ||
            !value.isFinite ||
            value < field.min ||
            value > field.max ||
            (field.whole && value.round() != value)) {
          throw FormatException('Invalid value for ${field.label}');
        }
        values[field.key] = value.toDouble();
      }
      final settings = NavigationTuning(
        relaxed: relaxed,
        values: Map.unmodifiable(values),
      );
      if (settings['stale'] >= settings['lost']) {
        throw const FormatException(
          'The stale timeout must be shorter than the lost timeout.',
        );
      }
      return settings;
    }
    throw const FormatException('Invalid navigation settings');
  }

  Map<String, Object> toJson() => {
    'version': 1,
    'relaxed': relaxed,
    'values': values,
  };
  double operator [](String key) =>
      values[key] ?? fields.firstWhere((field) => field.key == key).initial;
  Duration _seconds(String key) =>
      Duration(milliseconds: (this[key] * 1000).round());
  Duration get updateInterval => Duration(milliseconds: this['update'].round());
  Duration get markerDuration =>
      Duration(milliseconds: this['animation'].round());
  Duration get staleTimeout => _seconds('stale');

  RssiFilterSettings get rssi => RssiFilterSettings(
    windowSize: this['window'].round(),
    hampelThreshold: this['outlier'],
    emaTimeConstant: _seconds('smoothing'),
    maximumDbPerSecond: this['slew'],
    deadbandDb: .35,
    rollingMedian: true,
    minimumShiftTime: const Duration(milliseconds: 350),
    freshnessWindow: _seconds('lost'),
  );

  BleReliabilitySettings get reliability =>
      BleReliabilitySettings(freshness: staleTimeout);

  FusionSettings get fusion => FusionSettings(
    stationaryDeadbandMeters: this['deadband'],
    minimumDirectionConfidence: this['direction'],
    radioFreshnessNanos: staleTimeout.inMicroseconds * 1000,
    radioOutageNanos: _seconds('lost').inMicroseconds * 1000,
    recoveryDurationNanos: _seconds('validation').inMicroseconds * 1000,
    recoveryCooldownNanos: _seconds('cooldown').inMicroseconds * 1000,
    innovationLimitMeters: this['innovation'],
    maximumSpeedMetersPerSecond: this['speed'],
    originQuality: .26,
    validateOrigin: true,
  );
}
