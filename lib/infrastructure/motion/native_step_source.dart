import 'package:flutter/services.dart';

enum NativeStepSensor { detector, counter }

enum NativeStepAvailability {
  missing,
  permissionRequired,
  inactive,
  failed,
  streaming,
}

sealed class NativeStepEvent {
  const NativeStepEvent();
}

final class NativeStepState extends NativeStepEvent {
  const NativeStepState(this.clockNanos, this.sensors);
  final int clockNanos;
  final Map<NativeStepSensor, NativeStepAvailability> sensors;
}

final class NativeStepReading extends NativeStepEvent {
  const NativeStepReading(
    this.sensor,
    this.timestampNanos,
    this.arrivalNanos,
    this.value,
  );
  final NativeStepSensor sensor;
  final int timestampNanos, arrivalNanos, value;

  Map<String, Object?> toJson() => {
    'sensor': sensor.name,
    'timestampNanos': timestampNanos,
    'arrivalNanos': arrivalNanos,
    'value': value,
  };

  static NativeStepReading fromJson(Map<String, Object?> json) =>
      NativeStepReading(
        NativeStepSensor.values.byName(json['sensor'] as String),
        json['timestampNanos'] as int,
        json['arrivalNanos'] as int,
        json['value'] as int,
      );
}

Future<String> requestNativeStepPermission() async =>
    await const MethodChannel(
      'com.way.indoornav.way/motion/native_step_control',
    ).invokeMethod<String>('requestPermission') ??
    'unavailable';

Stream<NativeStepEvent> androidNativeStepEvents() =>
    const EventChannel('com.way.indoornav.way/motion/native_steps')
        .receiveBroadcastStream()
        .map(
          (event) => switch (event) {
            {
              'kind': 'state',
              'clockNanos': final int clock,
              'sensors': final Map<Object?, Object?> availability,
            } =>
              NativeStepState(clock, {
                for (final sensor in NativeStepSensor.values)
                  sensor: NativeStepAvailability.values.byName(
                    availability[sensor.name] as String,
                  ),
              }),
            {
              'kind': final String kind,
              'timeNanos': final int time,
              'arrivalNanos': final int arrival,
              'value': final int value,
            } =>
              NativeStepReading(
                NativeStepSensor.values.byName(kind),
                time,
                arrival,
                value,
              ),
            _ => throw const FormatException(
              'Invalid Android step reference event',
            ),
          },
        );
