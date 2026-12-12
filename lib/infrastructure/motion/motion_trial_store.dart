import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

import '../../engine/motion/motion_processor.dart';
import 'motion_source.dart';

enum TrialEnd { stopped, interrupted, limitReached }

class MotionTrial {
  MotionTrial({
    required this.label,
    required this.actualSteps,
    required this.startedAtUtc,
    required this.startNanos,
    required this.endNanos,
    required this.end,
    required this.state,
    required this.samples,
    required this.rejectedSamples,
    this.stepAnalysis,
    String? id,
  }) : id = id ?? _newId(startedAtUtc);

  final String id;
  final String label;
  final int? actualSteps;
  final DateTime startedAtUtc;
  final int startNanos;
  final int endNanos;
  final TrialEnd end;
  final MotionState state;
  final List<MotionSample> samples;
  final int rejectedSamples;
  final Map<String, Object?>? stepAnalysis;

  static const durationLimitNanos = 60000000000;
  static const sampleLimit = 15000;

  MotionTrial withSteps(int steps) => withGroundTruth(steps, stepAnalysis);

  MotionTrial withGroundTruth(int? steps, Map<String, Object?>? analysis) =>
      MotionTrial(
        id: id,
        label: label,
        actualSteps: steps,
        startedAtUtc: startedAtUtc,
        startNanos: startNanos,
        endNanos: endNanos,
        end: end,
        state: state,
        samples: samples,
        rejectedSamples: rejectedSamples,
        stepAnalysis: analysis,
      );

  bool get hasArrivalTiming => samples.any(
    (sample) => sample.arrivalNanos != null || sample.batchNanos != null,
  );

  Map<String, Object?> get header => _header(hasArrivalTiming);

  Map<String, Object?> _header(bool timing) => {
    'schemaVersion': timing ? 2 : 1,
    'label': label,
    'actualSteps': actualSteps,
    'startedAtUtc': startedAtUtc.toIso8601String(),
    'clock': 'androidElapsedRealtimeNanos',
    'startNanos': startNanos,
    'endNanos': endNanos,
    'endReason': end.name,
    'sampleCount': samples.length,
    'rejectedSamples': rejectedSamples,
    if (stepAnalysis != null) 'hasStepAnalysis': true,
    'device': state.device,
    'sensors': {
      for (final entry in state.sensors.entries)
        entry.key.name: entry.value.name,
    },
    'sampleColumns': [
      'sensor',
      'timestampNanos',
      if (timing) ...['arrivalNanos?', 'batchNanos?'],
      'x',
      'y',
      'z',
      'w?',
      'headingAccuracyRadians?',
    ],
  };

  static String _newId(DateTime date) {
    final suffix = Random.secure()
        .nextInt(0x100000000)
        .toRadixString(16)
        .padLeft(8, '0');
    return 'motion-${date.microsecondsSinceEpoch.toString().padLeft(16, '0')}-$suffix.jsonl';
  }
}

typedef SavedMotionTrial = ({
  String id,
  String label,
  int? actualSteps,
  int sampleCount,
});

class MotionTrialStore {
  MotionTrialStore({
    Future<Directory> Function()? directory,
    this.retention = 10,
  }) : _directory = directory ?? _androidDirectory;

  static const _channel = MethodChannel('com.way.indoornav.way/motion/files');
  static final _fileName = RegExp(r'^motion-\d{16,20}-[0-9a-f]{8}\.jsonl$');
  static Future<void> _pendingWrite = Future.value();
  final Future<Directory> Function() _directory;
  final int retention;

  static Future<Directory> _androidDirectory() async =>
      Directory((await _channel.invokeMethod<String>('directory'))!);

  Future<List<SavedMotionTrial>> list() async {
    final folder = await _directory();
    final result = <SavedMotionTrial>[];
    for (final file in (await _files(folder)).take(retention)) {
      try {
        final header = jsonDecode(
          await file
              .openRead(0, 8192)
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first,
        );
        if (header case {
          'schemaVersion': 1 || 2,
          'label': final String label,
          'actualSteps': final int? actualSteps,
          'sampleCount': final int count,
        }) {
          result.add((
            id: _name(file),
            label: label,
            actualSteps: actualSteps,
            sampleCount: count,
          ));
        }
      } on FormatException {
        continue;
      } on FileSystemException {
        continue;
      } on StateError {
        continue;
      }
    }
    return result;
  }

  Future<void> save(MotionTrial trial) {
    final write = _pendingWrite.then((_) => _save(trial));
    _pendingWrite = write.then((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<void> _save(MotionTrial trial) async {
    if (!_fileName.hasMatch(trial.id)) {
      throw ArgumentError.value(trial.id, 'trial ID');
    }
    final folder = await (await _directory()).create(recursive: true);
    final path = '${folder.path}${Platform.pathSeparator}${trial.id}';
    final partial = File('${folder.path}${Platform.pathSeparator}.pending');
    try {
      final output = await partial.open(mode: FileMode.write);
      try {
        final timing = trial.hasArrivalTiming;
        await output.writeString('${jsonEncode(trial._header(timing))}\n');
        final chunk = StringBuffer();
        for (var index = 0; index < trial.samples.length; index++) {
          final sample = trial.samples[index];
          chunk.writeln(
            jsonEncode([
              sample.sensor.name,
              sample.timestampNanos,
              if (timing) ...[sample.arrivalNanos, sample.batchNanos],
              ...sample.values,
            ]),
          );
          if ((index + 1) % 256 == 0) {
            await output.writeString(chunk.toString());
            chunk.clear();
          }
        }
        if (chunk.isNotEmpty) await output.writeString(chunk.toString());
        if (trial.stepAnalysis case final analysis?) {
          await output.writeString(
            '${jsonEncode({'stepAnalysis': analysis})}\n',
          );
        }
        await output.flush();
      } finally {
        await output.close();
      }
      await partial.rename(path);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
    for (final older in (await _files(folder)).skip(retention)) {
      if (await older.exists()) await older.delete();
    }
  }

  Future<bool> export(String id) async =>
      await _channel.invokeMethod<bool>('export', id) ?? false;

  /// Reads compatible recordings retained by the app.
  Future<MotionTrial> read(String id) async {
    if (!_fileName.hasMatch(id)) throw ArgumentError.value(id, 'trial ID');
    final directory = await _directory();
    return readExportFile(
      File('${directory.path}${Platform.pathSeparator}$id'),
    );
  }

  /// Loads an exported Android recording without moving it into app storage.
  static Future<MotionTrial> readExportFile(File file) async {
    if (await file.length() > 8 * 1024 * 1024) {
      throw const FormatException('Motion trial exceeds the replay size limit');
    }
    final lines = StreamIterator(
      file.openRead().transform(utf8.decoder).transform(const LineSplitter()),
    );
    try {
      if (!await lines.moveNext()) {
        throw const FormatException('Missing motion trial header');
      }
      final header = jsonDecode(lines.current);
      if (header
          case {
            'schemaVersion': final int schema,
            'clock': 'androidElapsedRealtimeNanos',
            'label': final String label,
            'actualSteps': final int? actualSteps,
            'sampleCount': final int count,
            'startedAtUtc': final String startedAt,
            'startNanos': final int start,
            'endNanos': final int end,
            'endReason': final String endReason,
            'sensors': final Map<String, dynamic> sensors,
            'device': final Map<String, dynamic> device,
            'rejectedSamples': final int rejected,
          }
          when (schema == 1 || schema == 2) &&
              count >= 0 &&
              count <= MotionTrial.sampleLimit &&
              start >= 0 &&
              end >= start) {
        final samples = <MotionSample>[];
        for (var index = 0; index < count; index++) {
          if (!await lines.moveNext()) {
            throw const FormatException('Incomplete motion trial');
          }
          final row = jsonDecode(lines.current);
          if (row
              case [final String sensorName, final int time, ...final fields]
              when time >= start && time <= end) {
            final values = schema == 2 ? fields.skip(2).toList() : fields;
            if (values.length < 3 ||
                values.length > 5 ||
                values.any((value) => value is! num)) {
              throw const FormatException('Invalid motion sample components');
            }
            final sample = MotionSample(
              MotionSensor.values.byName(sensorName),
              time,
              [for (final value in values) (value as num).toDouble()],
              arrivalNanos: schema == 2 ? fields[0] as int? : null,
              batchNanos: schema == 2 ? fields[1] as int? : null,
            );
            if (sample.isValid) {
              samples.add(sample);
              continue;
            }
          }
          throw const FormatException('Invalid motion sample row');
        }
        Map<String, Object?>? stepAnalysis;
        if (header['hasStepAnalysis'] == true) {
          if (!await lines.moveNext()) {
            throw const FormatException('Missing step analysis footer');
          }
          if (jsonDecode(lines.current) case {
            'stepAnalysis': final Map<String, Object?> analysis,
          }) {
            stepAnalysis = analysis;
          } else {
            throw const FormatException('Invalid step analysis footer');
          }
        }
        return MotionTrial(
          id: _name(file),
          label: label,
          actualSteps: actualSteps,
          startedAtUtc: DateTime.parse(startedAt),
          startNanos: start,
          endNanos: end,
          end: TrialEnd.values.byName(endReason),
          rejectedSamples: rejected,
          state: MotionState(
            start,
            startNanos: start,
            device: device,
            sensors: {
              for (final entry in sensors.entries)
                MotionSensor.values.byName(entry.key): SensorAvailability.values
                    .byName(entry.value as String),
            },
          ),
          samples: samples,
          stepAnalysis: stepAnalysis,
        );
      }
      throw const FormatException('Unsupported motion trial header');
    } finally {
      await lines.cancel();
    }
  }

  Future<List<File>> _files(Directory folder) async {
    if (!await folder.exists()) return [];
    final files = await folder
        .list(followLinks: false)
        .where((entry) => entry is File && _fileName.hasMatch(_name(entry)))
        .cast<File>()
        .toList();
    return files..sort((a, b) => _name(b).compareTo(_name(a)));
  }

  static String _name(FileSystemEntity file) => file.uri.pathSegments.last;
}
