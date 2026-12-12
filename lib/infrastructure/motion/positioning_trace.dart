import 'dart:collection';
import 'dart:convert';

import '../../engine/motion/motion_processor.dart';
import '../../engine/motion/revision3_step_classifier.dart';
import '../../engine/motion/step_detector.dart';
import '../../engine/motion/step_detector_config.dart';
import '../../engine/motion/step_motion_session.dart';
import 'pdr_csv_store.dart';

/// An opt-in, bounded capture. CSV columns are assembled once at export time.
final class PositioningTrace {
  PositioningTrace(this.startedAt, this.startNanos, {this.rowLimit = 32000});

  static const durationNanos = 90000000000;
  final DateTime startedAt;
  final int startNanos, rowLimit;
  final _events = <({String event, int nanos, Map<String, Object?> fields})>[];
  final _columns = <String>{
    'schema',
    'event',
    'session_start_nanos',
    'timestamp_nanos',
  };
  bool _closed = false;

  int get rowCount => _events.length;
  bool get full => _events.length >= rowLimit;

  void record(String event, int nanos, Map<String, Object?> fields) {
    if (full || _closed) return;
    _append(event, nanos, fields);
  }

  void _append(String event, int nanos, Map<String, Object?> fields) {
    _events.add((event: event, nanos: nanos, fields: fields));
    _columns.addAll(fields.keys);
  }

  void metadata(
    int nanos,
    String label,
    int? actualSteps,
    Map<String, Object?> device,
  ) => record('metadata', nanos, {
    'activity': label,
    'actual_steps': actualSteps,
    'device': jsonEncode(device),
    'detector_revision': StepDetectorConfig.revision,
  });

  void raw(MotionSample sample) => record('imu_raw', sample.timestampNanos, {
    'sensor': sample.sensor.name,
    'sensor_arrival_nanos': sample.arrivalNanos,
    'batch_publish_nanos': sample.batchNanos,
    'raw_x': sample.values.elementAtOrNull(0),
    'raw_y': sample.values.elementAtOrNull(1),
    'raw_z': sample.values.elementAtOrNull(2),
    'raw_w': sample.values.elementAtOrNull(3),
    'raw_heading_accuracy': sample.values.elementAtOrNull(4),
  });

  void frame(ProcessedMotionFrame frame) {
    final world = frame.aligned.worldLinear;
    final gyro = frame.gyroscope;
    final v = gyro?.values;
    record('imu_processed', frame.acceleration.timestampNanos, {
      'sensor': frame.acceleration.sensor.name,
      'candidate_id': frame.candidateId,
      'world_x_mps2': world?.x,
      'world_y_mps2': world?.y,
      'world_z_mps2': world?.z,
      'filtered_z_mps2': frame.filtered,
      'gyro_x_rad_s': v?[0],
      'gyro_y_rad_s': v?[1],
      'gyro_z_rad_s': v?[2],
      'gyro_speed_rad_s': gyro == null
          ? null
          : MotionProcessor.vectorMagnitude(gyro),
      'gyro_timestamp_nanos': gyro?.timestampNanos,
      'gyro_age_nanos': gyro == null
          ? null
          : frame.acceleration.timestampNanos - gyro.timestampNanos,
      'orientation_age_nanos': frame.aligned.orientationAgeNanos,
      'orientation_status': frame.aligned.orientation.name,
      'gyro_projection': frame.aligned.gyroProjected,
      'active_amplitude_threshold_mps2': frame.threshold,
      'step_input_stage': frame.inputStage?.name,
      'gravity_status': world == null
          ? 'unavailable'
          : frame.acceleration.sensor == MotionSensor.accelerometer
          ? 'subtracted_world_z'
          : 'linear_sensor',
    });
  }

  void decision(
    StepDecision step,
    StepDetectorConfig config, {
    int revision = StepDetectorConfig.revision,
  }) => record(
    revision > StepDetectorConfig.revision
        ? 'experimental_step_decision'
        : 'step_decision',
    step.decisionNanos,
    {
      'detector_revision': revision,
      'candidate_id': step.candidateId,
      'candidate_start_nanos': step.startNanos,
      'candidate_peak_nanos': step.timestampNanos,
      'decision_latency_nanos': step.latencyNanos,
      'candidate_duration_nanos': step.durationNanos,
      'step_peak_mps2': step.peak,
      'step_valley_mps2': step.valley,
      'step_amplitude_mps2': step.amplitude,
      'vertical_rms_mps2': step.verticalRms,
      'horizontal_rms_mps2': step.horizontalRms,
      'vertical_energy_m2_s3': step.verticalEnergy,
      'horizontal_energy_m2_s3': step.horizontalEnergy,
      'gyro_energy_rad2_s2': step.gyroscopeEnergy,
      'angular_sweep_rad': step.angularSweep,
      'orientation_change_rad': step.orientationChange,
      'rotation_detected': step.rotationDetected,
      'rotation_coupling': step.rotationCoupling,
      'waveform_variation': step.waveformVariation,
      'amplitude_threshold_mps2': step.threshold,
      if (revision != 4) ...{
        'onset_threshold_mps2': step.threshold * config.onsetFraction,
        'peak_threshold_mps2': step.threshold * config.peakFraction,
        'return_fraction': config.returnFraction,
      },
      'minimum_confidence': switch (revision) {
        3 => Revision3StepClassifier.minimumConfidence,
        4 => Revision4StepDetector.thresholds['minimumConfidence'],
        _ => config.minimumConfidence,
      },
      'step_confidence': step.confidence,
      'step_outcome': step.outcome.name,
      'step_reason': step.reason.name,
      if (step.revision3Evidence case final evidence?) ...{
        'r3_wrist_motion_explained': evidence.rotationExplained,
        'r3_lever_m': evidence.leverMetres,
        'r3_wrist_fit_coverage': evidence.rotationFitCoverage,
        'r3_fast_correlation': evidence.fastCorrelation,
        'r3_slow_correlation': evidence.slowCorrelation,
        'r3_angular_rms_rad_s': evidence.angularRms,
        'r3_handling': evidence.handling?.name,
      },
      if (step.revision4Evidence case final evidence?) ...{
        'r4_context': evidence.context.name,
        'r4_wrist_motion_explained': evidence.fitExplained,
        'r4_lever_m': evidence.leverMetres,
        'r4_lever_change': evidence.leverChange,
        'r4_dominant_axis_share': evidence.dominantAxisShare,
        'r4_angular_rms_rad_s': evidence.angularRms,
        'r4_angular_acceleration_rms_rad_s2': evidence.angularAccelerationRms,
        'r4_angular_correlation': evidence.angularCorrelation,
        'r4_fast_correlation': evidence.fastCorrelation,
        'r4_slow_correlation': evidence.slowCorrelation,
        'r4_residual_ratio': evidence.residualRatio,
        'r4_residual_rms_mps2': evidence.residualRms,
      },
      'motion_classification': step.outcome == StepOutcome.accepted
          ? 'step_like'
          : 'unconfirmed',
    },
  );

  DiagnosticCsvTrial finish(
    DiagnosticCsvKind kind,
    int nanos,
    String reason, {
    String? label,
    int? actualSteps,
    Map<String, Object?> device = const {},
  }) {
    if (!_closed) {
      if (label != null) {
        _append('metadata', nanos, {
          'activity': label,
          'actual_steps': actualSteps,
          'device': jsonEncode(device),
          'detector_revision': StepDetectorConfig.revision,
        });
      }
      _append('end', nanos, {'end_reason': reason});
      _closed = true;
    }
    final header = _columns.toList(growable: false);
    return DiagnosticCsvTrial(
      startedAt,
      _events.map(
        (row) => [
          2,
          row.event,
          startNanos,
          row.nanos,
          for (final column in header.skip(4)) row.fields[column],
        ],
      ),
      header,
      kind,
    );
  }
}
