import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

typedef SavedPdrTrial = ({String id, DateTime startedAt});

enum DiagnosticCsvKind {
  pdr('pdr', 'pdrDirectory', 'exportPdr'),
  fusion('fusion', 'fusionDirectory', 'exportFusion'),
  step('step', 'stepDirectory', 'exportStep'),
  fingerprint('fingerprint', 'fingerprintDirectory', 'exportFingerprint'),
  monitor('monitor', 'positioningMonitorDirectory', 'exportPositioningMonitor');

  const DiagnosticCsvKind(this.prefix, this.directoryMethod, this.exportMethod);
  final String prefix, directoryMethod, exportMethod;
}

class DiagnosticCsvTrial {
  DiagnosticCsvTrial(
    this.startedAt,
    this.rows,
    this.header,
    DiagnosticCsvKind kind,
  ) : id =
          '${kind.prefix}-${startedAt.microsecondsSinceEpoch.toString().padLeft(16, '0')}-'
          '${Random.secure().nextInt(0x100000000).toRadixString(16).padLeft(8, '0')}.csv';

  final DateTime startedAt;
  final Iterable<List<Object?>> rows;
  final List<String> header;
  final String id;
}

final class PdrCsvTrial extends DiagnosticCsvTrial {
  PdrCsvTrial(DateTime startedAt, List<List<Object?>> rows)
    : super(startedAt, rows, columns, DiagnosticCsvKind.pdr);

  static const columns = [
    'schema',
    'event',
    'clock_nanos',
    'path_id',
    'accepted_steps',
    'step_peak_nanos',
    'step_amplitude_mps2',
    'step_duration_nanos',
    'step_confidence',
    'step_horizontal_rms_mps2',
    'step_gyroscope_energy_rad2_s2',
    'latest_step_m',
    'mean_step_m',
    'walking_distance_m',
    'coefficient',
    'direction',
    'direction_confidence',
    'direction_reason',
    'phone_tilt_rad',
    'ble_m',
    'ble_state',
    'ble_oldest_nanos',
    'ble_newest_nanos',
    'ble_contributors',
    'ble_max_residual_noise_units',
    'pdr_m',
    'pdr_x_m',
    'pdr_y_m',
    'uncertainty_m',
  ];
}

class PdrCsvStore extends DiagnosticCsvStore<PdrCsvTrial> {
  PdrCsvStore({super.directory}) : super(DiagnosticCsvKind.pdr);
  static const retention = DiagnosticCsvStore.retention;
}

class DiagnosticCsvStore<T extends DiagnosticCsvTrial> {
  DiagnosticCsvStore(this.kind, {Future<Directory> Function()? directory})
    : _directory = directory ?? (() => _androidDirectory(kind));

  static const _channel = MethodChannel('com.way.indoornav.way/motion/files');
  final DiagnosticCsvKind kind;
  late final _name = RegExp(
    '^${kind.prefix}-'
    r'(\d{16,20})-[0-9a-f]{8}\.csv$',
  );
  static const retention = 10;
  static final _formulaPrefix = RegExp(r'^\s*[=+\-@]');
  static Future<void> _writeQueue = Future.value();
  final Future<Directory> Function() _directory;

  static Future<Directory> _androidDirectory(DiagnosticCsvKind kind) async =>
      Directory((await _channel.invokeMethod<String>(kind.directoryMethod))!);

  Future<List<SavedPdrTrial>> list() async => [
    for (final file in (await _files(await _directory())).take(retention))
      (
        id: file.uri.pathSegments.last,
        startedAt: DateTime.fromMicrosecondsSinceEpoch(
          int.parse(_name.firstMatch(file.uri.pathSegments.last)!.group(1)!),
        ),
      ),
  ];

  Future<void> save(T trial) {
    final write = _writeQueue.then((_) => _save(trial));
    _writeQueue = write.then((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<void> _save(T trial) async {
    if (!_name.hasMatch(trial.id)) {
      throw ArgumentError.value(trial.id, 'trial ID');
    }
    final folder = await (await _directory()).create(recursive: true);
    final base = '${folder.path}${Platform.pathSeparator}';
    final temporary = File('$base.pending');
    try {
      final output = await temporary.open(mode: FileMode.write);
      try {
        await output.writeString('${trial.header.join(',')}\r\n');
        final chunk = StringBuffer();
        var index = 0;
        for (final row in trial.rows) {
          chunk.write('${row.map(_field).join(',')}\r\n');
          if (++index % 128 == 0) {
            await output.writeString(chunk.toString());
            chunk.clear();
          }
        }
        if (chunk.isNotEmpty) await output.writeString(chunk.toString());
        await output.flush();
      } finally {
        await output.close();
      }
      await temporary.rename('$base${trial.id}');
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
    for (final file in (await _files(folder)).skip(retention)) {
      if (await file.exists()) await file.delete();
    }
  }

  Future<bool> export(String id) async =>
      await _channel.invokeMethod<bool>(kind.exportMethod, id) ?? false;

  static String _field(Object? value) {
    if (value == null) return '';
    if (value is num) return value.isFinite ? '$value' : '';
    final text = value.toString().replaceAll('"', '""');
    final prefix = _formulaPrefix.hasMatch(text) ? "'" : '';
    return '"$prefix$text"';
  }

  Future<List<File>> _files(Directory folder) async {
    if (!await folder.exists()) return [];
    final items = await folder
        .list(followLinks: false)
        .where(
          (item) => item is File && _name.hasMatch(item.uri.pathSegments.last),
        )
        .cast<File>()
        .toList();
    return items..sort(
      (a, b) => b.uri.pathSegments.last.compareTo(a.uri.pathSegments.last),
    );
  }
}
