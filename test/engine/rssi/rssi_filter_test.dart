import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/rssi/rssi_filter.dart';

void main() {
  test('rejects an isolated spike when the baseline MAD is zero', () {
    final filter = RssiFilter(RssiFilterSettings());
    seedBaseline(filter);

    expect(filter.add(-40, 300000), RssiSampleResult.outlier);
    expect(filter.valueAt(300000), (rssiDbm: -70.0, timestampMicros: 200000));
    expect(filter.add(-70, 400000), RssiSampleResult.accepted);
    expect(filter.valueAt(400000)?.rssiDbm, -70);
  });

  test('uses MAD to tolerate noise around a varying median', () {
    final filter = RssiFilter(RssiFilterSettings());
    filter.add(-80, 0);
    filter.add(-70, 100000);
    filter.add(-60, 200000);

    expect(filter.add(-55, 300000), RssiSampleResult.accepted);
    expect(filter.add(-10, 400000), RssiSampleResult.outlier);
  });

  test('rebaselines after a sustained, coherent shift', () {
    final filter = RssiFilter(RssiFilterSettings());
    seedBaseline(filter);

    expect(filter.add(-89, 300000), RssiSampleResult.outlier);
    expect(filter.add(-88, 400000), RssiSampleResult.outlier);
    expect(filter.valueAt(400000)?.rssiDbm, -70);
    expect(filter.add(-87, 500000), RssiSampleResult.accepted);
    expect(filter.valueAt(500000)?.rssiDbm, -88);
    expect(filter.add(-87, 600000), RssiSampleResult.accepted);
  });

  test('alternating or dispersed outliers cannot establish a baseline', () {
    final filter = RssiFilter(RssiFilterSettings());
    seedBaseline(filter);

    for (final (index, spike) in [-94, -41, -95, -84, -83].indexed) {
      expect(filter.add(spike, (index + 3) * 100000), RssiSampleResult.outlier);
    }
    expect(filter.valueAt(700000)?.rssiDbm, -70);
  });

  test('weights accepted samples by elapsed monotonic time', () {
    final filter = RssiFilter(
      RssiFilterSettings(emaTimeConstant: const Duration(seconds: 1)),
    );
    filter.add(-80, 0);
    filter.add(-77, 500000);
    final early = -80 + (1 - math.exp(-0.5)) * 3;
    expect(filter.valueAt(500000)?.rssiDbm, closeTo(early, 1e-12));

    filter.add(-76, 2000000);
    final later = early + (1 - math.exp(-1.5)) * (-76 - early);
    expect(filter.valueAt(2000000)?.rssiDbm, closeTo(later, 1e-12));
  });

  test('uses only the configured number of recent baseline samples', () {
    final filter = RssiFilter(RssiFilterSettings(windowSize: 3));
    seedBaseline(filter);
    for (final micros in [300000, 400000, 500000]) {
      expect(filter.add(-65, micros), RssiSampleResult.accepted);
    }

    expect(filter.add(-57, 600000), RssiSampleResult.outlier);
  });

  test('expires held results and reacquires after a gap', () {
    final filter = RssiFilter(RssiFilterSettings());
    seedBaseline(filter);
    expect(filter.add(-45, 4900000), RssiSampleResult.outlier);
    expect(filter.valueAt(5199999)?.rssiDbm, -70);
    expect(filter.valueAt(5200000), isNull);

    expect(filter.add(-98, 5300000), RssiSampleResult.accepted);
    expect(filter.valueAt(5300000)?.rssiDbm, -98);
  });

  test('invalid and out-of-order input does not change history', () {
    final filter = RssiFilter(RssiFilterSettings());
    seedBaseline(filter);
    expect(filter.add(-80, 200000), RssiSampleResult.invalid);
    expect(filter.add(-80, 50), RssiSampleResult.invalid);
    expect(filter.add(127, 300000), RssiSampleResult.invalid);
    expect(filter.add(-128, 400000), RssiSampleResult.invalid);
    expect(filter.valueAt(400000), (rssiDbm: -70.0, timestampMicros: 200000));
  });
}

void seedBaseline(RssiFilter filter) {
  filter.add(-70, 0);
  filter.add(-70, 100000);
  filter.add(-70, 200000);
}
