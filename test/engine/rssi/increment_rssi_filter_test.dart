import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/rssi/increment_rssi_filter.dart';

void main() {
  for (final (limit, expected) in [
    (.5, [-40.0, -40.5, -41.0, -41.5, -42.0, -42.5]),
    (1.0, [-40.0, -41.0, -42.0, -43.0, -44.0, -45.0]),
  ]) {
    test(
      '$limit dB mode changes once per 100 ms regardless of advertisement count',
      () {
        final filter = IncrementRssiFilter(
          limitDb: limit,
          interval: const Duration(milliseconds: 100),
          freshness: const Duration(milliseconds: 500),
        );
        final raw = [-40, -45, -46, -47, -45, -45];
        expect(filter.offer(raw.first, 0)?.rssiDbm, expected.first);
        for (var i = 1; i < raw.length; i++) {
          final now = i * 100000;
          expect(filter.offer(-60, now - 2000), isNull);
          expect(filter.offer(raw[i], now - 1000), isNull);
          expect(filter.tick(now - 1), isNull);
          final filtered = filter.tick(now)!;
          expect(filtered.rssiDbm, expected[i]);
          expect(filtered.timestampMicros, now - 1000);
          expect(filter.lastIncrement, -limit);
          expect(filter.tick(now + 1000), isNull);
        }
        expect(filter.offer(-42, 590000), isNull);
        expect(filter.tick(600000)?.rssiDbm, expected.last + limit);
        for (var i = 7; i <= 9; i++) {
          filter.tick(i * 100000);
        }
        expect(filter.valueAt(900000)?.rssiDbm, -42);
        expect(filter.tick(1100000), isNull);
        expect(filter.valueAt(1100000), isNull);
        expect(filter.offer(-78, 1200000)?.rssiDbm, -78);
        expect(filter.lastIncrement, isNull);
      },
    );
  }
}
