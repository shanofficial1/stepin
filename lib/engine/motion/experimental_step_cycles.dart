import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'experimental_imu_aligner.dart';
import 'motion_processor.dart';
import 'revision3_step_classifier.dart' show WristMotionFit;

const cycleFeatureNames = [
  'durationSeconds',
  'firstLobeSeconds',
  'firstPeak',
  'oppositePeak',
  'lobeBalance',
  'filteredVerticalRms',
  'filteredHorizontalRms',
  'worldVerticalRms',
  'worldHorizontalRms',
  'verticalEnergyShare',
  'waveformVariation',
  'signedAreaBalance',
  'gyroRms',
  'gyroAxisShare',
  'angularAccelerationRms',
  'accelerationGyroCorrelation',
  'wristExplained',
  'wristResidualRms',
  'contextVerticalRms',
  'previousCycleIntervalSeconds',
  'horizontalTrigger',
];

enum CycleDecisionStatus { accepted, scoreBelowThreshold, unscored }

typedef StepCycleDecision = ({
  int onsetNanos,
  int peakNanos,
  int oppositePeakNanos,
  int endNanos,
  int deliveryNanos,
  List<double> features,
  double? score,
  CycleDecisionStatus status,
});

/// Compact forest exported by the research-only full-cycle training script.
final class StepCycleForest {
  StepCycleForest._(this.threshold, this._trees);

  factory StepCycleForest.fromJson(String text) {
    final data = jsonDecode(text) as Map<String, dynamic>;
    final names = data['features'] as List<dynamic>;
    final threshold = (data['threshold'] as num).toDouble();
    final rawTrees = data['trees'] as List<dynamic>;
    if (data['format'] != 'way.experimental.cycle_forest.v1' ||
        names.join(',') != cycleFeatureNames.join(',') ||
        names.length != cycleFeatureNames.length ||
        !threshold.isFinite ||
        threshold < 0 ||
        threshold > 1 ||
        rawTrees.isEmpty ||
        rawTrees.length > 160) {
      throw const FormatException('Incompatible step-cycle forest');
    }
    final trees = <List<_ForestNode>>[];
    for (final rawTree in rawTrees) {
      final tree = rawTree as List<dynamic>;
      if (tree.isEmpty || tree.length > 127) {
        throw const FormatException('Invalid step-cycle tree size');
      }
      trees.add([
        for (var i = 0; i < tree.length; i++)
          _node(tree[i] as List<dynamic>, i, tree.length),
      ]);
    }
    return StepCycleForest._(threshold, trees);
  }

  final double threshold;
  final List<List<_ForestNode>> _trees;

  static _ForestNode _node(List<dynamic> raw, int index, int length) {
    final [int feature, num split, int left, int right, num probability] = raw;
    if (feature < -1 ||
        feature >= cycleFeatureNames.length ||
        (feature != -1 &&
            (left <= index ||
                right <= index ||
                left >= length ||
                right >= length)) ||
        !split.isFinite ||
        !probability.isFinite ||
        probability < 0 ||
        probability > 1) {
      throw const FormatException('Invalid step-cycle tree node');
    }
    return (
      feature: feature,
      split: split.toDouble(),
      left: left,
      right: right,
      probability: probability.toDouble(),
    );
  }

  double score(List<double> features) {
    final x = Float32List.fromList(features);
    var sum = 0.0;
    for (final tree in _trees) {
      var node = tree.first;
      while (node.feature >= 0) {
        node = tree[x[node.feature] <= node.split ? node.left : node.right];
      }
      sum += node.probability;
    }
    return sum / _trees.length;
  }
}

typedef _ForestNode = ({
  int feature,
  double split,
  int left,
  int right,
  double probability,
});

/// Experimental only. A movement must complete opposing lobes and recover
/// before the forest scores it. A first cycle follows the same path as any other.
final class ExperimentalStepCycles {
  ExperimentalStepCycles({
    required int startNanos,
    required int bufferMs,
    required MotionSensor accelerationSensor,
    this.forest,
  }) {
    alignment = ExperimentalImuAligner(
      startNanos: startNanos,
      bufferMs: bufferMs,
      accelerationSensor: accelerationSensor,
      onFrame: _observe,
      onGap: (_) => _reset(),
    );
  }

  static const name = 'Synchronized Step Cycles · Experimental Random Forest';
  static const _minimumNanos = 160000000;
  static const _maximumNanos = 1000000000;
  static const _floor = .26;
  final StepCycleForest? forest;
  late final ExperimentalImuAligner alignment;
  final _clock = Stopwatch();
  final decisions = <StepCycleDecision>[];
  _Cycle? _active;
  double? _baselineV, _baselineH;
  var _vertical = 0.0, _horizontal = 0.0;
  var _noiseV = .10, _noiseH = .10, _contextEnergy = 0.0;
  var _previousV = 0.0, _previousH = 0.0;
  int? _lastPeak;
  int attempts = 0;
  int incomplete = 0;
  int interrupted = 0;
  int accepted = 0;
  int rejected = 0;
  int get processingMicros => _clock.elapsedMicroseconds;
  bool get pending => _active != null;

  void add(MotionSample sample, int deliveryNanos) {
    _clock.start();
    alignment.add(sample, deliveryNanos);
    _clock.stop();
  }

  void finish(int endNanos) {
    _clock.start();
    alignment.finish(endNanos);
    if (_active != null) {
      incomplete++;
      _active = null;
    }
    _clock.stop();
  }

  void _reset() {
    if (_active != null) interrupted++;
    _active = null;
    _baselineV = _baselineH = null;
    _vertical = _horizontal = _previousV = _previousH = _contextEnergy = 0;
    _noiseV = _noiseH = .10;
    _lastPeak = null;
  }

  void _observe(AlignedImuFrame frame, int deliveryNanos) {
    final time = frame.timestampNanos;
    final linear = frame.worldLinear;
    final horizontal = math.sqrt(linear.x * linear.x + linear.y * linear.y);
    final baselineV = _baselineV ?? linear.z;
    final baselineH = _baselineH ?? horizontal;
    _baselineV = baselineV + .036 * (linear.z - baselineV);
    _baselineH = baselineH + .036 * (horizontal - baselineH);
    _vertical += .46 * (linear.z - _baselineV! - _vertical);
    _horizontal += .46 * (horizontal - _baselineH! - _horizontal);
    _contextEnergy += .025 * (_vertical * _vertical - _contextEnergy);
    final oldV = _previousV, oldH = _previousH;
    _previousV = _vertical;
    _previousH = _horizontal;
    final active = _active;
    if (active == null) {
      final vThreshold = math.max(_floor, 2.3 * _noiseV);
      final hThreshold = math.max(.38, 2.3 * _noiseH);
      _noiseV += .024 * (math.min(_vertical.abs(), .45) - _noiseV);
      _noiseH += .024 * (math.min(_horizontal.abs(), .55) - _noiseH);
      final vCross = oldV.abs() < vThreshold && _vertical.abs() >= vThreshold;
      final hCross = oldH.abs() < hThreshold && _horizontal.abs() >= hThreshold;
      if (!vCross && !hCross) return;
      final useHorizontal = !vCross;
      final value = useHorizontal ? _horizontal : _vertical;
      _active = _Cycle(
        time,
        useHorizontal,
        value.sign,
        useHorizontal ? hThreshold : vThreshold,
      )..add(frame, _vertical, _horizontal);
      attempts++;
      return;
    }
    if (time - active.start > _maximumNanos) {
      incomplete++;
      _active = null;
      return;
    }
    final value = active.add(frame, _vertical, _horizontal);
    if (time - active.start < _minimumNanos ||
        active.opposite < math.max(.12, .42 * active.threshold) ||
        value < -.30 * active.threshold) {
      return;
    }
    _active = null;
    final peak = active.peakTime;
    final previous = _lastPeak;
    _lastPeak = peak;
    final features = active.features(time, math.sqrt(_contextEnergy), previous);
    final score = forest?.score(features);
    final outcome = score == null
        ? CycleDecisionStatus.unscored
        : score >= forest!.threshold
        ? CycleDecisionStatus.accepted
        : CycleDecisionStatus.scoreBelowThreshold;
    if (outcome == CycleDecisionStatus.accepted) accepted++;
    if (outcome == CycleDecisionStatus.scoreBelowThreshold) rejected++;
    decisions.add((
      onsetNanos: active.start,
      peakNanos: peak,
      oppositePeakNanos: active.oppositeTime,
      endNanos: time,
      deliveryNanos: deliveryNanos,
      features: features,
      score: score,
      status: outcome,
    ));
  }

  Map<String, Object?> summary() => {
    'name': name,
    'cycleAttempts': attempts,
    'completeCycles': decisions.length,
    'incompleteCycles': incomplete,
    'interruptedCycles': interrupted,
    'accepted': accepted,
    'rejectedByForest': rejected,
    'forestThreshold': forest?.threshold,
    'processingMicros': processingMicros,
    'alignment': alignment.toJson(),
  };

  static Map<String, Object?> decisionJson(StepCycleDecision d) => {
    'onsetNanos': d.onsetNanos,
    'peakNanos': d.peakNanos,
    'oppositePeakNanos': d.oppositePeakNanos,
    'endNanos': d.endNanos,
    'deliveryNanos': d.deliveryNanos,
    'features': d.features,
    'score': d.score,
    'status': d.status.name,
  };
}

final class _Cycle {
  _Cycle(this.start, this.horizontal, this.sign, this.threshold)
    : peakTime = start,
      oppositeTime = start;

  final int start;
  final double sign, threshold;
  final bool horizontal;
  int peakTime, oppositeTime;
  double peak = 0, opposite = 0;
  var _n = 0;
  var _vEnergy = 0.0, _hEnergy = 0.0, _rawV = 0.0, _rawH = 0.0;
  var _positiveArea = 0.0,
      _negativeArea = 0.0,
      _variation = 0.0,
      _previous = 0.0;
  var _gx = 0.0, _gy = 0.0, _gz = 0.0, _alphaEnergy = 0.0;
  var _gSum = 0.0, _aSum = 0.0, _aEnergy = 0.0, _gaSum = 0.0;
  Vector3? _previousGyro;
  final _wrist = WristMotionFit();

  double add(AlignedImuFrame frame, double vertical, double across) {
    final value = (horizontal ? across : vertical) * sign;
    final stamp = frame.timestampNanos;
    // Once the opposite lobe starts, the first lobe's peak is fixed.
    if (value > peak && opposite < .10) {
      peak = value;
      peakTime = stamp;
    }
    if (-value > opposite) {
      opposite = -value;
      oppositeTime = stamp;
    }
    _n++;
    if (_n > 1) _variation += (value - _previous).abs();
    _previous = value;
    _positiveArea += math.max(0, value);
    _negativeArea += math.max(0, -value);
    _vEnergy += vertical * vertical;
    _hEnergy += across * across;
    final w = frame.gyro;
    final a = frame.worldLinear;
    _rawV += a.z * a.z;
    _rawH += a.x * a.x + a.y * a.y;
    _gx += w.x * w.x;
    _gy += w.y * w.y;
    _gz += w.z * w.z;
    final g = math.sqrt(w.x * w.x + w.y * w.y + w.z * w.z);
    final translation = math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z);
    _gSum += g;
    _aSum += translation;
    _aEnergy += translation * translation;
    _gaSum += g * translation;
    if (_previousGyro case final old?) {
      final alpha = (
        x: (w.x - old.x) * 50,
        y: (w.y - old.y) * 50,
        z: (w.z - old.z) * 50,
      );
      _alphaEnergy += alpha.x * alpha.x + alpha.y * alpha.y + alpha.z * alpha.z;
      _wrist.add(frame.deviceLinear, w, alpha, .02);
    }
    _previousGyro = w;
    return value;
  }

  List<double> features(int end, double contextRms, int? previousPeak) {
    final gyroEnergy = _gx + _gy + _gz;
    final variance = math.max(
      0,
      (gyroEnergy - _gSum * _gSum / _n) * (_aEnergy - _aSum * _aSum / _n),
    );
    final model = _wrist.solve();
    final explained = model != null && model.lever <= .25
        ? model.explained
        : 0.0;
    final interval = previousPeak == null
        ? 0.0
        : (peakTime - previousPeak) * 1e-9;
    return [
      (end - start) * 1e-9,
      (peakTime - start) * 1e-9,
      peak,
      opposite,
      math.min(peak, opposite) / math.max(peak, opposite),
      math.sqrt(_vEnergy / _n),
      math.sqrt(_hEnergy / _n),
      math.sqrt(_rawV / _n),
      math.sqrt(_rawH / _n),
      _rawV / (_rawV + _rawH + 1e-8),
      _variation / (peak + opposite),
      math.min(_positiveArea, _negativeArea) /
          math.max(_positiveArea, _negativeArea),
      math.sqrt(gyroEnergy / _n),
      math.max(_gx, math.max(_gy, _gz)) / (gyroEnergy + 1e-8),
      math.sqrt(_alphaEnergy / math.max(1, _n - 1)),
      ((_gaSum - _gSum * _aSum / _n) / math.sqrt(variance + 1e-8)).abs().clamp(
        0.0,
        1.0,
      ),
      explained,
      math.sqrt((1 - explained) * _aEnergy / _n),
      contextRms,
      interval <= 2.2 ? interval : 0,
      horizontal ? 1 : 0,
    ];
  }
}
