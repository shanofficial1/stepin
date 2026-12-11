import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../engine/motion/motion_processor.dart';
import '../engine/motion/step_detector.dart';
import '../engine/motion/step_detector_config.dart';
import '../engine/motion/step_motion_session.dart';
import '../infrastructure/motion/motion_source.dart';
import '../infrastructure/motion/motion_trial_store.dart';

class StepTestController extends ChangeNotifier {
  StepTestController(
    this._events,
    this.store, {
    this.config = const StepDetectorConfig(),
  }) {
    unawaited(_loadTrials());
  }

  final Stream<MotionEvent> Function() _events;
  final MotionTrialStore store;
  final StepDetectorConfig config;
  final updates = ValueNotifier<int>(0);
  final _clock = Stopwatch()..start();
  StreamSubscription<MotionEvent>? _subscription;
  Timer? _timer;
  StepMotionSession? _session;
  _StepCapture? _capture;
  MotionTrial? _unsaved;
  List<SavedMotionTrial> _saved = [];
  int _operation = 0;
  int _listRevision = 0;
  int _clockNanos = 0;
  int _arrivalMicros = 0;
  bool _disposed = false;
  bool running = false;
  bool saving = false;
  bool replaying = false;
  bool listFailed = false;
  String? status;
  String? replayLabel;
  int? actualSteps;
  String activity = '';
  int? groundTruthSteps;

  StepDetector? get detector => _session?.detector;
  bool get saveFailed => _unsaved != null && !saving;
  bool get busy => running || saving || replaying;
  List<SavedMotionTrial> get saved => _saved;
  int get sampleCount => _capture?.samples.length ?? 0;
  int get _now =>
      _clockNanos + (_clock.elapsedMicroseconds - _arrivalMicros) * 1000;
  StepMotionState get motionState =>
      detector?.stateAt(running ? _now : _clockNanos) ??
      StepMotionState.unavailable;

  void start() {
    if (busy || saveFailed) return;
    _clearResult();
    status = 'Starting sensors…';
    running = true;
    final operation = ++_operation;
    _subscription = _events().listen(
      (event) {
        if (operation == _operation) _onEvent(event);
      },
      onError: (Object error) => _streamEnded(operation),
      onDone: () => _streamEnded(operation),
    );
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
      final session = StepMotionSession(
        accelerationSensor: trial.state.accelerationSource,
        config: config,
      );
      for (var index = 0; index < trial.samples.length; index++) {
        session.add(trial.samples[index]);
        if ((index + 1) % 512 == 0) {
          await Future<void>.delayed(Duration.zero);
          if (operation != _operation) return;
        }
      }
      session.detector.finish(trial.endNanos);
      _session = session;
      _clockNanos = trial.endNanos;
      actualSteps = trial.actualSteps;
      replayLabel = trial.label;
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
    _session = null;
    replayLabel = null;
    actualSteps = null;
    _clockNanos = 0;
    _arrivalMicros = _clock.elapsedMicroseconds;
  }

  void _onEvent(MotionEvent event) {
    switch (event) {
      case MotionState():
        if (event.session == null ||
            (_capture != null && event.session != _capture!.state.session)) {
          _stop(TrialEnd.interrupted, event.clockNanos, 'Collection paused');
          return;
        }
        if (_capture != null) return;
        final source = event.accelerationSource;
        if (source == null || !event.isStreaming(MotionSensor.rotationVector)) {
          _stop(
            TrialEnd.interrupted,
            event.clockNanos,
            source == null
                ? 'Acceleration sensor unavailable'
                : 'Rotation vector unavailable',
          );
          return;
        }
        _anchor(event.clockNanos);
        _session = StepMotionSession(
          accelerationSensor: source,
          config: config,
        );
        _capture = _StepCapture(event, _session!, DateTime.now());
        status = event.isStreaming(MotionSensor.gyroscope)
            ? 'Recording'
            : 'Recording · Gyroscope unavailable';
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
      case MotionBatch():
        final capture = _capture;
        if (capture == null || capture.state.session != event.session) return;
        _anchor(event.clockNanos);
        for (final sample in event.inTimestampOrder()) {
          final time = sample.timestampNanos;
          if (time >= capture.limitNanos) {
            _stop(
              TrialEnd.limitReached,
              capture.limitNanos,
              'Recording limit reached',
            );
            break;
          }
          if (!capture.state.isStreaming(sample.sensor) ||
              time < capture.startNanos ||
              time > event.clockNanos ||
              !sample.isValid) {
            capture.rejectedSamples++;
            continue;
          }
          capture.samples.add(sample);
          capture.latestSampleNanos = math.max(capture.latestSampleNanos, time);
          if (capture.session.add(sample) case final decision?) {
            capture.decisions.add(decision);
          }
          if (capture.samples.length == MotionTrial.sampleLimit) {
            _stop(TrialEnd.limitReached, time, 'Recording limit reached');
            break;
          }
        }
    }
  }

  void _anchor(int nanos) {
    _clockNanos = nanos;
    _arrivalMicros = _clock.elapsedMicroseconds;
  }

  void _streamEnded(int operation) {
    if (operation == _operation) {
      _stop(TrialEnd.interrupted, _now, 'Sensor stream disconnected');
    }
  }

  void _stop(TrialEnd end, int time, String message) {
    if (!running) return;
    _operation++;
    running = false;
    _timer?.cancel();
    _timer = null;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) unawaited(_cancel(subscription));
    final capture = _capture;
    _capture = null;
    status = message;
    _clockNanos = time;
    if (capture != null) {
      final endNanos = math.max(
        math.max(capture.startNanos, capture.latestSampleNanos),
        time,
      );
      if (capture.session.detector.finish(endNanos) case final decision?) {
        capture.decisions.add(decision);
      }
      unawaited(
        _save(capture.trial(end, endNanos, activity, groundTruthSteps)),
      );
    } else {
      _notify();
    }
  }

  Future<void> _cancel(StreamSubscription<MotionEvent> subscription) async {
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

class _StepCapture {
  _StepCapture(this.state, this.session, this.startedAt)
    : startNanos = state.startNanos ?? state.clockNanos;

  final MotionState state;
  final StepMotionSession session;
  final DateTime startedAt;
  final int startNanos;
  int get limitNanos => startNanos + MotionTrial.durationLimitNanos;
  int latestSampleNanos = 0;
  int rejectedSamples = 0;
  final samples = <MotionSample>[];
  final decisions = <StepDecision>[];

  MotionTrial trial(
    TrialEnd end,
    int endNanos,
    String activity,
    int? actualSteps,
  ) {
    final detector = session.detector;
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
      rejectedSamples: rejectedSamples,
      stepAnalysis: {
        'detectorRevision': StepDetectorConfig.revision,
        'acceptedSteps': detector.acceptedCount,
        'detectedCandidates': detector.detectedCount,
        'rejectedCandidates': detector.rejectedCount,
        'decisions': [
          for (final event in decisions)
            {
              'outcome': event.outcome.name,
              'candidateId': event.candidateId,
              'startNanos': event.startNanos,
              'latencyNanos': event.latencyNanos,
              'peak': event.peak,
              'valley': event.valley,
              'verticalEnergy': event.verticalEnergy,
              'horizontalEnergy': event.horizontalEnergy,
              'angularSweep': event.angularSweep,
              'orientationChange': event.orientationChange,
              'rotationDetected': event.rotationDetected,
              'rotationCoupling': event.rotationCoupling,
              'waveformVariation': event.waveformVariation,
              'reason': event.reason.name,
              'timestampNanos': event.timestampNanos,
              'decisionNanos': event.decisionNanos,
              'amplitude': event.amplitude,
              'durationNanos': event.durationNanos,
              'confidence': event.confidence,
              'verticalRms': event.verticalRms,
              'horizontalRms': event.horizontalRms,
              'gyroscopeEnergy': event.gyroscopeEnergy,
              'threshold': event.threshold,
            },
        ],
      },
    );
  }
}
