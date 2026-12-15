import 'dart:async';

import 'package:flutter/services.dart';

import '../../engine/motion/motion_processor.dart';
import 'motion_source.dart';

final _shared = _SharedMotionEvents();

Stream<MotionEvent> androidMotionEvents() => _shared.events();

class _SharedMotionEvents {
  late final _events = StreamController<MotionEvent>.broadcast(
    sync: true,
    onListen: _connect,
    onCancel: _disconnect,
  );
  StreamSubscription<MotionEvent>? _subscription;
  MotionState? _state;
  int _clock = 0;
  int _generation = 0;

  Stream<MotionEvent> events() => Stream.multi((output) {
    final state = _state;
    final subscription = _events.stream.listen(
      output.addSync,
      onError: output.addErrorSync,
      onDone: output.closeSync,
    );
    output.onCancel = subscription.cancel;
    if (state != null) {
      output.addSync(
        MotionState(
          _clock,
          sensors: state.sensors,
          device: state.device,
          session: state.session,
          startNanos: state.session == null ? null : _clock,
        ),
      );
    }
  }, isBroadcast: true);

  void _connect() {
    final generation = ++_generation;
    _subscription = _nativeEvents().listen(
      (event) {
        if (generation != _generation) return;
        _clock = event.clockNanos;
        if (event is MotionState) _state = event;
        _events.add(event);
      },
      onError: (Object error, StackTrace stack) {
        if (generation == _generation) _events.addError(error, stack);
      },
    );
  }

  void _disconnect() {
    _generation++;
    _state = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }
}

Stream<MotionEvent> _nativeEvents() =>
    const EventChannel('com.way.indoornav.way/motion/events')
        .receiveBroadcastStream()
        .map(
          (event) => switch (event) {
            {
              'kind': 'state',
              'session': final int? session,
              'startNanos': final int? start,
              'clockNanos': final int clock,
              'sensors': final Map<Object?, Object?> sensors,
              'device': final Map<Object?, Object?> device,
            } =>
              MotionState(
                clock,
                session: session,
                startNanos: start,
                sensors: {
                  for (final sensor in MotionSensor.values)
                    if (sensors[sensor.name] case final String availability)
                      sensor: SensorAvailability.values.byName(availability),
                },
                device: Map<String, Object?>.from(device),
              ),
            {
              'kind': 'samples',
              'session': final int session,
              'clockNanos': final int clock,
              'samples': final List<Object?> rows,
            } =>
              MotionBatch(clock, session, [
                for (final row in rows.cast<List<Object?>>())
                  _decodeSample(
                    row,
                    clock,
                    event['includesArrivalNanos'] == true,
                    event['includesAccuracy'] == true,
                  ),
              ], bridgeBatchId: event['batchId'] as int?),
            _ => throw const FormatException('Invalid Android motion event'),
          },
        );

MotionSample _decodeSample(
  List<Object?> row,
  int batchNanos,
  bool includesArrival,
  bool includesAccuracy,
) {
  final firstValue = includesArrival ? 3 : 2;
  final valueCount = row.length - firstValue - (includesAccuracy ? 1 : 0);
  return MotionSample(
    MotionSensor.values.byName(row[0] as String),
    row[1] as int,
    row
        .skip(firstValue)
        .take(valueCount)
        .cast<double>()
        .toList(growable: false),
    arrivalNanos: includesArrival ? row[2] as int : null,
    batchNanos: batchNanos,
    accuracy: includesAccuracy ? row.last as int : null,
  );
}
