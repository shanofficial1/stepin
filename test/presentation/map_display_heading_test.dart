import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/ble_scan_controller.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/map_display_settings.dart';
import 'package:way/config/site_config.dart';
import 'package:way/config/site_config_parser.dart';
import 'package:way/engine/motion/motion_processor.dart';
import 'package:way/engine/motion/phone_heading.dart';
import 'package:way/infrastructure/navigation_store.dart';
import 'package:way/presentation/developer/developer_tools.dart';
import 'package:way/presentation/developer/heading_alignment_page.dart';
import 'package:way/presentation/map/corridor_map.dart';
import 'package:way/presentation/settings/map_display_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SiteConfig aligned;
  setUpAll(() async {
    final site = (await loadBundledSiteConfig(rootBundle))!;
    aligned = applyFloorPlanReferences(
      site,
      const FloorPlanReferences(
        start: (x: 6150, y: 5100),
        end: (x: 6150, y: 24300),
      ),
    );
  });

  test('rotation vector supplies a tilt-compensated bearing and crosses north smoothly', () {
    MotionSample azimuth(double degrees, int timestamp, {int accuracy = 3}) {
      final half = -degrees * math.pi / 360;
      return MotionSample(MotionSensor.rotationVector, timestamp, [
        0,
        0,
        math.sin(half),
        math.cos(half),
      ], accuracy: accuracy);
    }

    final halfTilt = math.pi / 8;
    expect(
      phoneAzimuth(
        MotionSample(MotionSensor.rotationVector, 0, [
          math.sin(halfTilt),
          0,
          0,
          math.cos(halfTilt),
        ], accuracy: 3),
      ),
      closeTo(0, 1e-8),
    );
    expect(phoneAzimuth(azimuth(90, 0)), closeTo(90, 1e-8));
    final filter = PhoneHeadingFilter()
      ..add(azimuth(359, 0))
      ..add(azimuth(1, 70000000));
    expect(math.min(filter.degrees!, 360 - filter.degrees!), lessThan(1));
    filter.add(azimuth(90, 140000000, accuracy: 1));
    expect(filter.degrees, isNull);
  });

  test('magnetic fallback needs fresh valid input and prefers a usable rotation vector', () {
    final filter = PhoneHeadingFilter();
    const gravity = MotionSample(MotionSensor.accelerometer, 100000000, [
      0,
      0,
      9.8,
    ]);
    filter.add(gravity);
    filter.add(
      const MotionSample(MotionSensor.magnetometer, 110000000, [
        -45,
        0,
        0,
      ], accuracy: 1),
    );
    expect(filter.degrees, isNull);
    filter.add(
      const MotionSample(MotionSensor.magnetometer, 120000000, [
        -45,
        0,
        0,
      ], accuracy: 3),
    );
    expect(filter.degrees, closeTo(90, 1e-9));
    expect(filter.source, 'Accelerometer + magnetometer');
    filter.add(
      const MotionSample(MotionSensor.rotationVector, 130000000, [
        0,
        0,
        0,
        1,
        .1,
      ], accuracy: 3),
    );
    expect(filter.degrees, closeTo(0, 1e-9));
    expect(filter.source, 'Rotation vector');
    filter.reset();
    filter.add(gravity);
    filter.add(
      const MotionSample(MotionSensor.magnetometer, 350000000, [
        -45,
        0,
        0,
      ], accuracy: 3),
    );
    expect(filter.degrees, isNull);
  });

  testWidgets(
    'Heading Alignment opens from Developer Tools without sensors and saves a manual offset',
    (tester) async {
      final scanner = BleScanController(beacons: const [], scanner: null);
      addTearDown(scanner.dispose);
      final settings = ValueNotifier(const MapDisplaySettings());
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: DeveloperTools(
            scanner: scanner,
            site: () => aligned,
            mapDisplay: settings,
            saveMapDisplay: (next) async => settings.value = next,
          ),
        ),
      );
      await tester.tap(find.text('Heading Alignment'));
      await tester.pumpAndSettle();
      expect(
        find.text('Phone heading unavailable or unreliable'),
        findsOneWidget,
      );
      expect(find.textContaining('Automatic alignment needs'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Align to corridor'),
            )
            .onPressed,
        isNull,
      );
      final slider = find.byType(Slider);
      await tester.drag(slider, const Offset(150, 0));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(settings.value.headingOffsetDegrees, greaterThan(0));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'map visibility switches and saved corridor heading persist independently',
    (tester) async {
      const store = NavigationStore();
      const channel = MethodChannel('com.way.indoornav.way/map_references');
      final messenger = tester.binding.defaultBinaryMessenger;
      String? settingsFile;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'readMapDisplay') return settingsFile;
        expect(call.method, 'writeMapDisplay');
        settingsFile = call.arguments as String;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final settings = ValueNotifier(await store.loadMapDisplay());
      final heading = ValueNotifier<double?>(75);
      addTearDown(settings.dispose);
      addTearDown(heading.dispose);
      Future<void> save(MapDisplaySettings value) async {
        await store.saveMapDisplay(value);
        settings.value = value;
      }

      await tester.pumpWidget(
        MaterialApp(
          home: MapDisplayPage(settings: settings, save: save),
        ),
      );
      await tester.tap(find.text('Show Beacon Labels'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show Corridor Path'));
      await tester.pumpAndSettle();
      final persisted = await store.loadMapDisplay();
      expect(persisted.beaconLabels, isTrue);
      expect(persisted.beaconCircles, isFalse);
      expect(persisted.corridorPath, isFalse);
      expect(persisted.phoneDirection, isFalse);
      await tester.pumpWidget(
        MaterialApp(
          home: HeadingAlignmentPage(
            site: aligned,
            heading: heading,
            settings: settings,
            save: save,
          ),
        ),
      );
      await tester.tap(find.text('Align to corridor'));
      await tester.pump();
      expect(find.text('Manual adjustment 105°'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(
        (await store.loadMapDisplay()).headingOffsetDegrees,
        closeTo(105, 1e-6),
      );
      expect((jsonDecode(settingsFile!) as Map)['beaconLabels'], isTrue);
      await tester.tap(find.text('Reset'));
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect((await store.loadMapDisplay()).headingOffsetDegrees, isNull);
    },
  );

  testWidgets(
    'heading changes the cone without moving the position and beacon layers toggle independently',
    (tester) async {
      final position = ValueNotifier<double?>(5);
      final heading = ValueNotifier<double?>(0);
      addTearDown(position.dispose);
      addTearDown(heading.dispose);
      Future<void> open({
        required bool labels,
        required bool circles,
        required bool path,
      }) => tester.pumpWidget(
        MaterialApp(
          home: CorridorMap(
            site: aligned,
            destination: null,
            reliablePositionMeters: position,
            phoneHeading: heading,
            headingOffset: 0,
            showBeaconLabels: labels,
            showBeaconCircles: circles,
            showPath: path,
          ),
        ),
      );
      await open(labels: false, circles: true, path: false);
      await tester.pumpAndSettle();
      final layer = find.byKey(const Key('map-configuration-layer'));
      final marker = find.byKey(const Key('user-position-layer'));
      expect(layer, paintsExactlyCountTimes(#drawCircle, 3));
      expect(layer, paintsExactlyCountTimes(#drawLine, 0));
      final points = <Offset>[];
      void inspectMarker() {
        expect(marker, paintsExactlyCountTimes(#drawPath, 1));
        expect(
          marker,
          paints..everything((method, args) {
            if (method == #drawCircle) points.add(args.first as Offset);
            return true;
          }),
        );
      }

      inspectMarker();
      heading.value = 90;
      await tester.pump();
      inspectMarker();
      expect(points.toSet(), hasLength(1));
      await open(labels: true, circles: false, path: true);
      await tester.pump();
      expect(layer, paintsExactlyCountTimes(#drawCircle, 0));
      expect(layer, paintsExactlyCountTimes(#drawLine, 1));
      position.value = null;
      await tester.pump();
      expect(marker, paintsNothing);
    },
  );

  testWidgets('Simple keeps the heading cone on a held marker during loss', (
    tester,
  ) async {
    final position = ValueNotifier<double?>(5);
    final heading = ValueNotifier<double?>(45);
    final held = ValueNotifier<Duration?>(Duration.zero);
    addTearDown(position.dispose);
    addTearDown(heading.dispose);
    addTearDown(held.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: CorridorMap(
          site: aligned,
          destination: null,
          reliablePositionMeters: position,
          heldPositionAge: held,
          phoneHeading: heading,
          headingOffset: 0,
          simpleTracking: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final marker = find.byKey(const Key('user-position-layer'));
    expect(marker, paintsExactlyCountTimes(#drawPath, 1));
    heading.value = 130;
    await tester.pump();
    expect(marker, paintsExactlyCountTimes(#drawPath, 1));
    expect(position.value, 5);
    heading.value = null;
    await tester.pump();
    expect(marker, paintsExactlyCountTimes(#drawPath, 0));
    expect(marker, paintsExactlyCountTimes(#drawCircle, 2));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
