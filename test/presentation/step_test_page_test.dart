import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/way_app.dart';

void main() {
  testWidgets(
    'Developer Tools opens Step Test and Start and Stop own the sensor subscription',
    (tester) async {
      const motion = MethodChannel('com.way.indoornav.way/motion/events');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(motion, (call) async {
        calls.add(call.method);
        return null;
      });
      await tester.pumpWidget(WayApp(loadConfig: () async => null));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Developer Tools'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Step Test'));
      await tester.pumpAndSettle();

      expect(find.text('Accepted steps · 0'), findsOneWidget);
      expect(find.text('Rejected candidates · 0'), findsOneWidget);
      expect(find.text('Adaptive threshold · 1.60 m/s²'), findsOneWidget);
      expect(calls, isEmpty);

      await tester.tap(find.text('Start'));
      await tester.pump();
      expect(calls, ['listen']);
      expect(find.text('Starting sensors…'), findsOneWidget);
      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();
      expect(calls, ['listen', 'cancel']);
      expect(find.text('Step test stopped'), findsOneWidget);
      await tester.tap(find.text('Reset'));
      await tester.pump();
      expect(find.text('Step test stopped'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
