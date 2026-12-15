import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/infrastructure/motion/walking_dataset_store.dart';

const _id = 'walking-12345678-1234-5678-abcd-0123456789ab';
const _sample =
    '{"type":"sample","sensor":"gravity","timestampNanos":1200000001,'
    '"arrivalNanos":1200000003,"accuracy":3,"values":[0,0,9.81],'
    '"orientation":{"rollDegrees":null,"rollState":"nearHorizontal"}}\n';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'writes versioned JSONL and preserves raw rows when editing counts',
    () async {
      final folder = await Directory.systemTemp.createTemp('way-walking-');
      addTearDown(() => folder.delete(recursive: true));
      final store = WalkingDatasetStore(directory: () async => folder);
      final draft = File.fromUri(folder.uri.resolve('$_id.draft'));
      await draft.writeAsString(_sample);
      const capture = WalkingCaptureSnapshot({
        'id': _id,
        'running': false,
        'startedAtUtcMillis': 123,
        'startNanos': 1200000000,
        'endNanos': 2200000000,
        'durationNanos': 1000000000,
        'endReason': 'interrupted',
        'sampleCount': 1,
        'sensors': {
          'gyroscope': {'status': 'missing'},
        },
      });
      const labels = WalkingTrialLabels(
        activity: WalkingActivity.stationaryShivering,
        participantId: 'p01',
        hand: WalkingHand.left,
        intendedInclination: 45,
        expectedSteps: 0,
        notes: 'Quiet, checked.',
      );
      await store.save(capture, labels, WalkingGroundTruth.parse('', '', 1000));
      expect(await draft.exists(), isFalse);
      final trial = (await store.list()).single;
      expect(trial.actualSteps, isNull);
      expect(trial.expectedSteps, 0);
      expect(trial.header['endReason'], 'interrupted');
      expect(trial.header['sensors'], {
        'gyroscope': {'status': 'missing'},
      });

      await store.updateTruth(_id, WalkingGroundTruth.parse('0', '', 1000));
      final file = File.fromUri(folder.uri.resolve('$_id.jsonl'));
      final text = await file.readAsString();
      final breakAt = text.indexOf('\n');
      expect(
        jsonDecode(text.substring(0, breakAt)),
        containsPair('actualSteps', 0),
      );
      expect(text.substring(breakAt + 1), _sample);
      expect((await store.list()).single.actualSteps, 0);
      await store.delete(_id);
      expect(await store.list(), isEmpty);
    },
  );

  test('validates independent reference offsets and allows unknown or explicit zero', () {
    expect(WalkingGroundTruth.parse('', '', 3000).actualSteps, isNull);
    expect(WalkingGroundTruth.parse('0', '', 3000).actualSteps, 0);
    expect(WalkingGroundTruth.parse('2', '950, 400', 3000).footfallOffsetsMs, [
      400,
      950,
    ]);
    expect(
      () => WalkingGroundTruth.parse('0', '80', 3000),
      throwsFormatException,
    );
    expect(
      () => WalkingGroundTruth.parse('1', '3001', 3000),
      throwsFormatException,
    );
    expect(
      () => WalkingGroundTruth.parse('2', '40,40', 3000),
      throwsFormatException,
    );
  });

  test(
    'routes individual and deduplicated ZIP exports through the local picker',
    () async {
      final calls = <MethodCall>[];
      const channel = MethodChannel('com.way.indoornav.way/motion/files');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final store = WalkingDatasetStore();
      expect(await store.export(_id), isTrue);
      expect(await store.exportZip([_id, _id]), isTrue);
      await expectLater(store.export('../elsewhere'), throwsArgumentError);
      expect(calls.map((call) => call.method), [
        'exportWalking',
        'exportWalkingZip',
      ]);
      expect(calls[0].arguments, '$_id.jsonl');
      expect(calls[1].arguments, ['$_id.jsonl']);
    },
  );
}
