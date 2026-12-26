import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/way_app.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/positioning_options.dart';
import 'package:way/config/site_config.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/infrastructure/ble/ble_scanner.dart';
import 'package:way/infrastructure/distance_calibration_store.dart';
import 'package:way/infrastructure/floor_plan_reference_store.dart';
import 'package:way/infrastructure/motion/motion_source.dart';
import 'package:way/infrastructure/navigation_store.dart';
import 'package:way/engine/pdr/beacon_direction.dart';
import 'package:way/presentation/map/corridor_map.dart';
import 'package:way/presentation/map/map_home.dart';

const _channel = MethodChannel('com.way.indoornav.way/map_references');
const _marker = Key('user-position-layer');

// Test-only points on the exported floor plan. Production coordinates must
// come from the inspector or a surveyed deployment.
const _savedAlignment = {
  'siteId': 'way-first-floor',
  'siteVersion': '1',
  'alignment': {
    'coordinateSpace': 'svgMillimeters',
    'startMm': [6150, 5100],
    'endMm': [6150, 24300],
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SiteConfig building;
  setUpAll(() async => building = (await loadBundledSiteConfig(rootBundle))!);

  Future<_Scanner> launch(
    WidgetTester tester, {
    Map<String, Object>? savedAlignment,
    Stream<MotionEvent>? motion,
    PositionSnapshot? savedPosition,
    PositioningOptions? options,
  }) async {
    final scanner = _Scanner();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'read' && savedAlignment != null) {
        return jsonEncode(savedAlignment);
      }
      if (call.method == 'readPosition' && savedPosition != null) {
        return jsonEncode(savedPosition.toJson(building));
      }
      if (call.method == 'readPositioningOptions' && options != null) {
        return jsonEncode(options.toJson());
      }
      return null;
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_channel, null);
      await scanner.controller.close();
    });
    await tester.pumpWidget(
      WayApp(
        loadConfig: () => const FloorPlanReferenceStore().restore(building),
        bleScanner: scanner,
        motionEvents: motion == null ? null : () => motion,
        navigationStore: const NavigationStore(),
        calibrationStore: const DistanceCalibrationStore(),
      ),
    );
    await tester.pumpAndSettle();
    scanner.start();
    await tester.pump();
    return scanner;
  }

  testWidgets(
    'expires the startup marker in three seconds and shows a later live fix',
    (tester) async {
      final snapshot = PositionSnapshot(
        metres: 9,
        timestamp: DateTime.utc(2026, 12, 13),
        confidence: .5,
        direction: CorridorDirection.uncertain,
      );
      final scanner = await launch(
        tester,
        savedAlignment: _savedAlignment,
        savedPosition: snapshot,
      );
      expect(find.textContaining('Last known position'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 2600));
      expect(find.textContaining('Last known position'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 410));
      expect(find.byKey(_marker), paintsNothing);
      expect(find.text('Waiting for fresh BLE readings'), findsOneWidget);
      for (var i = 0; i <= 5; ++i) {
        scanner.round(4400000 + i * 630000, {'B3': -53});
        await tester.pump(const Duration(milliseconds: 220));
        expect(find.textContaining('Last known position'), findsNothing);
      }
      expect(
        find.byKey(_marker),
        paints
          ..circle(radius: 8)
          ..circle(radius: 6, color: const Color(0xFF1968BF)),
      );
      scanner.controller.add(
        const BleScanState(BleScanStatus.inactive, 8000000),
      );
      await tester.pump();
      scanner.start(session: 2, timestamp: 9000000);
      await tester.pump();
      expect(find.textContaining('Last known position'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(_marker), paintsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'restores confirmed alignment and plots a stationary BLE fix even with IMU unavailable',
    (tester) async {
      final motion = StreamController<MotionEvent>(sync: true);
      addTearDown(motion.close);
      final scanner = await launch(
        tester,
        savedAlignment: _savedAlignment,
        motion: motion.stream,
      );
      motion.add(const MotionState(1000000000, sensors: {}, device: {}));
      expect(find.text('Map alignment pending'), findsNothing);
      expect(find.byKey(_marker), paintsNothing);
      scanner.round(1200000, {'B1': -82, 'B2': -84, 'B3': -71});
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Confirming BLE position'), findsOneWidget);
      expect(find.byKey(_marker), paintsNothing);
      for (var i = 1; i <= 5; i++) {
        scanner.round(1200000 + i * 630000, {'B1': -82, 'B2': -84, 'B3': -71});
        await tester.pump(const Duration(milliseconds: 220));
      }
      expect(
        find.byKey(_marker),
        paints
          ..circle(radius: 8)
          ..circle(radius: 6, color: const Color(0xFF1968BF)),
      );
      expect(find.text('Confirming BLE position'), findsNothing);
      expect(find.text('Map alignment pending'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Simple restores a marker and keeps a room route through fallback, complete loss and recovery',
    (tester) async {
      final scanner = await launch(
        tester,
        savedAlignment: _savedAlignment,
        savedPosition: PositionSnapshot(
          metres: 2,
          timestamp: DateTime.utc(2026, 12, 14),
          confidence: .6,
          direction: CorridorDirection.uncertain,
        ),
        options: const PositioningOptions(
          simpleTwoBeaconTracking: true,
          filter: BleFilterMode.raw,
          estimator: PositionEstimationMode.nearestBeacon,
          distanceFilter: EstimatedDistanceMode.oneMetre,
          mode: PositioningMode.stepPriority,
          stationaryHold: true,
        ),
      );
      double? position() => tester
          .widget<CorridorMap>(find.byType(CorridorMap))
          .reliablePositionMeters
          ?.value;
      expect(position(), 2);
      await tester.pump(const Duration(seconds: 4));
      expect(position(), 2);
      expect(find.text('Position signal reduced'), findsOneWidget);
      expect(find.textContaining('Last known position'), findsNothing);
      scanner.round(4400000, {'B2': -79, 'B3': -63});
      await tester.pump(const Duration(milliseconds: 220));
      expect(position(), 2);
      await tester.pump(const Duration(milliseconds: 500));
      expect(position(), 2.5);
      await tester.tap(find.text('Search rooms'));
      await tester.pumpAndSettle();
      final name = building.destinations
          .firstWhere((room) => room.id == 'area_fdie1ku0vb')
          .name;
      await tester.enterText(find.byType(TextField), name);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, name));
      await tester.pumpAndSettle();
      final route = tester
          .widget<CorridorMap>(find.byType(CorridorMap))
          .route!
          .value;
      expect(route, isNotNull);
      expect(find.textContaining('m remaining'), findsOneWidget);

      scanner.round(8200000, {'B2': -80});
      await tester.pump(const Duration(milliseconds: 220));
      final beforeFallbackTick = position()!;
      await tester.pump(const Duration(milliseconds: 500));
      expect(position(), closeTo(beforeFallbackTick + .5, 1e-9));
      final home = tester.widget<MapHome>(find.byType(MapHome));
      expect(home.navigationFix?.value.held, isFalse);
      expect(home.navigationFix?.value.radioNanos, isNull);
      expect(find.text('Position signal reduced'), findsOneWidget);
      final updatedRoute = tester
          .widget<CorridorMap>(find.byType(CorridorMap))
          .route!
          .value!;
      expect(updatedRoute.originMetres, position());
      expect(updatedRoute.remainingMetres, lessThan(route!.remainingMetres));

      // The last usable range ages out without changing scanner availability.
      scanner.round(12200000, {'B2': -120});
      await tester.pump(const Duration(milliseconds: 220));
      final beforeHold = position()!;
      await tester.pump(const Duration(seconds: 4));
      expect(position(), beforeHold);
      expect(find.byKey(_marker), paintsExactlyCountTimes(#drawCircle, 2));
      expect(find.text('Position signal reduced'), findsOneWidget);
      expect(find.text('Destination Reached'), findsNothing);
      expect(
        tester.widget<CorridorMap>(find.byType(CorridorMap)).route?.value,
        isNotNull,
      );
      scanner.round(16600000, {'B2': -79, 'B3': -63});
      await tester.pump(const Duration(milliseconds: 220));
      final beforeRecovery = position()!;
      await tester.pump(const Duration(milliseconds: 500));
      expect(position(), closeTo(beforeRecovery + .5, 1e-9));
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Positioning'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Simple Two-Beacon Tracking'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      final mapHome = tester.widget<MapHome>(find.byType(MapHome));
      expect(mapHome.positioningOptions?.value.usesStepPriority, isTrue);
      expect(mapHome.positioningOptions?.value.stationaryHold, isTrue);
      expect(
        mapHome.scanner?.positionEstimator,
        PositionEstimationMode.nearestBeacon,
      );
      expect(
        mapHome.scanner?.distanceFilterMode,
        EstimatedDistanceMode.oneMetre,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Simple retains the saved marker when Bluetooth is disabled', (
    tester,
  ) async {
    final scanner = await launch(
      tester,
      savedAlignment: _savedAlignment,
      savedPosition: PositionSnapshot(
        metres: 4,
        timestamp: DateTime.utc(2026, 12, 14),
        confidence: .6,
        direction: CorridorDirection.uncertain,
      ),
      options: const PositioningOptions(simpleTwoBeaconTracking: true),
    );
    scanner.controller.add(
      const BleScanState(BleScanStatus.bluetoothOff, 2300000),
    );
    await tester.pump(const Duration(seconds: 4));
    expect(find.byKey(_marker), paintsExactlyCountTimes(#drawCircle, 2));
    expect(find.textContaining('Bluetooth is off'), findsWidgets);
    expect(find.text('Position signal reduced'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'heading from the foreground motion subscription works while BLE is unavailable',
    (tester) async {
      final motion = StreamController<MotionEvent>(sync: true);
      addTearDown(motion.close);
      final scanner = await launch(tester, motion: motion.stream);
      scanner.controller.add(
        const BleScanState(BleScanStatus.inactive, 2000000),
      );
      motion.add(
        const MotionState(
          2100000000,
          session: 7,
          sensors: {
            MotionSensor.rotationVector: SensorAvailability.missing,
            MotionSensor.accelerometer: SensorAvailability.streaming,
            MotionSensor.magnetometer: SensorAvailability.streaming,
          },
          device: {},
        ),
      );
      final heading = tester
          .widget<MapHome>(find.byType(MapHome))
          .phoneHeading!;
      expect(heading.value, isNull);
      motion.add(
        const MotionBatch(2130000000, 7, [
          MotionSample(MotionSensor.accelerometer, 2110000000, [0, 0, 9.8]),
          MotionSample(MotionSensor.magnetometer, 2120000000, [
            -40,
            0,
            0,
          ], accuracy: 3),
        ]),
      );
      expect(heading.value, closeTo(90, 1e-9));
      motion.add(const MotionState(2140000000, sensors: {}, device: {}));
      expect(heading.value, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Simple acquisition waits for a pair and moves across a new pair without jumping',
    (tester) async {
      final scanner = await launch(
        tester,
        savedAlignment: _savedAlignment,
        options: const PositioningOptions(
          simpleTwoBeaconTracking: true,
          filter: BleFilterMode.raw,
        ),
      );
      double? position() => tester
          .widget<CorridorMap>(find.byType(CorridorMap))
          .reliablePositionMeters
          ?.value;
      expect(position(), isNull);
      scanner.round(1210000, {'B1': -81});
      await tester.pump(const Duration(milliseconds: 220));
      expect(position(), isNull);
      scanner.round(1590000, {'B1': -81, 'B2': -84});
      await tester.pump(const Duration(milliseconds: 220));
      final origin = position()!;
      expect(origin, lessThan(9.6));
      scanner.round(4360000, {'B2': -84, 'B3': -55});
      await tester.pump(const Duration(milliseconds: 220));
      final immediate = position()!;
      expect(immediate, inInclusiveRange(origin, origin + .5));
      await tester.pump(const Duration(milliseconds: 500));
      expect(position(), closeTo(immediate + .5, 1e-9));
      expect(position(), lessThan(9.6));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'keeps a mirrored B2 fix off the map and accepts unique geometry from B3',
    (tester) async {
      final scanner = await launch(tester);
      for (var i = 0; i <= 5; i++) {
        scanner.round(1200000 + i * 630000, {'B2': -75});
        await tester.pump(const Duration(milliseconds: 220));
      }
      expect(find.text('BLE position is ambiguous'), findsOneWidget);
      expect(find.byKey(const Key('corridor-position-marker')), findsNothing);
      for (var i = 0; i <= 5; i++) {
        // Begin after the B2 packets have expired in the localizer.
        scanner.round(6900000 + i * 630000, {'B3': -53});
        await tester.pump(const Duration(milliseconds: 220));
      }
      expect(find.text('Map alignment pending'), findsOneWidget);
      expect(find.byTooltip('Align map'), findsOneWidget);
      expect(find.textContaining('m from B1'), findsOneWidget);
      expect(find.byKey(const Key('corridor-position-marker')), findsOneWidget);
      expect(find.byKey(_marker), paintsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

class _Scanner implements BleScanner {
  final controller = StreamController<BleScanEvent>.broadcast(sync: true);

  @override
  Stream<BleScanEvent> events(BleBeaconFilter filter) => controller.stream;

  @override
  Future<void> perform(BleScanAction action) async {}

  void start({int session = 1, int timestamp = 1000000}) => controller.add(
    BleScanState(
      BleScanStatus.scanning,
      timestamp,
      session: session,
      startMicros: timestamp,
    ),
  );

  void round(int timestamp, Map<String, int> readings) {
    for (final entry in readings.entries) {
      controller.add(
        BleAdvertisement(
          beaconId: entry.key,
          rssiDbm: entry.value,
          timestampMicros: timestamp,
          session: 1,
        ),
      );
    }
  }
}
