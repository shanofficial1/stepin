import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/way_app.dart';
import 'package:way/config/site_config_parser.dart';

void main() {
  const events = MethodChannel('com.way.indoornav.way/motion/events');
  const files = MethodChannel('com.way.indoornav.way/motion/files');
  late String fixture;
  late Directory directory;

  setUpAll(() async {
    fixture = await File('test/fixtures/synthetic_site.json').readAsString();
    directory = await Directory.systemTemp.createTemp('way-motion-page-');
  });

  tearDownAll(() => directory.delete(recursive: true));

  testWidgets(
    'Developer Tools opens Motion Test and leaves map painters alone',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final channelCalls = <String>[];
      messenger.setMockMethodCallHandler(events, (call) async {
        channelCalls.add(call.method);
        return null;
      });
      messenger.setMockMethodCallHandler(files, (call) async => directory.path);
      Future<void> emit(Map<String, Object?> event) =>
          messenger.handlePlatformMessage(
            events.name,
            const StandardMethodCodec().encodeSuccessEnvelope(event),
            (_) {},
          );

      await tester.pumpWidget(
        WayApp(loadConfig: () async => parseSiteConfig(fixture)),
      );
      await tester.pumpAndSettle();
      final floor = find.byKey(
        const Key('floor-plan-layer'),
        skipOffstage: false,
      );
      final marker = find.byKey(
        const Key('position-and-route-layer'),
        skipOffstage: false,
      );
      final floorPainter = tester.widget<CustomPaint>(floor).painter;
      final markerPainter = tester.widget<CustomPaint>(marker).painter;
      expect(channelCalls, isEmpty);

      await tester.tap(find.byTooltip('Developer Tools'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Motion Test'));
      await tester.pumpAndSettle();
      await emit({
        'kind': 'state',
        'session': 1,
        'startNanos': 10,
        'clockNanos': 10,
        'sensors': {
          'accelerometer': 'streaming',
          'linearAcceleration': 'missing',
          'gyroscope': 'streaming',
          'rotationVector': 'streaming',
        },
        'device': {'model': 'Test phone'},
      });
      await tester.pump();
      expect(find.text('Accelerometer · Streaming'), findsOneWidget);
      expect(
        find.text('Linear acceleration sensor · Unavailable'),
        findsOneWidget,
      );
      await emit({
        'kind': 'samples',
        'session': 1,
        'clockNanos': 20,
        'samples': [
          ['accelerometer', 20, 0.0, 0.0, 11.80665],
          ['rotationVector', 20, 0.0, 0.0, 0.0, 1.0, -1.0],
          ['gyroscope', 20, 0.0, 0.0, 0.5],
        ],
      });
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.text('Vertical linear acceleration (+ up) · 2.00 m/s²'),
        findsOneWidget,
      );
      expect(find.text('Phone rotation rate · 0.50 rad/s'), findsOneWidget);
      expect(tester.widget<CustomPaint>(floor).painter, same(floorPainter));
      expect(tester.widget<CustomPaint>(marker).painter, same(markerPainter));

      await emit({
        'kind': 'state',
        'session': null,
        'startNanos': null,
        'clockNanos': 30,
        'sensors': {
          'accelerometer': 'available',
          'linearAcceleration': 'missing',
          'gyroscope': 'available',
          'rotationVector': 'available',
        },
        'device': {'model': 'Test phone'},
      });
      await tester.pump();
      expect(find.text('Collection paused'), findsOneWidget);
      expect(
        find.text('Vertical linear acceleration (+ up) · —'),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(channelCalls, ['listen', 'cancel']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
