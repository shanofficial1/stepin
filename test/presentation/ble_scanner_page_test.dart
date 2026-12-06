import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/way_app.dart';
import 'package:way/config/site_config_parser.dart';
import 'package:way/infrastructure/ble/ble_scanner.dart';

void main() {
  late String fixture;
  setUpAll(() async {
    fixture = await File('test/fixtures/synthetic_site.json').readAsString();
  });

  Future<void> openScanner(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Developer Tools'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('BLE Scanner'));
    await tester.pumpAndSettle();
  }

  testWidgets('scanner shows recovery actions for permissions and Bluetooth', (
    tester,
  ) async {
    final scanner = _Scanner();
    addTearDown(scanner.stream.close);
    await tester.pumpWidget(
      WayApp(
        loadConfig: () async => parseSiteConfig(fixture),
        bleScanner: scanner,
      ),
    );
    await tester.pumpAndSettle();
    await openScanner(tester);

    scanner.stream.add(
      const BleScanState(BleScanStatus.permissionRequired, 100),
    );
    await tester.pump();
    expect(find.text('Waiting for signal'), findsNWidgets(2));
    await tester.tap(find.text('Grant permissions'));
    await tester.tap(find.text('App settings'));
    expect(scanner.actions, [
      BleScanAction.requestPermissions,
      BleScanAction.appSettings,
    ]);

    scanner.stream.add(const BleScanState(BleScanStatus.bluetoothOff, 101));
    await tester.pump();
    expect(find.text('Bluetooth is off'), findsOneWidget);
    await tester.tap(find.text('Bluetooth settings'));
    expect(scanner.actions.last, BleScanAction.bluetoothSettings);

    scanner.stream.add(const BleScanState(BleScanStatus.locationOff, 102));
    await tester.pump();
    await tester.tap(find.text('Location settings'));
    expect(scanner.actions.last, BleScanAction.locationSettings);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'raw updates stay off the map and diagnostics show stale on pause',
    (tester) async {
      final scanner = _Scanner();
      addTearDown(scanner.stream.close);
      await tester.pumpWidget(
        WayApp(
          loadConfig: () async => parseSiteConfig(fixture),
          bleScanner: scanner,
        ),
      );
      await tester.pumpAndSettle();
      final floor = find.byKey(const Key('floor-plan-layer'));
      final marker = find.byKey(const Key('position-and-route-layer'));
      final floorPainter = tester.widget<CustomPaint>(floor).painter;
      final markerPainter = tester.widget<CustomPaint>(marker).painter;
      scanner.stream.add(
        const BleScanState(
          BleScanStatus.scanning,
          1000,
          startMicros: 1000,
          session: 1,
        ),
      );
      scanner.stream.add(
        const BleAdvertisement(
          beaconId: 'synthetic-beacon-a',
          rssiDbm: -64,
          timestampMicros: 1001,
          session: 1,
        ),
      );
      await tester.pump();

      expect(tester.widget<CustomPaint>(floor).painter, same(floorPainter));
      expect(tester.widget<CustomPaint>(marker).painter, same(markerPainter));
      expect(marker, paintsNothing);
      expect(find.text('Current position unavailable'), findsOneWidget);
      expect(find.textContaining('dBm'), findsNothing);
      await openScanner(tester);
      expect(find.text('synthetic-beacon-a'), findsOneWidget);
      expect(
        find.textContaining(RegExp(r'Raw RSSI -64 dBm · \d+s ago · Fresh')),
        findsOneWidget,
      );
      expect(find.text('Filtered RSSI -64.0 dBm'), findsOneWidget);
      expect(find.text('Estimated distance 1.58 m'), findsOneWidget);
      expect(find.text('Waiting for signal'), findsOneWidget);

      scanner.stream.add(const BleScanState(BleScanStatus.inactive, 1120));
      await tester.pump();
      expect(
        find.textContaining(RegExp(r'Raw RSSI -64 dBm · \d+s ago · Stale')),
        findsOneWidget,
      );
      expect(find.text('Filtered RSSI -64.0 dBm'), findsNothing);
      expect(find.text('Estimated distance 1.58 m'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('shows out-of-range and calibration-needed states with RSSI', (
    tester,
  ) async {
    final scanner = _Scanner();
    addTearDown(scanner.stream.close);
    await tester.pumpWidget(
      WayApp(
        loadConfig: () async => parseSiteConfig(
          fixture.replaceFirst(
            '"pathLossExponent": 1.5',
            '"pathLossExponent": 0',
          ),
        ),
        bleScanner: scanner,
      ),
    );
    await tester.pumpAndSettle();
    scanner.stream.add(
      const BleScanState(
        BleScanStatus.scanning,
        1000,
        startMicros: 1000,
        session: 1,
      ),
    );
    for (final (id, rssi) in [
      ('synthetic-beacon-a', -40),
      ('synthetic-beacon-b', -50),
    ]) {
      scanner.stream.add(
        BleAdvertisement(
          beaconId: id,
          rssiDbm: rssi,
          timestampMicros: 1001,
          session: 1,
        ),
      );
    }
    await openScanner(tester);

    expect(find.text('Estimated distance 0.10 m'), findsOneWidget);
    expect(find.text('Outside measured calibration range'), findsOneWidget);
    expect(find.text('Calibration needed'), findsOneWidget);
    expect(find.textContaining('Raw RSSI -50 dBm'), findsOneWidget);
    expect(find.text('Filtered RSSI -50.0 dBm'), findsOneWidget);
    expect(find.textContaining('Estimated distance '), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _Scanner implements BleScanner {
  final stream = StreamController<BleScanEvent>.broadcast(sync: true);
  final actions = <BleScanAction>[];

  @override
  Stream<BleScanEvent> events(BleBeaconFilter filter) => stream.stream;

  @override
  Future<void> perform(BleScanAction action) async => actions.add(action);
}
