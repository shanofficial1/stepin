import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/fusion/sensor_fusion_service.dart';

import 'sensor_fusion_service_test.dart' show filter, ms, radio, step;

void main() {
  test('compares three positioning baselines on one deterministic session', () {
    final service = filter();
    radio(service, 4, 0);
    const stationaryJitter = [0.28, -0.25, 0.12, -0.20, 0.23, -0.34];
    final times = <int>[];
    var stationaryDrift = 0.0;
    var bleDrift = 0.0;
    for (var i = 0; i < stationaryJitter.length; i++) {
      final z = 4 + stationaryJitter[i];
      final watch = Stopwatch()..start();
      radio(service, z, (i + 1) * 620, motion: FusionMotion.stationary);
      times.add(watch.elapsedMicroseconds);
      stationaryDrift = math.max(
        stationaryDrift,
        (service.displayedMetres! - 4).abs(),
      );
      bleDrift = math.max(bleDrift, (z - 4).abs());
    }
    var bleError = 0.0;
    var pdrError = 0.0;
    var fusedError = 0.0;
    var pdr = 4.0;
    for (var i = 1; i <= 12; i++) {
      final time = 4000 + i * 680;
      final trueMetres = 4 + i * 0.62;
      final z =
          trueMetres +
          (i == 7 ? 4.0 : stationaryJitter[i % stationaryJitter.length]);
      const pdrLength = 0.53;
      pdr += pdrLength;
      final watch = Stopwatch()..start();
      service.predict(step(time, length: pdrLength));
      times.add(watch.elapsedMicroseconds);
      watch.reset();
      radio(service, z, time + 110, motion: FusionMotion.walking);
      times.add(watch.elapsedMicroseconds);
      bleError += (z - trueMetres).abs();
      pdrError += (pdr - trueMetres).abs();
      fusedError += (service.displayedMetres! - trueMetres).abs();
    }
    times.sort();
    final p95 = times[(times.length * 0.95).ceil() - 1];

    final recovery = filter();
    radio(recovery, 3, 0);
    for (var i = 0; i < 3; i++) {
      radio(recovery, 8, 600 + 650 * i);
    }
    expect(recovery.decision, FusionDecision.recovered);
    final latency = (recovery.lastDisplayNanos! - 600 * ms) ~/ ms;
    // ignore: avoid_print
    print(
      'Synthetic fusion replay: walking MAE BLE ${(bleError / 12).toStringAsFixed(3)} m, '
      'PDR ${(pdrError / 12).toStringAsFixed(3)} m, fused ${(fusedError / 12).toStringAsFixed(3)} m; '
      'stationary drift BLE ${bleDrift.toStringAsFixed(3)} m, fused ${stationaryDrift.toStringAsFixed(3)} m; '
      'recovery $latency ms; scalar update p95 $p95 µs',
    );
    expect(fusedError, lessThan(bleError));
    expect(fusedError, lessThan(pdrError));
    expect(stationaryDrift, 0);
    expect(latency, 1300);
  });
}
