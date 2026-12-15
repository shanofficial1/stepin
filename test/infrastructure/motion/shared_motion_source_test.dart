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
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeSuccessEnvelope({
        'kind': 'samples',
        'session': 1,
        'clockNanos': 50,
        'includesArrivalNanos': true,
        'samples': [
          ['accelerometer', 21, 26, 0.0, 0.0, 9.8],
        ],
      }),
      (_) {},
    );
    final batch = first.last as MotionBatch;
    expect(second.last, same(batch));
    expect(batch.samples.single.values, [0.0, 0.0, 9.8]);
    expect(batch.samples.single.timestampNanos, 21);
    expect(batch.samples.single.arrivalNanos, 26);
    expect(batch.samples.single.batchNanos, 50);
    expect(batch.bridgeBatchId, isNull);
    expect(batch.samples.single.accuracy, isNull);
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeSuccessEnvelope({
        'kind': 'samples',
        'session': 1,
        'clockNanos': 90,
        'includesArrivalNanos': true,
        'includesAccuracy': true,
        'batchId': 37,
        'samples': [
          ['rotationVector', 60, 72, 0.0, 0.0, 0.0, 1.0, -1.0, 3],
        ],
      }),
      (_) {},
    );
    final diagnosticBatch = first.last as MotionBatch;
    expect(second.last, same(diagnosticBatch));
    expect(diagnosticBatch.bridgeBatchId, 37);
    expect(diagnosticBatch.samples.single.accuracy, 3);
    expect(diagnosticBatch.samples.single.values, [0.0, 0.0, 0.0, 1.0, -1.0]);
    unawaited(a.cancel());
    await tester.pump();
    expect(calls, ['listen']);
    unawaited(b.cancel());
    await tester.pump();
    expect(calls, ['listen', 'cancel']);
  });
}
