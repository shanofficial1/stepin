import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

enum WalkingActivity {
  normalWalking('Normal walking', 10),
  slowWalking('Slow walking', 10),
  fastWalking('Fast walking', 10),
  backwardWalking('Backward walking', 10),
  sidewaysWalking('Sideways walking', 10),
  walkingAtInclination('Walking at different phone inclinations', 10),
  singleStep('Single genuine step', 1),
  twoSteps('Two genuine steps', 2),
  walkingWhileShaking('Walking while shaking', 10),
  walkingWhileRotating('Walking while rotating', 10),
  stationary('Stationary', 0),
  smallStationaryShaking('Small stationary shaking', 0),
  gentleStationaryShaking('Gentle repeated stationary shaking', 0),
  largeStationaryShaking('Large stationary shaking', 0),
  stationaryShivering('Natural hand shivering', 0),
  stationaryXRotation('Stationary X-axis rotation', 0),
  stationaryYRotation('Stationary Y-axis rotation', 0),
  stationaryZRotation('Stationary Z-axis rotation', 0),
  stationaryHandling('Stationary phone handling', 0);

  const WalkingActivity(this.label, this.defaultExpectedSteps);

  final String label;
  final int defaultExpectedSteps;
}

enum WalkingHand { left, right }

class WalkingTrialLabels {
  const WalkingTrialLabels({
    required this.activity,
    required this.participantId,
    required this.hand,
    required this.intendedInclination,
    required this.expectedSteps,
    required this.notes,
  });

  final WalkingActivity activity;
  final String participantId;
  final WalkingHand hand;
  final double intendedInclination;
  final int? expectedSteps;
  final String notes;

  Map<String, Object?> toJson() => {
    'activity': activity.name,
    'activityLabel': activity.label,
    'participantId': participantId,
    'hand': hand.name,
    'intendedInclinationDegrees': intendedInclination,
    'expectedSteps': expectedSteps,
    'notes': notes,
  };
}

class WalkingGroundTruth {
  const WalkingGroundTruth(this.actualSteps, this.footfallOffsetsMs);

  final int? actualSteps;
  final List<int> footfallOffsetsMs;

  static WalkingGroundTruth parse(
    String steps,
    String offsets,
    int durationMs,
  ) {
    final text = steps.trim();
    final count = text.isEmpty ? null : int.tryParse(text, radix: 10);
    if (text.isNotEmpty && (count == null || count < 0)) {
      throw const FormatException('Enter a whole step count of zero or more.');
    }
    final times = <int>{};
    if (offsets.trim().isNotEmpty) {
      for (final token in offsets.split(',')) {
        final offset = int.tryParse(token.trim(), radix: 10);
        if (offset == null ||
            offset < 0 ||
            offset > durationMs ||
            !times.add(offset) ||
            times.length > 500) {
          throw FormatException(
            'Enter up to 500 distinct whole milliseconds from 0 to $durationMs.',
          );
        }
      }
    }
    if (count != null && times.length > count) {
      throw const FormatException(
        'There are more footfalls than counted steps.',
      );
    }
    return WalkingGroundTruth(count, times.toList()..sort());
  }

  Map<String, Object?> toJson() => {
    'actualSteps': actualSteps,
    'footfallOffsetsMs': footfallOffsetsMs,
    'footfallReference': footfallOffsetsMs.isEmpty
        ? null
        : 'userEnteredOffsetsFromStartNanos',
  };
}

class WalkingCaptureSnapshot {
  const WalkingCaptureSnapshot(this.metadata);

  final Map<String, Object?> metadata;

  String get id => metadata['id'] as String;
  bool get running => metadata['running'] as bool;
  String? get endReason => metadata['endReason'] as String?;
  int get durationNanos => metadata['durationNanos'] as int;
  int get sampleCount => metadata['sampleCount'] as int;
  Map<Object?, Object?>? get orientation =>
      metadata['orientation'] as Map<Object?, Object?>?;
  Map<Object?, Object?> get sensors =>
      metadata['sensors'] as Map<Object?, Object?>;
}

class WalkingCaptureSource {
  const WalkingCaptureSource();

  static const _channel = MethodChannel(
    'com.way.indoornav.way/walking_capture',
  );

  Future<WalkingCaptureSnapshot> start(int rateHz) async =>
      (await _read('start', {'rateHz': rateHz}))!;

  Future<WalkingCaptureSnapshot?> status() => _read('status');

  Future<WalkingCaptureSnapshot?> stop() => _read('stop');

  Future<WalkingCaptureSnapshot?> _read(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      method,
      arguments,
    );
    return result == null ? null : WalkingCaptureSnapshot(result);
  }
}

class SavedWalkingTrial {
  const SavedWalkingTrial(this.header);

  final Map<String, Object?> header;

  String get id => header['id'] as String;
  String get label => header['activityLabel'] as String;
  String get participantId => header['participantId'] as String;
  String get hand => header['hand'] as String;
  int get durationMs => (header['durationNanos'] as int) ~/ 1000000;
  int? get actualSteps => header['actualSteps'] as int?;
  int? get expectedSteps => header['expectedSteps'] as int?;
  List<int> get footfallOffsetsMs =>
      (header['footfallOffsetsMs'] as List<Object?>).cast<int>();
}

class WalkingDatasetStore {
  WalkingDatasetStore({Future<Directory> Function()? directory})
    : _directory = directory ?? _androidDirectory;

  final Future<Directory> Function() _directory;
  static const _files = MethodChannel('com.way.indoornav.way/motion/files');
  static final _id = RegExp(
    r'^walking-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
  );
  static const _headerLimit = 65536;

  static Future<Directory> _androidDirectory() async =>
      Directory((await _files.invokeMethod<String>('walkingDirectory'))!);

  Future<List<SavedWalkingTrial>> list() async {
    final folder = await _directory();
    if (!await folder.exists()) return [];
    final trials = <SavedWalkingTrial>[];
    await for (final entity in folder.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!name.endsWith('.jsonl')) continue;
      final id = name.substring(0, name.length - '.jsonl'.length);
      if (!_id.hasMatch(id)) continue;
      try {
        final (header, _) = await _readHeader(entity);
        if (header
            case {
              'format': 'way.walking.dataset',
              'schemaVersion': 1,
              'id': final String fileId,
              'startedAtUtcMillis': int _,
              'activityLabel': String _,
              'participantId': String _,
              'hand': String _,
              'durationNanos': int _,
              'actualSteps': int? _,
              'expectedSteps': int? _,
              'footfallOffsetsMs': List<Object?> _,
            }
            when fileId == id) {
          trials.add(SavedWalkingTrial(header));
        }
      } on FormatException {
        continue;
      } on FileSystemException {
        continue;
      }
    }
    return trials..sort(
      (a, b) => (b.header['startedAtUtcMillis'] as int).compareTo(
        a.header['startedAtUtcMillis'] as int,
      ),
    );
  }

  Future<void> save(
    WalkingCaptureSnapshot draft,
    WalkingTrialLabels labels,
    WalkingGroundTruth truth,
  ) async {
    if (draft.running ||
        draft.sampleCount == 0 ||
        draft.endReason == 'storageError') {
      throw StateError('There is no complete capture to save.');
    }
    final samples = await _file(draft.id, 'draft');
    final output = await _file(draft.id, 'jsonl');
    final info = Map.of(draft.metadata)
      ..remove('running')
      ..remove('orientation')
      ..remove('orientationTimestampNanos');
    await _write(output, {
      'type': 'metadata',
      'format': 'way.walking.dataset',
      'schemaVersion': 1,
      'clock': 'androidElapsedRealtimeNanos',
      'axes': {'x': 'screenRight', 'y': 'screenTop', 'z': 'outOfScreen'},
      'experimentalPosture': {
        'inclinationDegrees': [0, 90],
        'rollDegrees': [-35, 35],
        'rollAmbiguityBelowInclinationDegrees': 5,
        'heading': 'unrestricted',
      },
      ...info,
      ...labels.toJson(),
      ...truth.toJson(),
    }, samples.openRead());
    try {
      await samples.delete();
    } on FileSystemException {
      // The next capture also cleans up abandoned drafts.
    }
  }

  Future<void> updateTruth(String id, WalkingGroundTruth truth) async {
    final file = await _file(id, 'jsonl');
    final (header, byteOffset) = await _readHeader(file);
    await _write(file, {
      ...header,
      ...truth.toJson(),
    }, file.openRead(byteOffset));
  }

  Future<void> delete(String id, {bool draft = false}) async {
    final file = await _file(id, draft ? 'draft' : 'jsonl');
    if (await file.exists()) await file.delete();
  }

  Future<bool> export(String id) async =>
      await _files.invokeMethod<bool>(
        'exportWalking',
        '${_checkId(id)}.jsonl',
      ) ??
      false;

  Future<bool> exportZip(Iterable<String> ids) async =>
      await _files.invokeMethod<bool>('exportWalkingZip', [
        for (final id in ids.toSet()) '${_checkId(id)}.jsonl',
      ]) ??
      false;

  Future<File> _file(String id, String suffix) async =>
      File.fromUri((await _directory()).uri.resolve('${_checkId(id)}.$suffix'));

  String _checkId(String id) {
    if (!_id.hasMatch(id)) throw ArgumentError.value(id, 'recording ID');
    return id;
  }

  static Future<(Map<String, Object?>, int)> _readHeader(File file) async {
    final input = await file.open();
    try {
      final bytes = await input.read(_headerLimit);
      final end = bytes.indexOf(10);
      if (end < 0) throw const FormatException('Missing dataset header.');
      final decoded = jsonDecode(utf8.decode(bytes.sublist(0, end)));
      if (decoded is! Map<String, Object?>) {
        throw const FormatException('Invalid dataset header.');
      }
      return (decoded, end + 1);
    } finally {
      await input.close();
    }
  }

  static Future<void> _write(
    File file,
    Map<String, Object?> header,
    Stream<List<int>> samples,
  ) async {
    final partial = File('${file.path}.pending');
    final prefix = utf8.encode('${jsonEncode(header)}\n');
    if (prefix.length >= _headerLimit) {
      throw const FormatException('Dataset metadata is too large.');
    }
    try {
      final output = partial.openWrite();
      try {
        output.add(prefix);
        await output.addStream(samples);
        await output.flush();
      } finally {
        await output.close();
      }
      await partial.rename(file.path);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
  }
}
