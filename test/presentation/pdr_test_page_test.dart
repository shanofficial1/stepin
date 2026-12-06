import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/way_app.dart';

void main() {
  testWidgets('PDR Test opens without geometry and keeps acquisition off', (
    tester,
  ) async {
    const motion = MethodChannel('com.way.indoornav.way/motion/events');
    final messages = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(motion, (
      call,
    ) async {
      messages.add(call.method);
      return null;
    });
    await tester.pumpWidget(WayApp(loadConfig: () async => null));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Developer Tools'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDR Test'));
    await tester.pumpAndSettle();

    expect(
      find.text('A configured corridor is required to start.'),
      findsOneWidget,
    );
    expect(find.text('Accepted steps · 0'), findsOneWidget);
    final start = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Start'),
    );
    expect(start.onPressed, isNull);
    expect(messages, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
