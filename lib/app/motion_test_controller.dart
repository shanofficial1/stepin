import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../engine/motion/motion_processor.dart';
import '../infrastructure/motion/motion_source.dart';
import '../infrastructure/motion/motion_trial_store.dart';

typedef MotionTracePoint = ({int timestampNanos, double? vertical});

class MotionTestController extends ChangeNotifier {
  MotionTestController(
    Stream<MotionEvent> events,
    this.store, {
    int Function()? clockMicros,
  }) : _clockMicros = clockMicros ?? _startClock() {
    _subscription = events.listen(_onEvent, onError: _onError, onDone: _onDone);
    unawaited(_loadTrials());
  }

  static const traceDurationNanos = 4000000000;
  static const traceCapacity = 256;
  static const liveAgeNanos = 250000000;
  static const trialDurationNanos = MotionTrial.durationLimitNanos;
  static const trialCapacity = MotionTrial.sampleLimit;

  final MotionTrialStore store;
  late final StreamSubscription<MotionEvent> _subscription;
  final int Function() _clockMicros;
  final _trace = ListQueue<MotionTracePoint>();
  MotionProcessor _processor = MotionProcessor();
  int _lastSession = 0;
  int _nativeNanos = 0;
  int _anchorMicros = 0;
  int _listRevision = 0;
  Timer? _refresh;
  MotionState? _state;
  MotionSample? _gyro;
  VerticalAcceleration? _vertical;
  _Recording? _recording;
  MotionTrial? _lastTrial;
  var _saved = <SavedMotionTrial>[];
  bool _disposed = false;
  bool _saving = false;
  bool _saveFailed = false;
  bool _listFailed = false;
  bool _streamFailed = false;

  MotionState? get state => _state;
  bool get streamFailed => _streamFailed;
  bool get recording => _recording != null;
  int get recordedSamples => _recording?.samples.length ?? 0;
  MotionTrial? get lastTrial => _lastTrial;
  List<SavedMotionTrial> get saved => _saved;
  bool get saving => _saving;
  bool get saveFailed => _saveFailed;
  bool get listFailed => _listFailed;
  bool get canStart => _refresh != null && !recording && !saving && !saveFailed;
  int get nowNanos => _nativeNanos + (_clockMicros() - _anchorMicros) * 1000;
  Iterable<MotionTracePoint> get trace => _trace;

  static int Function() _startClock() {
    final clock = Stopwatch()..start();
    return () => clock.elapsedMicroseconds;
  }

  MotionSensor? get accelerationSource => _state?.accelerationSource;

  VerticalAcceleration? get latestAcceleration => _vertical;
  double? get rotationRate {
    final gyro = _gyro;
    if (gyro == null || nowNanos - gyro.timestampNanos > liveAgeNanos) {
      return null;
    }
    return MotionProcessor.vectorMagnitude(gyro);
  }

  void start(String label, int? steps) {
    if (!canStart || label.trim().isEmpty) return;
    _lastTrial = null;
    _recording = _Recording(
      label.trim(),
      steps,
      DateTime.now().toUtc(),
      nowNanos,
      _state!,
    );
    notifyListeners();
  }

  void setRecordingSteps(int? steps) => _recording?.steps = steps;

  void stop() => _finish(TrialEnd.stopped, nowNanos);

  void saveSteps(int steps) {
    final trial = _lastTrial;
    if (trial == null || _saving || steps < 0) return;
    _lastTrial = trial.withSteps(steps);
    unawaited(_save(_lastTrial!));
  }

  void retrySave() {
    if (_saveFailed && !_saving && _lastTrial != null) {
      unawaited(_save(_lastTrial!));
    }
  }

  void _onEvent(MotionEvent event) {
    switch (event) {
      case MotionState():
        final session = event.session;
        if (session != null && session <= _lastSession) return;
        if (session != null) _lastSession = session;
        _finish(TrialEnd.interrupted, event.clockNanos, notify: false);
        _resetLive();
        _state = event;
        _streamFailed = false;
        _anchor(event.clockNanos);
        if (session != null &&
            event.sensors.containsValue(SensorAvailability.streaming)) {
          _refresh = Timer.periodic(
            const Duration(milliseconds: 100),
            (_) => _tick(),
          );
        }
        notifyListeners();
      case MotionBatch():
        if (_state?.session != event.session) return;
        _anchor(event.clockNanos);
        _process(event);
    }
  }

  void _process(MotionBatch batch) {
    final source = accelerationSource;
    final state = _state!;
    for (final sample in batch.inTimestampOrder()) {
      final capture = _recording;
      final withinTrial =
          capture != null && sample.timestampNanos >= capture.startNanos;
      if (withinTrial &&
          sample.timestampNanos > capture.startNanos + trialDurationNanos) {
        _finish(TrialEnd.limitReached, capture.startNanos + trialDurationNanos);
      }
      final accepted =
          state.isStreaming(sample.sensor) &&
          sample.timestampNanos >= (state.startNanos ?? 0) &&
          sample.timestampNanos <= batch.clockNanos &&
          _processor.accept(sample);
      if (_recording == capture && withinTrial) {
        if (accepted) {
          capture.samples.add(sample);
          if (capture.samples.length == trialCapacity) {
            _finish(TrialEnd.limitReached, sample.timestampNanos);
          }
        } else {
          capture.rejected++;
        }
      }
      if (!accepted) continue;
      if (sample.sensor == MotionSensor.gyroscope) _gyro = sample;
      if (sample.sensor == source) {
        final projected = _processor.verticalAcceleration(sample);
        _vertical = projected;
        if (_trace.length == traceCapacity) _trace.removeFirst();
        _trace.addLast((
          timestampNanos: sample.timestampNanos,
          vertical: projected.metersPerSecondSquared,
        ));
      }
    }
  }

  void _anchor(int clockNanos) {
    _nativeNanos = clockNanos;
    _anchorMicros = _clockMicros();
  }

  void _tick() {
    final time = nowNanos;
    while (_trace.isNotEmpty &&
        time - _trace.first.timestampNanos > traceDurationNanos) {
      _trace.removeFirst();
    }
    final capture = _recording;
    if (capture != null && time - capture.startNanos >= trialDurationNanos) {
      _finish(
        TrialEnd.limitReached,
        capture.startNanos + trialDurationNanos,
        notify: false,
      );
    }
    notifyListeners();
  }

  void _finish(TrialEnd end, int endNanos, {bool notify = true}) {
    final capture = _recording;
    if (capture == null) return;
    _recording = null;
    final lastSampleNanos = capture.samples.fold(
      capture.startNanos,
      (latest, sample) => math.max(latest, sample.timestampNanos),
    );
    final trial = _lastTrial = MotionTrial(
      label: capture.label,
      actualSteps: capture.steps,
      startedAtUtc: capture.startedAtUtc,
      startNanos: capture.startNanos,
      endNanos: math.max(lastSampleNanos, endNanos),
      end: end,
      state: capture.state,
      samples: List.unmodifiable(capture.samples),
      rejectedSamples: capture.rejected,
    );
    unawaited(_save(trial, notify: notify));
  }

  Future<void> _save(MotionTrial trial, {bool notify = true}) async {
    _saving = true;
    _saveFailed = false;
    if (notify) _notify();
    try {
      await store.save(trial);
      if (!_disposed) await _loadTrials(notify: false);
    } catch (_) {
      _saveFailed = true;
    } finally {
      _saving = false;
      _notify();
    }
  }

  Future<void> _loadTrials({bool notify = true}) async {
    final revision = ++_listRevision;
    try {
      final saved = await store.list();
      if (_disposed || revision != _listRevision) return;
      _saved = saved;
      _listFailed = false;
    } catch (_) {
      if (_disposed || revision != _listRevision) return;
      _listFailed = true;
    }
    if (notify) _notify();
  }

  void _resetLive() {
    _refresh?.cancel();
    _refresh = null;
    _gyro = null;
    _vertical = null;
    _processor = MotionProcessor();
    _trace.clear();
  }

  void _onError(Object error) => _onDone();

  void _onDone() {
    _finish(TrialEnd.interrupted, nowNanos, notify: false);
    _state = null;
    _streamFailed = true;
    _resetLive();
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _finish(TrialEnd.interrupted, nowNanos, notify: false);
    _resetLive();
    unawaited(_subscription.cancel());
    super.dispose();
  }
}

class _Recording {
  _Recording(
    this.label,
    this.steps,
    this.startedAtUtc,
    this.startNanos,
    this.state,
  );

  final String label;
  int? steps;
  final DateTime startedAtUtc;
  final int startNanos;
  final MotionState state;
  final samples = <MotionSample>[];
  int rejected = 0;
}
