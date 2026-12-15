import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/infrastructure/motion/pdr_csv_store.dart';
import 'package:way/infrastructure/motion/positioning_trace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'positioning monitor exports its own saved production trace as CSV',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'way-positioning-monitor-',
      );
      addTearDown(() async {
        await for (final entity in folder.list()) {
          await entity.delete();
        }
        await folder.delete();
      });
      const channel = MethodChannel('com.way.indoornav.way/motion/files');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? exported;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'positioningMonitorDirectory') return folder.path;
        expect(call.method, 'exportPositioningMonitor');
        exported = call.arguments as String;
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final store = DiagnosticCsvStore<DiagnosticCsvTrial>(
        DiagnosticCsvKind.monitor,
      );
      final trace = PositioningTrace(DateTime.utc(2026, 12, 13), 1100);
      trace.record('position_snapshot', 1150, {
        'fused_m': 2.5,
        'actual_m': 3,
        'absolute_error_m': .5,
      });
      final trial = trace.finish(DiagnosticCsvKind.monitor, 1200, 'stop');
      await store.save(trial);
      expect((await store.list()).single.id, trial.id);
      expect(await store.export(trial.id), isTrue);
      expect(exported, trial.id);
      final csv = await folder.list().cast<File>().single.then(
        (file) => file.readAsString(),
      );
      expect(csv, contains('2,"position_snapshot",1100,1150,2.5,3,0.5'));
    },
  );
  test(
    'bounded system trace retains exact times, labels and limit reason',
    () async {
      final folder = await Directory.systemTemp.createTemp('way-system-csv-');
      addTearDown(() => folder.delete(recursive: true));
      const start = 9007199254740993;
      final trace = PositioningTrace(
        DateTime.utc(2026, 12, 11),
        start,
        rowLimit: 2,
      );
      trace.record('imu_raw', start + 20, {'source_value': -3.2});
      trace.record('step_decision', start + 22, {'candidate_id': 1});
      trace.record('dropped', start + 23, {});
      expect(trace.full, isTrue);
      final trial = trace.finish(
        DiagnosticCsvKind.fusion,
        start + 24,
        'limit',
        label: '=formula',
        actualSteps: 0,
      );
      trace.record('after_stop', start + 25, {});
      expect(trial.rows.map((row) => row[1]), [
        'imu_raw',
        'step_decision',
        'metadata',
        'end',
      ]);
      expect(trial.rows.every((row) => row[2] == start), isTrue);
      final store = DiagnosticCsvStore<DiagnosticCsvTrial>(
        DiagnosticCsvKind.fusion,
        directory: () async => folder,
      );
      await store.save(trial);
      final contents = await folder.list().cast<File>().single.then(
        (file) => file.readAsString(),
      );
      expect(
        contents,
        contains('2,"imu_raw",9007199254740993,9007199254741013,-3.2'),
      );
      expect(contents, contains('"\'=formula",0'));
      expect(contents, contains('"limit"'));
    },
  );
  test(
    'CSV keeps exact monotonic timestamps and prunes old PDR trials',
    () async {
      final folder = await Directory.systemTemp.createTemp('way-pdr-csv-');
      addTearDown(() => folder.delete(recursive: true));
      final store = PdrCsvStore(directory: () async => folder);
      late PdrCsvTrial latest;
      for (var i = 0; i < PdrCsvStore.retention + 1; i++) {
        latest = PdrCsvTrial(DateTime.utc(2026, 12, 5, 0, 0, i), [
          [
            1,
            'step',
            9007199254740993,
            'Corridor, "A"',
            ...List<Object?>.filled(PdrCsvTrial.columns.length - 4, null),
          ],
        ]);
        await store.save(latest);
      }
      final files = await store.list();
      expect(files, hasLength(PdrCsvStore.retention));
      expect(files.first.id, latest.id);
      expect(await folder.list().length, PdrCsvStore.retention);
      final contents = await File(
        '${folder.path}${Platform.pathSeparator}${latest.id}',
      ).readAsString();
      expect(contents, startsWith('${PdrCsvTrial.columns.join(',')}\r\n'));
      expect(contents, contains('1,"step",9007199254740993,"Corridor, ""A"""'));
    },
  );
}
