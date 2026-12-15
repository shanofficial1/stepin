import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/navigation_tuning.dart';
import 'package:way/domain/path_segment.dart';
import 'package:way/engine/fusion/sensor_fusion_service.dart';
import 'package:way/engine/motion/relaxed_step_detector.dart';
import 'package:way/engine/pdr/beacon_direction.dart';
import 'package:way/engine/rssi/rssi_filter.dart';
import 'package:way/infrastructure/navigation_store.dart';

final _path = StraightCorridor(
  id: 'corridor',
  start: (x: 0, y: 0),
  end: (x: 19.2, y: 0),
);
const _second = 1000000000;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('stationary noise stays quiet and isolated pulses count once at three paces', () {
    for (final interval in [380, 540, 850]) {
      for (final count in [0, 1, 2]) {
        for (final across in [false, true]) {
          final detector = RelaxedAdaptiveStepDetector();
          for (var ms = 0; ms < 2600; ms += 10) {
            var signal = 0.0;
            for (var step = 0; step < count; step++) {
              final onset = 420 + interval * step;
              final phase = (ms - onset) / (interval * .72);
              if (phase >= 0 && phase < 1) {
                signal += 2.10 * math.sin(phase * math.pi * 2);
              }
            }
            final noise = .035 * math.sin(ms * .89);
            detector.add(
              ms * 1000000,
              vertical: noise + (across ? .18 * signal : signal),
              horizontal: 3.5 + (across ? 1.6 * signal : signal * .7),
              angularSpeedSquared: 30,
            );
          }
          expect(
            detector.acceptedCount,
            count,
            reason: 'interval $interval horizontal $across',
          );
        }
      }
    }
  });

  test('sustained RSSI level recovers without a jump and a second beacon stays independent', () {
    final settings = const NavigationTuning().rssi;
    final first = RssiFilter(settings), second = RssiFilter(settings);
    for (var i = 0; i < 5; i++) {
      first.add(-70, i * 200000);
      second.add(-85, i * 200000);
    }
    expect(first.add(-43, 1000000), RssiSampleResult.outlier);
    expect(first.valueAt(1000000)?.rssiDbm, -70);
    for (var i = 6; i < 22; i++) {
      final time = i * 200000;
      final old = first.valueAt(time)!;
      first.add(-84, i * 200000);
      final current = first.valueAt(i * 200000)!.rssiDbm;
      expect(
        current,
        inInclusiveRange(
          old.rssiDbm - 5e-6 * (time - old.timestampMicros),
          old.rssiDbm,
        ),
      );
    }
    expect(first.valueAt(4200000)!.rssiDbm, lessThan(-78));
    expect(second.valueAt(4200000)?.rssiDbm, -85);
  });

  test('restores a held marker, requires fresh stable BLE and validates a later jump', () {
    final service = SensorFusionService(
      _path,
      settings: const NavigationTuning().fusion,
    );
    service.restoreLastKnown(4, _second);
    service.start(_second);
    FusionDecision fix(
      double fromStart,
      double metres, {
      double reliability = .8,
    }) {
      final time = (fromStart * _second).round();
      return service.observe((
        metres: metres,
        variance: .13,
        reliability: reliability,
        oldestNanos: time - 20000000,
        newestNanos: time,
      ), nowNanos: time);
    }

    expect(service.held, isTrue);
    expect(service.positionMetres, isNull);
    expect(fix(1.2, 4.15), FusionDecision.recoveryPending);
    service.tick(4 * _second);
    expect(service.positionMetres, isNull);
    for (final time in [1.8, 2.4, 3.0, 3.6]) {
      fix(time, 4.1);
    }
    expect(service.positionMetres, 4);
    expect(service.held, isFalse);
    fix(8, 12);
    expect(service.displayedMetres, 4);
    expect(service.pendingCorrectionMetres, 12);
    fix(8.6, 7);
    expect(service.pendingCorrectionMetres, 7);
    fix(9.2, 12);
    for (final time in [9.8, 10.4, 11.0]) {
      expect(fix(time, 12), isNot(FusionDecision.recovered));
      expect(service.displayedMetres, 4);
    }
    expect(fix(11.6, 12), FusionDecision.recovered);
    expect(service.displayedMetres, 12);
    expect(service.pendingCorrectionMetres, isNull);
    expect(fix(12.2, 3), isNot(FusionDecision.recovered));
    expect(service.displayedMetres, 12);
  });

  test('establishes a displayable origin without inflating uncertainty from earlier confirming rounds', () {
    final service = SensorFusionService(
      _path,
      settings: const NavigationTuning().fusion,
    );
    service.start(_second);
    FusionDecision observeAt(int i, double variance) {
      final time = _second + i * 650000000;
      return service.observe((
        metres: 6,
        variance: variance,
        reliability: .42,
        oldestNanos: time,
        newestNanos: time,
      ), nowNanos: time);
    }

    expect(observeAt(0, 7), FusionDecision.weakRadio);
    for (var i = 1; i < 5; i++) {
      expect(observeAt(i, 4), FusionDecision.recoveryPending);
      expect(service.displayedMetres, isNull);
    }
    expect(observeAt(5, 4), FusionDecision.initialized);
    expect(service.displayedMetres, 6);
    expect(service.uncertainty, 2);
    expect(service.held, isFalse);
  });

  test('beacon geometry keeps direction past the midpoint and ignores one conflicting round', () async {
    final site = (await loadBundledSiteConfig(rootBundle))!;
    final trend = BeaconDirection(site, deadband: .35, phoneHeight: 1.3);
    void add(double metres, int second, {bool corruptMiddle = false}) =>
        trend.observe(metres, second * _second, {
          for (final beacon in site.beacons)
            beacon.id: (
              distance: corruptMiddle && beacon.id == 'B2'
                  ? .2
                  : math.sqrt(math.pow(metres - beacon.position.x, 2) + 1),
              weight: .9,
              timestampNanos: second * _second,
            ),
        });
    add(8.1, 1);
    add(9.1, 2);
    expect(trend.at(2 * _second)?.direction, CorridorDirection.towardB3);
    add(10.1, 3);
    add(11.1, 4, corruptMiddle: true);
    expect(trend.at(4 * _second)?.direction, CorridorDirection.towardB3);
    expect(trend.at(8 * _second), isNull);
  });

  test(
    'local snapshot is validated against the loaded building on restart',
    () async {
      final site = (await loadBundledSiteConfig(rootBundle))!;
      const channel = MethodChannel('com.way.indoornav.way/map_references');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? payload;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'writePosition') {
          payload = call.arguments as String;
          return null;
        }
        return payload;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const store = NavigationStore();
      await store.savePosition(
        site,
        PositionSnapshot(
          metres: 9.6,
          timestamp: DateTime.utc(2026, 12, 13),
          confidence: .72,
          direction: CorridorDirection.towardB3,
          beacons: const {
            'B1': {'rawRssi': -85},
          },
        ),
      );
      final restored = await const NavigationStore().loadPosition(site);
      expect(restored?.metres, 9.6);
      expect(restored?.direction, CorridorDirection.towardB3);
      payload = payload!.replaceFirst(site.siteVersion, '9999');
      expect(await store.loadPosition(site), isNull);
    },
  );
}
