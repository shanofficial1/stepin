import 'dart:math' as math;

typedef StepFrame = ({
  int time,
  double? vertical,
  double? horizontal,
  double? gyroSquared,
});

class StepFixture {
  const StepFixture(this.name, this.frames, this.contacts);

  final String name;
  final List<StepFrame> frames;
  final List<int> contacts;
}

typedef _Pulse = ({
  int start,
  int span,
  double vertical,
  double horizontal,
  double gyro,
});

const _millis = 1000000;

StepFixture walking(
  String label,
  List<int> periods, {
  double horizontal = 0.6,
  double vertical = 2.8,
  double rotation = 0.25,
  bool duplicate = false,
  bool missingGyro = false,
  bool missingTilt = false,
}) {
  var next = 440;
  final pulses = <_Pulse>[];
  final contacts = <int>[];
  for (final period in periods) {
    pulses.add((
      start: next,
      span: period,
      vertical: vertical,
      horizontal: horizontal,
      gyro: rotation,
    ));
    contacts.add((next * 4 + period * 3) * _millis ~/ 4);
    next += period;
  }
  if (duplicate) {
    pulses.add((
      start: next,
      span: 180,
      vertical: 3.1,
      horizontal: horizontal,
      gyro: rotation,
    ));
  }
  return _waveform(
    label,
    pulses,
    contacts: contacts,
    missingGyro: missingGyro,
    missingTilt: missingTilt,
  );
}

List<StepFixture> get quietHandling => [
  _waveform('stationary', []),
  _waveform('fast standing shake', [
    for (var i = 0; i < 17; i++)
      (
        start: 400 + 160 * i,
        span: 160,
        vertical: 3.3,
        horizontal: 3.3,
        gyro: 4.8,
      ),
  ]),
  _waveform('cadence-like off-axis shake', [
    for (var i = 0; i < 7; i++)
      (
        start: 400 + 540 * i,
        span: 540,
        vertical: 2.4,
        horizontal: 5.5,
        gyro: 4.6,
      ),
  ]),
  _waveform('between hands', [
    (start: 400, span: 640, vertical: 2.2, horizontal: 5.3, gyro: 2.8),
  ]),
  _waveform('raise and lower', [
    (start: 400, span: 720, vertical: -2.0, horizontal: 0.45, gyro: 0.7),
    (start: 1800, span: 1900, vertical: 2.0, horizontal: 0.45, gyro: 0.7),
  ]),
  _waveform('irregular hand gestures', [
    (start: 500, span: 110, vertical: 3.8, horizontal: 2.5, gyro: 3.1),
    (start: 920, span: 270, vertical: 1.7, horizontal: 3.6, gyro: 1.3),
    (start: 1480, span: 610, vertical: -2.7, horizontal: 2.6, gyro: 2.0),
  ]),
];

StepFixture _waveform(
  String label,
  List<_Pulse> pulses, {
  List<int> contacts = const [],
  bool missingGyro = false,
  bool missingTilt = false,
}) {
  final end = (pulses.isEmpty ? 0 : pulses.last.start + pulses.last.span) + 920;
  final frames = <StepFrame>[];
  for (var millis = 0; millis <= end; millis += 20) {
    var z = 0.035 * math.sin(millis / 27);
    var xy = 0.02;
    var gyro = 0.08;
    for (final pulse in pulses) {
      final phase = (millis - pulse.start) / pulse.span;
      if (phase < 0 || phase >= 1) continue;
      z -= pulse.vertical * math.sin(2 * math.pi * phase);
      xy = pulse.horizontal * math.sin(math.pi * phase) + 0.02;
      gyro = pulse.gyro;
    }
    frames.add((
      time: millis * _millis,
      vertical: missingTilt ? null : z,
      horizontal: missingTilt ? null : xy,
      gyroSquared: missingGyro ? null : gyro * gyro,
    ));
  }
  return StepFixture(label, frames, contacts);
}
