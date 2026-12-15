import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/infrastructure/motion/walking_dataset_store.dart';
import 'package:way/presentation/developer/walking_dataset_page.dart';

class _Capture extends WalkingCaptureSource {
  int started = 0;
  int stopped = 0;
  WalkingCaptureSnapshot? capture;

  WalkingCaptureSnapshot snapshot({bool running = true, String? reason}) =>
      WalkingCaptureSnapshot({
        'id': 'walking-12345678-1234-5678-abcd-0123456789ab',
        'running': running,
        'sampleCount': 50,
        'durationNanos': 1000000000,
        'endReason': reason,
        'sensors': {
          'gravity': {'status': 'streaming'},
          'gyroscope': {'status': 'missing'},
        },
        'orientation': {
          'source': 'gravity',
          'inclinationDegrees': 60.0,
          'rollDegrees': 40.0,
          'outsideRoll': true,
        },
      });

  @override
  Future<WalkingCaptureSnapshot> start(int rateHz) async {
    started++;
    expect(rateHz, 50);
    return capture = snapshot();
  }

  @override
  Future<WalkingCaptureSnapshot?> status() async => capture;

  @override
  Future<WalkingCaptureSnapshot?> stop() async {
    stopped++;
    return capture = snapshot(running: false, reason: 'stopped');
  }
}

class _Store extends WalkingDatasetStore {
  WalkingGroundTruth? savedTruth;

  @override
  Future<List<SavedWalkingTrial>> list() async => [];

  @override
  Future<void> save(
    WalkingCaptureSnapshot draft,
    WalkingTrialLabels labels,
    WalkingGroundTruth truth,
  ) async {
    expect(draft.running, isFalse);
    expect(labels.participantId, 'p01');
    expect(labels.expectedSteps, 10);
    savedTruth = truth;
  }
}

Future<void> _open(WidgetTester tester, _Capture source, _Store store) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    MaterialApp(
      home: WalkingDatasetPage(
        source: source,
        store: store,
        requestStepPermission: () async => 'denied',
      ),
    ),
  );
  await tester.pump();
  await tester.enterText(find.byType(TextFormField).first, 'p01');
  await tester.tap(find.text('Start'));
  await tester.pump();
}

void main() {
  testWidgets(
    'waits for cue, shows out-of-range readings and saves explicit zero',
    (tester) async {
      final source = _Capture();
      final store = _Store();
      await _open(tester, source, store);
      expect(find.text('Starting in 3 · Cancel'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(source.started, 0);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(source.started, 1);
      expect(find.textContaining('outside research range'), findsOneWidget);
      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();
      expect(source.stopped, 1);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)).first,
        '0',
      );
      await tester.tap(
        find.descendant(of: dialog, matching: find.text('Save')),
      );
      await tester.pumpAndSettle();
      expect(store.savedTruth?.actualSteps, 0);
    },
  );

  testWidgets(
    'foreground loss cancels a countdown before native capture starts',
    (tester) async {
      final source = _Capture();
      await _open(tester, source, _Store());
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 4));
      expect(source.started, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('Start'), findsOneWidget);
    },
  );
}
