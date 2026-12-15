import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/distance_calibration.dart';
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

  test('does not use very small exponents or invalid signal inputs', () {
    expect(LogDistanceRanging.fromCalibration(_calibration(n: .001)), isNull);
    expect(LogDistanceRanging.fromCalibration(_calibration(a: 60)), isNull);
    final model = LogDistanceRanging.fromCalibration(_calibration())!;
    expect(model.estimate(double.nan), isNull);
    expect(model.estimate(-128), isNull);
    expect(model.estimate(1), isNull);
    expect(model.isUsableRssi(-80), isTrue);
    expect(model.isUsableRssi(-85), isTrue);
    expect(model.isUsableRssi(-100), isFalse);
  });

  test('fixed B1 profiles reproduce reported extreme extrapolation but cannot range with it', () {
    for (final (mode, reading, expected) in [
      (DistanceCalibrationMode.original, -96.0, 221.66),
      (DistanceCalibrationMode.corrected, -95.0, 230.25),
    ]) {
      final model = LogDistanceRanging.fromCalibration(
        fixedDistanceCalibration(mode, '30:76:F5:60:21:9A'),
      )!;
      final diagnostic = model.estimate(reading)!;
      expect(diagnostic.metres, closeTo(expected, .005));
      expect(diagnostic.outsideCalibrationRange, isTrue);
      expect(model.isUsableRssi(reading), isFalse);
      expect(model.isUsableDistance(diagnostic.metres), isFalse);
      final atFive = model.predictRssiDbm(5)!;
      expect(model.estimate(atFive)?.metres, closeTo(5, 1e-9));
      expect(model.isUsableRssi(atFive), isTrue);
    }
  });

  test('two-point calculation validates inputs and metrics never change the equation', () {
    double twoPoint(double distance, double rssi) => calculateTwoPointExponent(
      referenceRssiDbm: -64.5,
      distanceMetres: distance,
      measuredRssiDbm: rssi,
    );
    expect(twoPoint(10, -84.5), closeTo(2, 1e-9));
    expect(() => twoPoint(1, -84.5), throwsFormatException);
    expect(() => twoPoint(double.infinity, -84.5), throwsFormatException);
    expect(() => twoPoint(5, -64), throwsFormatException);
    expect(() => twoPoint(10, -66), throwsFormatException);
    LogDistanceCalibration fit(double quality, double error) =>
        manualDistanceCalibration(
          referenceRssiDbm: -64.5,
          pathLossExponent: 2,
          rSquared: quality,
          rmseDb: error,
        );
    final strong = fit(.95, 1);
    final weak = fit(.2, 8);
    expect(weak.rssiNoiseDb, greaterThan(strong.rssiNoiseDb));
    expect(strong.rssiNoiseDb, greaterThanOrEqualTo(4));
    expect(
      LogDistanceRanging.fromCalibration(strong)?.estimate(-84.5),
      LogDistanceRanging.fromCalibration(weak)?.estimate(-84.5),
    );
    expect(() => fit(1.1, 3), throwsFormatException);
    expect(() => fit(.8, -1), throwsFormatException);
  });
}

LogDistanceCalibration _calibration({double n = 2, double a = -60}) =>
    LogDistanceCalibration(
      version: 'synthetic-unit-test',
      phoneModel: 'Test receiver',
      validationReference: 'synthetic-unit-test-only',
      referenceRssiDbm: a,
      pathLossExponent: n,
      minDistanceMeters: 1,
      maxDistanceMeters: 10,
      rssiNoiseDb: 2,
    );
