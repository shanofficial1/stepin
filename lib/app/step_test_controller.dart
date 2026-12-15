import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../engine/motion/experimental_step_cycles.dart';
import '../engine/motion/motion_processor.dart';
import '../engine/motion/step_detector.dart';
import '../engine/motion/step_detector_config.dart';
import '../engine/motion/step_motion_session.dart';
import '../infrastructure/motion/motion_source.dart';
import '../infrastructure/motion/motion_trial_store.dart';
import '../infrastructure/motion/native_step_source.dart';
import 'step_cycle_replay.dart';
import 'step_trial_analysis.dart';

class StepTestController extends ChangeNotifier {
  StepTestController(
    this._events,
    this.store, {
    this.config = const StepDetectorConfig(),
    this._nativeEvents,
  }) {
    unawaited(_loadTrials());
  }

  final Stream<MotionEvent> Function() _events;
  final Stream<NativeStepEvent> Function()? _nativeEvents;
  final MotionTrialStore store;
  final StepDetectorConfig config;
  final updates = ValueNotifier<int>(0);
  final _clock = Stopwatch()..start();
  StreamSubscription<MotionEvent>? _subscription;
  StreamSubscription<NativeStepEvent>? _nativeSubscription;
  Timer? _timer, _countdownTimer;
  MotionState? _sourceState;
  _StepCapture? _capture;
  MotionTrial? _unsaved;
  List<SavedMotionTrial> _saved = [];
  int _operation = 0;
  int _listRevision = 0;
  int _clockNanos = 0;
  int _arrivalMicros = 0;
  bool _disposed = false;
  bool _waitedForCountdown = false;
  bool running = false;
  bool saving = false;
  bool replaying = false;
  bool listFailed = false;
  bool comparisonEnabled = false;
  bool includeRevision3 = false;
  bool includeRevision4 = false;
  bool includeRelaxed = false;
  StepCycleForest? cycleForest;
  int cycleBufferMs = 40;
  ExperimentalStepCycles? stepCycles;
  StepAblation? ablation;
  StepTrialAnalysis? analysis;
  NativeStepTrial? nativeTrial;
  int? trialStartNanos, trialEndNanos;
  int countdownSeconds = 0;
  String? status;
  String? replayLabel, replayId;
  int? actualSteps;
  String activity = 'Stationary';
  int? groundTruthSteps;
  List<int> footfallOffsetsMs = const [];
  List<int> _replayFootfalls = const [];
  Map<String, Object?>? recordedFunnel;
  Map<MotionSensor, SensorAvailability> trialSensors = const {};

  StepDetector? get detector => analysis?.baseline.detector;
  bool get saveFailed => _unsaved != null && !saving;
  bool get busy => running || saving || replaying;
  List<SavedMotionTrial> get saved => _saved;
  int get sampleCount => _capture?.samples.length ?? 0;
  int get _now =>
      _clockNanos + (_clock.elapsedMicroseconds - _arrivalMicros) * 1000;
  int get trialNowNanos => trialEndNanos ?? _now;
  List<int> get footfalls => trialStartNanos == null
      ? const []
      : !running && footfallOffsetsMs.isEmpty
      ? _replayFootfalls
      : _footfallsBefore(trialNowNanos);
  StepMotionState get motionState =>
      detector?.stateAt(trialNowNanos) ?? StepMotionState.unavailable;

  void start({int countdown = 0}) {
    if (busy || saveFailed) return;
    _clearResult();
    _waitedForCountdown = countdown > 0;
    countdownSeconds = countdown;
    status = countdown > 0 ? 'Get ready' : 'Starting sensors…';
    running = true;
    final operation = ++_operation;
    if (comparisonEnabled && _nativeEvents != null) {
      final native = nativeTrial = NativeStepTrial();
      _nativeSubscription = _nativeEvents().listen(
        (event) {
          if (operation == _operation) native.add(event);
        },
        onError: (Object _) {
          if (operation == _operation) native.disconnected = true;
        },
        onDone: () {
          if (operation == _operation) native.disconnected = true;
        },
      );
    }
    _subscription = _events().listen(
      (event) {
        if (operation == _operation) _onEvent(event);
      },
      onError: (Object _) => _streamEnded(operation),
      onDone: () => _streamEnded(operation),
    );
    if (countdown > 0) {
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!running || operation != _operation) {
          timer.cancel();
          return;
        }
        countdownSeconds--;
        if (countdownSeconds == 0) {
          timer.cancel();
          _countdownTimer = null;
          _begin();
        }
        _notify();
      });
    }
    _notify();
  }

  void stop() => _stop(TrialEnd.stopped, _now, 'Step test stopped');

  void reset() {
    if (busy || saveFailed) return;
    _clearResult();
    status = null;
    _notify();
  }

  void retrySave() {
    if (saveFailed) unawaited(_save(_unsaved!));
  }

  Future<void> saveGroundTruth(
    MotionTrial trial,
    int? steps,
    List<int> offsets,
  ) async {
    if (busy || saveFailed) throw StateError('Step Test is busy');
    final updated = annotateStepRecording(trial, steps, offsets);
    saving = true;
    _notify();
    try {
      await store.save(updated);
      if (_disposed) return;
      if (replayId == trial.id ||
          (trialStartNanos == trial.startNanos &&
              trialEndNanos == trial.endNanos)) {
        actualSteps = updated.actualSteps;
        _replayFootfalls = recordedFootfalls(updated);
        footfallOffsetsMs = const [];
      }
      await _loadTrials(notify: false);
    } finally {
      saving = false;
      _notify();
    }
  }

  Future<void> replay(SavedMotionTrial summary) async {
    if (busy || saveFailed) return;
    final operation = ++_operation;
    _clearResult();
    replaying = true;
    status = 'Replaying ${summary.label}…';
    _notify();
    try {
      final trial = await store.read(summary.id);
      if (operation != _operation) return;
      final replay = await analyzeRecording(
        trial,
        config: config,
        comparison: comparisonEnabled,
        includeRevision3: includeRevision3,
        includeRevision4: includeRevision4,
        includeRelaxed: includeRelaxed,
        ablation: ablation,
        cancelled: () => operation != _operation,
      );
      if (replay == null || operation != _operation) return;
      final cycles = comparisonEnabled
          ? createExperimentalStepCycles(
              trial.state,
              trial.startNanos,
              cycleBufferMs,
              cycleForest,
            )
          : null;
      if (cycles != null) {
        await replayStepCycles(
          trial,
          cycles,
          cancelled: () => operation != _operation,
        );
        if (operation != _operation) return;
      }
      stepCycles = cycles;
      analysis = replay;
      nativeTrial = NativeStepTrial.fromJson(
        trial.stepAnalysis?['nativeReferences'],
      );
      trialStartNanos = trial.startNanos;
      trialEndNanos = trial.endNanos;
      _clockNanos = trial.endNanos;
      actualSteps = trial.actualSteps;
      _replayFootfalls = recordedFootfalls(trial);
      recordedFunnel = trial.stepAnalysis?['funnel'] as Map<String, Object?>?;
      trialSensors = trial.state.sensors;
      replayLabel = trial.label;
      replayId = trial.id;
      status = 'Replay complete';
    } catch (_) {
      if (operation == _operation) status = 'Could not replay this recording';
    } finally {
      if (operation == _operation) {
        replaying = false;
        _notify();
      }
    }
  }

  void _clearResult() {
    analysis = null;
    stepCycles = null;
    nativeTrial = null;
    _sourceState = null;
    trialStartNanos = trialEndNanos = null;
    replayLabel = null;
    replayId = null;
    recordedFunnel = null;
    trialSensors = const {};
    actualSteps = null;
    _replayFootfalls = const [];
    _clockNanos = 0;
    _arrivalMicros = _clock.elapsedMicroseconds;
  }

  void _begin() {
    final state = _sourceState;
    if (_capture != null || countdownSeconds > 0) return;
    if (state == null) {
      status = 'Starting sensors…';
      return;
    }
    final source = state.accelerationSource;
    trialSensors = state.sensors;
    final orientationAvailable = state.isStreaming(MotionSensor.rotationVector);
    if (!comparisonEnabled && (source == null || !orientationAvailable)) {
      _stop(
        TrialEnd.interrupted,
        state.clockNanos,
        source == null
            ? 'Acceleration sensor unavailable'
            : 'Rotation vector unavailable',
      );
      return;
    }
    final start = trialStartNanos = _waitedForCountdown
        ? math.max(state.startNanos ?? state.clockNanos, _now)
        : state.startNanos ?? state.clockNanos;
    final run = analysis = StepTrialAnalysis(
      source,
      config: config,
      comparison: comparisonEnabled,
      includeRevision3: includeRevision3,
      includeRevision4: includeRevision4,
      includeRelaxed: includeRelaxed,
      relaxedSource: state.isStreaming(MotionSensor.linearAcceleration)
          ? MotionSensor.linearAcceleration
          : source,
      ablation: ablation,
      captureFrames: true,
    );
    final cycles = stepCycles = comparisonEnabled
        ? createExperimentalStepCycles(state, start, cycleBufferMs, cycleForest)
        : null;
    _capture = _StepCapture(state, run, DateTime.now(), start, cycles);
    status = source == null
        ? 'Recording · Acceleration unavailable'
        : !orientationAvailable
        ? 'Recording · Rotation vector unavailable'
        : !state.isStreaming(MotionSensor.gyroscope)
        ? 'Recording · Gyroscope unavailable'
        : 'Recording';
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final capture = _capture;
      if (capture != null && _now >= capture.limitNanos) {
        _stop(
          TrialEnd.limitReached,
          capture.limitNanos,
          'Recording limit reached',
        );
      } else {
        updates.value++;
      }
    });
    _notify();
  }

  void _onEvent(MotionEvent event) {
    switch (event) {
      case MotionState():
        if (event.session == null ||
            (_sourceState != null && event.session != _sourceState!.session)) {
          _stop(TrialEnd.interrupted, event.clockNanos, 'Collection paused');
          return;
        }
        if (_sourceState != null) return;
        _sourceState = event;
        _anchor(event.clockNanos);
        _begin();
      case MotionBatch():
        if (_sourceState?.session != event.session) return;
        _anchor(event.clockNanos);
        final capture = _capture;
        if (capture == null) return;
        capture.batchCount++;
        final ordered = event.inTimestampOrder();
        if (!identical(ordered, event.samples)) capture.reorderedBatchCount++;
        final cycleRows = capture.cycles == null
            ? null
            : Map<MotionSample, int>.identity();
        int? stopAt;
        for (final sample in ordered) {
          final time = sample.timestampNanos;
          if (time >= capture.limitNanos) {
            stopAt = capture.limitNanos;
            break;
          }
          final exclusion = time < capture.startNanos
              ? 'beforeTrial'
              : time > event.clockNanos
              ? 'afterBatchClock'
              : !capture.state.isStreaming(sample.sensor)
              ? 'sensorNotStreaming'
              : !sample.isValid
              ? 'invalidValues'
              : null;
          capture.analysis.add(sample, exclusion: exclusion);
          if (exclusion != null) {
            capture.recordDiscard(sample, exclusion, event.clockNanos);
            continue;
          }
          cycleRows?[sample] = capture.samples.length;
          capture.samples.add(sample);
          capture.latestSampleNanos = math.max(capture.latestSampleNanos, time);
          if (capture.samples.length == MotionTrial.sampleLimit) {
            stopAt = time;
            break;
          }
        }
        if (cycleRows != null) {
          capture.cycleBatches.add(event, cycleRows, capture.cycles!);
        }
        if (stopAt != null) {
          _stop(TrialEnd.limitReached, stopAt, 'Recording limit reached');
        }
    }
  }

  void _anchor(int nanos) {
    if (nanos < _clockNanos) return;
    _clockNanos = nanos;
    _arrivalMicros = _clock.elapsedMicroseconds;
  }

  void _streamEnded(int operation) {
    if (operation == _operation) {
      _stop(TrialEnd.interrupted, _now, 'Sensor stream disconnected');
    }
  }

  List<int> _footfallsBefore(int end) => [
    for (final offset in footfallOffsetsMs)
      if (trialStartNanos! + offset * 1000000 <= end)
        trialStartNanos! + offset * 1000000,
  ];

  void _stop(TrialEnd end, int time, String message) {
    if (!running) return;
    _operation++;
    running = false;
    _timer?.cancel();
    _timer = null;
    _countdownTimer?.cancel();
    _countdownTimer = null;
    countdownSeconds = 0;
    final subscription = _subscription;
    final native = _nativeSubscription;
    _subscription = null;
    _nativeSubscription = null;
    if (subscription != null) unawaited(_cancel(subscription));
    if (native != null) unawaited(_cancel(native));
    final capture = _capture;
    _capture = null;
    status = message;
    _clockNanos = time;
    if (capture != null) {
      final endNanos = trialEndNanos = math.max(
        math.max(capture.startNanos, capture.latestSampleNanos),
        time,
      );
      capture.analysis.finish(endNanos);
      capture.cycles?.finish(endNanos);
      actualSteps = groundTruthSteps;
      final footfalls = _footfallsBefore(endNanos);
      final validAnnotations =
          footfalls.length == footfallOffsetsMs.length &&
          (actualSteps == null || footfalls.length <= actualSteps!);
      if (!validAnnotations) {
        status = '$message. Review footfall times in Saved recordings.';
      }
      _replayFootfalls = validAnnotations ? footfalls : const [];
      unawaited(
        _save(
          capture.trial(
            end,
            endNanos,
            activity,
            actualSteps,
            _replayFootfalls,
            nativeTrial,
          ),
        ),
      );
    } else {
      _notify();
    }
  }

  Future<void> _cancel(StreamSubscription<Object?> subscription) async {
    try {
      await subscription.cancel();
    } catch (_) {
      // The operation ID has already retired callbacks from this subscription.
    }
  }

  Future<void> _save(MotionTrial trial) async {
    saving = true;
    _unsaved = trial;
    _notify();
    try {
      await store.save(trial);
      _unsaved = null;
      if (!_disposed) await _loadTrials(notify: false);
    } catch (_) {
      // Keep the bounded trial in memory for Retry save.
    } finally {
      saving = false;
      _notify();
    }
  }

  Future<void> _loadTrials({bool notify = true}) async {
    final revision = ++_listRevision;
    try {
      final trials = await store.list();
      if (_disposed || revision != _listRevision) return;
      _saved = trials;
      listFailed = false;
    } catch (_) {
      if (_disposed || revision != _listRevision) return;
      listFailed = true;
    }
    if (notify) _notify();
  }

  void _notify() {
    if (_disposed) return;
    updates.value++;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _operation++;
    _stop(TrialEnd.interrupted, _now, 'Collection paused');
    updates.dispose();
    super.dispose();
  }
}

int? parseStepCount(String text) {
  if (text.trim().isEmpty) return null;
  final count = int.tryParse(text.trim(), radix: 10);
  if (count == null || count < 0) {
    throw const FormatException('Enter a whole count of zero or more.');
  }
  return count;
}

List<int> parseFootfallOffsets(String text) {
  if (text.trim().isEmpty) return const [];
  final tokens = text.split(',');
  if (tokens.length > 500) {
    throw const FormatException('Use at most 500 footfalls.');
  }
  final offsets = <int>{};
  for (final token in tokens) {
    final offset = int.tryParse(token.trim(), radix: 10);
    if (offset == null ||
        offset < 0 ||
        offset > 60000 ||
        !offsets.add(offset)) {
      throw const FormatException(
        'Enter distinct whole milliseconds from 0 to 60000.',
      );
    }
  }
  return offsets.toList()..sort();
}

MotionTrial annotateStepRecording(
  MotionTrial trial,
  int? steps,
  List<int> offsets,
) {
  final duration = trial.endNanos - trial.startNanos;
  if ((steps != null && steps < 0) ||
      (steps != null && offsets.length > steps) ||
      offsets.length > 500 ||
      offsets.toSet().length != offsets.length ||
      offsets.any((offset) => offset < 0 || offset * 1000000 > duration)) {
    throw const FormatException(
      'Footfall times must fit the trial duration and count.',
    );
  }
  final times =
      offsets.map((offset) => trial.startNanos + offset * 1000000).toList()
        ..sort();
  final count = steps;
  final analysis = trial.stepAnalysis;
  final algorithms = analysis?['algorithms'];
  return trial.withGroundTruth(count, {
    ...?analysis,
    'groundTruthFootfallNanos': times,
    'groundTruthSource': steps != null ? 'manual' : 'unknown',
    if (algorithms is List)
      'algorithms': [
        for (final row in algorithms.whereType<Map<String, Object?>>())
          {
            ...row,
            'countError': count == null || row['acceptedSteps'] is! int
                ? null
                : (row['acceptedSteps'] as int) - count,
            'absoluteCountError': count == null || row['acceptedSteps'] is! int
                ? null
                : ((row['acceptedSteps'] as int) - count).abs(),
            'contactLatency': _archivedContactLatency(
              row['decisions'],
              times,
            )?.toJson(),
          },
      ],
  });
}

StepLatency? _archivedContactLatency(Object? decisions, List<int> times) {
  if (decisions is! List || times.isEmpty) return null;
  return stepLatency(times, [
    for (final event in decisions)
      if (event case {
        'outcome': 'accepted',
        'timestampNanos': final int stamp,
        'decisionNanos': final int delivered,
      })
        (stamp: stamp, delivered: delivered),
  ]);
}

Future<StepTrialAnalysis?> analyzeRecording(
  MotionTrial trial, {
  StepDetectorConfig config = const StepDetectorConfig(),
  bool comparison = true,
  StepAblation? ablation,
  bool captureFrames = false,
  bool includeRevision3 = false,
  bool includeRevision4 = false,
  bool includeRelaxed = false,
  bool Function()? cancelled,
}) async {
  final analysis = StepTrialAnalysis(
    trial.state.accelerationSource,
    config: config,
    comparison: comparison,
    ablation: ablation,
    captureFrames: captureFrames,
    includeRevision3: includeRevision3,
    includeRevision4: includeRevision4,
    includeRelaxed: includeRelaxed,
    relaxedSource: trial.state.isStreaming(MotionSensor.linearAcceleration)
        ? MotionSensor.linearAcceleration
        : trial.state.accelerationSource,
  );
  for (var index = 0; index < trial.samples.length; index++) {
    analysis.add(trial.samples[index]);
    if ((index + 1) % 512 == 0) {
      await Future<void>.delayed(Duration.zero);
      if (cancelled?.call() == true) return null;
    }
  }
  analysis.finish(trial.endNanos);
  return analysis;
}

List<int> recordedFootfalls(MotionTrial trial) {
  final raw = trial.stepAnalysis?['groundTruthFootfallNanos'];
  if (raw is! List) return const [];
  return raw
      .whereType<int>()
      .where((time) => time >= trial.startNanos && time <= trial.endNanos)
      .toSet()
      .toList()
    ..sort();
}

class _StepCapture {
  _StepCapture(
    this.state,
    this.analysis,
    this.startedAt,
    this.startNanos,
    this.cycles,
  );

  final MotionState state;
  final StepTrialAnalysis analysis;
  final DateTime startedAt;
  final ExperimentalStepCycles? cycles;
  final cycleBatches = StepCycleBatchLog();
  final int startNanos;
  int get limitNanos => startNanos + MotionTrial.durationLimitNanos;
  int latestSampleNanos = 0;
  int batchCount = 0;
  int reorderedBatchCount = 0;
  final samples = <MotionSample>[];
  final discardedExamples = <Map<String, Object?>>[];

  void recordDiscard(MotionSample sample, String reason, int batchNanos) {
    if (discardedExamples.length >= 256) return;
    discardedExamples.add({
      'sensor': sample.sensor.name,
      'reason': reason,
      'timestampNanos': sample.timestampNanos,
      'arrivalNanos': sample.arrivalNanos,
      'batchNanos': batchNanos,
      if (sample.accuracy != null) 'androidAccuracy': sample.accuracy,
      'values': [
        for (final value in sample.values)
          value.isFinite ? value : value.toString(),
      ],
    });
  }

  MotionTrial trial(
    TrialEnd end,
    int endNanos,
    String activity,
    int? actualSteps,
    List<int> footfalls,
    NativeStepTrial? native,
  ) {
    final baseline = analysis.baseline;
    final time = startedAt.toIso8601String().substring(11, 19);
    return MotionTrial(
      label: activity.trim().isEmpty ? 'Step Test $time' : activity.trim(),
      actualSteps: actualSteps,
      startedAtUtc: startedAt.toUtc(),
      startNanos: startNanos,
      endNanos: endNanos,
      end: end,
      state: state,
      samples: samples,
      rejectedSamples: analysis.discardedSamples,
      stepAnalysis: {
        'detectorRevision': StepDetectorConfig.revision,
        'acceptedSteps': baseline.detector.acceptedCount,
        'detectedCandidates': baseline.detector.detectedCount,
        'rejectedCandidates': baseline.detector.rejectedCount,
        'funnel': {
          ...analysis.funnel(),
          'batches': batchCount,
          'reorderedBatches': reorderedBatchCount,
        },
        'groundTruthFootfallNanos': footfalls,
        'groundTruthSource': actualSteps == null ? 'unknown' : 'manual',
        'algorithms': [
          for (final run in analysis.runs)
            {
              ...run.summary(actualSteps, footfalls),
              'decisions': run.decisions.map(stepDecisionFields).toList(),
            },
        ],
        'discardedExamples': discardedExamples,
        if (cycles case final experiment?) ...{
          'stepCycleInput': cycleBatches.toJson(),
          'stepCycleExperiment': {
            ...experiment.summary(),
            'featureColumns': cycleFeatureNames,
            'decisions': experiment.decisions
                .map(ExperimentalStepCycles.decisionJson)
                .toList(),
          },
        },
        'processedFrameColumns': [
          'timestampNanos',
          'orientation',
          'orientationAgeNanos',
          'gyroAgeNanos',
          'worldX',
          'worldY',
          'worldZ',
          'filteredVertical',
          'amplitudeThreshold',
          'candidateId',
          'inputStage',
          'gyroPropagated',
        ],
        'processedFrames': [
          for (final frame in baseline.frames) _processed(frame),
        ],
        if (native != null) 'nativeReferences': native.toJson(),
      },
    );
  }

  List<Object?> _processed(ProcessedMotionFrame frame) {
    final gyro = frame.gyroscope;
    final aligned = frame.aligned;
    return [
      frame.acceleration.timestampNanos,
      aligned.orientation.name,
      aligned.orientationAgeNanos,
      gyro == null
          ? null
          : frame.acceleration.timestampNanos - gyro.timestampNanos,
      aligned.worldLinear?.x,
      aligned.worldLinear?.y,
      aligned.worldLinear?.z,
      frame.filtered,
      frame.threshold,
      frame.candidateId,
      frame.inputStage?.name,
      aligned.gyroProjected,
    ];
  }
}
