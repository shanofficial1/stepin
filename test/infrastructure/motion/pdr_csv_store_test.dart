import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:way/infrastructure/motion/pdr_csv_store.dart';

void main() {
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
