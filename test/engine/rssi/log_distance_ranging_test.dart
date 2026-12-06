import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/site_config.dart';
import 'package:way/engine/rssi/log_distance_ranging.dart';

void main() {
  test('the assigned 1 m reference yields exactly one metre', () {
    final model = LogDistanceRanging.fromCalibration(_calibration())!;

    expect(model.estimate(-60), (metres: 1.0, outsideCalibrationRange: false));
    expect(model.estimate(-80), (metres: 10.0, outsideCalibrationRange: false));
  });

  test('labels estimates beyond either measured bound', () {
    final model = LogDistanceRanging.fromCalibration(_calibration())!;

    expect(model.estimate(-40), (metres: 0.1, outsideCalibrationRange: true));
    expect(model.estimate(-100), (
      metres: 100.0,
      outsideCalibrationRange: true,
    ));
  });

  test('rejects missing and invalid calibration', () {
    expect(LogDistanceRanging.fromCalibration(null), isNull);
    expect(LogDistanceRanging.fromCalibration(_calibration(n: 0)), isNull);
    expect(
      LogDistanceRanging.fromCalibration(_calibration(n: double.nan)),
      isNull,
    );
  });

  test('does not publish nonfinite or underflowed ranges', () {
    final model = LogDistanceRanging.fromCalibration(_calibration(n: 0.001))!;

    expect(model.estimate(double.nan), isNull);
    expect(model.estimate(-100), isNull);
    expect(model.estimate(-40), isNull);
  });
}

LogDistanceCalibration _calibration({double n = 2}) => LogDistanceCalibration(
  version: 'synthetic-unit-test',
  phoneModel: 'Test receiver',
  validationReference: 'synthetic-unit-test-only',
  referenceRssiDbm: -60,
  pathLossExponent: n,
  minDistanceMeters: 1,
  maxDistanceMeters: 10,
  rssiNoiseDb: 2,
);
