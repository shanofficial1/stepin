import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/infrastructure/motion/android_motion_source.dart';
import 'package:way/infrastructure/motion/motion_source.dart';

void main() {
  testWidgets('concurrent motion consumers share one native subscription', (
    tester,
  ) async {
    const channel = MethodChannel('com.way.indoornav.way/motion/events');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    final first = <MotionEvent>[];
    final second = <MotionEvent>[];
    final a = androidMotionEvents().listen(first.add);
    await tester.pump();
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeSuccessEnvelope({
        'kind': 'state',
        'clockNanos': 10,
        'startNanos': 1,
        'session': 1,
        'device': <String, Object?>{},
        'sensors': {
          'accelerometer': 'streaming',
          'linearAcceleration': 'missing',
          'gyroscope': 'missing',
          'rotationVector': 'streaming',
        },
      }),
      (_) {},
    );
    final b = androidMotionEvents().listen(second.add);
    await tester.pump();
    expect(calls, ['listen']);
    expect((first.single as MotionState).startNanos, 1);
    expect((second.single as MotionState).startNanos, 10);
    unawaited(a.cancel());
    await tester.pump();
    expect(calls, ['listen']);
    unawaited(b.cancel());
    await tester.pump();
    expect(calls, ['listen', 'cancel']);
  });
}
