import 'dart:math' as math;

import 'beacon_direction.dart';

typedef StepDirectionEstimate = ({
  int? sign,
  double scale,
  double confidence,
  int? radioNanos,
  String source,
});

double corridorHeadingProjection(
  double phoneDegrees,
  double offsetDegrees,
  double corridorDegrees,
) => math.cos((phoneDegrees + offsetDegrees - corridorDegrees) * math.pi / 180);

StepDirectionEstimate estimateStepDirection({
  required CorridorDirectionEvidence? radio,
  required double? headingProjection,
  required double minimumConfidence,
}) {
  if (radio != null && radio.confidence >= minimumConfidence) {
    switch (radio.direction) {
      case CorridorDirection.towardB1:
        return (
          sign: -1,
          scale: 1,
          confidence: radio.confidence,
          radioNanos: radio.timestampNanos,
          source: 'BLE movement toward B1',
        );
      case CorridorDirection.towardB3:
        return (
          sign: 1,
          scale: 1,
          confidence: radio.confidence,
          radioNanos: radio.timestampNanos,
          source: 'BLE movement toward B3',
        );
      case CorridorDirection.stationary:
      case CorridorDirection.uncertain:
        break;
    }
  }
  if (headingProjection != null) {
    final along = headingProjection.abs();
    if (along < .25) {
      return (
        sign: 0,
        scale: 0,
        confidence: .8,
        radioNanos: null,
        source: 'Phone facing across corridor',
      );
    }
    return (
      sign: headingProjection > 0 ? 1 : -1,
      scale: along,
      confidence: .72 + .13 * along,
      radioNanos: null,
      source: 'Calibrated phone heading',
    );
  }
  if (radio?.direction == CorridorDirection.stationary &&
      radio!.confidence >= minimumConfidence) {
    return (
      sign: 0,
      scale: 0,
      confidence: radio.confidence,
      radioNanos: radio.timestampNanos,
      source: 'BLE stationary',
    );
  }
  return (
    sign: null,
    scale: 1,
    confidence: 0,
    radioNanos: null,
    source: 'Direction unavailable',
  );
}
