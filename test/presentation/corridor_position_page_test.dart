import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/ble_scan_controller.dart';
import 'package:way/app/corridor_position_controller.dart';
import 'package:way/app/way_app.dart';
import 'package:way/config/site_config.dart';
import 'package:way/engine/localization/corridor_fix_gate.dart';
import 'package:way/engine/localization/corridor_localizer.dart';
import 'package:way/infrastructure/ble/ble_scanner.dart';
import 'package:way/engine/pdr/beacon_direction.dart';
import 'package:way/infrastructure/navigation_store.dart';

import '../fixtures/corridor_localization_replay.dart';

void main() {
  late SiteConfig site;

  setUpAll(() async {
    site = await loadSyntheticCorridor();
  });

  testWidgets(
    'submission app holds the restored marker until repeated fresh BLE fixes',
    (tester) async {
      const channel = MethodChannel('com.way.indoornav.way/map_references');
      final scanner = _Scanner();
      final snapshot = PositionSnapshot(
        metres: 5,
        timestamp: DateTime.utc(2026, 12, 13),
        confidence: .7,
        direction: CorridorDirection.towardB3,
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'readPosition'
            ? jsonEncode(snapshot.toJson(site))
            : null,
      );
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await scanner.stream.close();
      });
      await tester.pumpWidget(
        WayApp(
          loadConfig: () async => site,
          bleScanner: scanner,
          navigationStore: const NavigationStore(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Last known position'), findsOneWidget);
      scanner.start();
      scanner.advertise(site, 9, atMicros: 1200000);
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.textContaining('Last known position'), findsOneWidget);
      for (var i = 1; i <= 5; i++) {
        scanner.advertise(site, 9, atMicros: 1200000 + i * 630000);
        await tester.pump(const Duration(milliseconds: 220));
      }
      expect(find.textContaining('Last known position'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'fresh BLE drives the map and diagnostics on the normal app path',
    (tester) async {
      final scanner = _Scanner();
      addTearDown(scanner.stream.close);
      await tester.pumpWidget(
        WayApp(loadConfig: () async => site, bleScanner: scanner),
      );
      await tester.pumpAndSettle();
      final floor = find.byKey(const Key('floor-plan-layer'));
      final marker = find.byKey(const Key('user-position-layer'));
      final entrances = find.byKey(const Key('destination-layer'));
      final staticPainter = tester.widget<CustomPaint>(floor).painter;
      expect(marker, paintsNothing);

      scanner.start();
      scanner.advertise(site, 10);
      await tester.pump(const Duration(milliseconds: 120));

      final before = _lastCircle(marker);
      final entrance = _lastCircle(entrances);
      expect(before.dx, closeTo(entrance.dx, 1e-6));
      expect(before.dy, lessThan(entrance.dy));
      expect(tester.widget<CustomPaint>(floor).painter, same(staticPainter));

      await tester.drag(
        find.byKey(const Key('corridor-map-gestures')),
        const Offset(28, 20),
      );
      await tester.pump();
      final pan = _lastCircle(marker) - before;
      expect(pan.distance, greaterThan(0));
      expect(
        (_lastCircle(entrances) - entrance - pan).distance,
        closeTo(0, 1e-6),
      );

      scanner.stream.add(const BleScanState(BleScanStatus.inactive, 5000000));
      await tester.pump();
      expect(find.textContaining('Last known position'), findsOneWidget);
      expect(
        marker,
        paints
          ..circle(radius: 8)
          ..circle(radius: 6, color: const Color(0xFF666E77)),
      );

      await tester.tap(find.byTooltip('Developer Tools'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Corridor Position'));
      await tester.pumpAndSettle();
      expect(find.text('Estimated corridor position'), findsOneWidget);
      expect(find.text('Accepted position'), findsOneWidget);
      expect(find.textContaining('since fix'), findsOneWidget);
      expect(find.text('No fresh calibrated readings'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('expires a fix during silence without another scan event', (
    tester,
  ) async {
    final scanner = _Scanner();
    final clock = _Clock();
    final ble = BleScanController(
      beacons: site.beacons,
      scanner: scanner,
      clock: clock,
    );
    final controller = CorridorPositionController(
      ble,
      localizer: CorridorLocalizer(site),
    );
    addTearDown(() async {
      controller.dispose();
      ble.dispose();
      await scanner.stream.close();
    });

    scanner.start();
    scanner.advertise(site, 10);
    await tester.pump(const Duration(milliseconds: 100));
    final accepted = controller.acceptedMeters.value;
    expect(accepted, closeTo(10, 0.4));
    expect(controller.heldAge.value, isNull);

    clock.elapsedMicroseconds = 6100000;
    await tester.pump(const Duration(seconds: 6));
    expect(
      controller.tracking.value.decision,
      CorridorFixDecision.evidenceHeld,
    );
    expect(controller.acceptedMeters.value, accepted);
    expect(controller.heldAge.value, const Duration(seconds: 6));

    // Cancels the age ticker immediately on inactivity.
    scanner.stream.add(const BleScanState(BleScanStatus.inactive, 8000000));
    await tester.pump();
  });
}

Offset _lastCircle(Finder layer) {
  final points = <Offset>[];
  expect(
    layer,
    paints..everything((method, args) {
      if (method == #drawCircle) points.add(args.first as Offset);
      return true;
    }),
  );
  return points.last;
}

class _Scanner implements BleScanner {
  final stream = StreamController<BleScanEvent>.broadcast(sync: true);

  void start() => stream.add(
    const BleScanState(
      BleScanStatus.scanning,
      1000000,
      startMicros: 1000000,
      session: 1,
    ),
  );

  void advertise(
    SiteConfig site,
    double positionMeters, {
    int atMicros = 1000100,
  }) {
    for (final beacon in site.beacons) {
      stream.add(
        BleAdvertisement(
          beaconId: beacon.id,
          rssiDbm: syntheticRssi(beacon, positionMeters).round(),
          timestampMicros: atMicros,
          session: 1,
        ),
      );
    }
  }

  @override
  Stream<BleScanEvent> events(BleBeaconFilter filter) => stream.stream;

  @override
  Future<void> perform(BleScanAction action) async {}
}

class _Clock extends Fake implements Stopwatch {
  @override
  int elapsedMicroseconds = 0;

  @override
  void start() {}

  @override
  void stop() {}
}
