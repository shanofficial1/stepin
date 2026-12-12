/// Provisional Phase 6 settings. Time limits refer to monotonic sensor time.
class StepDetectorConfig {
  const StepDetectorConfig({
    this.orientationAgeNanos = 100000000,
    this.gyroscopeAgeNanos = 100000000,
    this.inputGapNanos = 160000000,
    this.smoothingSeconds = 0.025,
    this.baselineSeconds = 1.4,
    this.baselineLimit = 0.7,
    this.noiseSeconds = 1.5,
    this.quietExcursion = 0.38,
    this.noiseGain = 2.4,
    this.initialAmplitude = 1.6,
    this.minimumAmplitude = 1.15,
    this.maximumAdaptiveAmplitude = 3.1,
    this.targetAmplitudeFraction = 0.46,
    this.adaptationGain = 0.22,
    this.trustedConfidence = 0.78,
    this.gaitRetentionNanos = 4000000000,
    this.onsetFraction = 0.30,
    this.peakFraction = 0.40,
    this.returnFraction = 0.27,
    this.minimumCycleNanos = 215000000,
    this.maximumCycleNanos = 1400000000,
    this.minimumRiseNanos = 70000000,
    this.maximumRiseNanos = 850000000,
    this.candidateQuietNanos = 200000000,
    this.minimumPositiveNanos = 60000000,
    this.refractoryNanos = 265000000,
    this.cadenceMaxNanos = 1850000000,
    this.cadenceTolerance = 0.32,
    this.minimumLobeBalance = 0.17,
    this.minimumVerticalRms = 0.42,
    this.maximumVerticalRms = 7.0,
    this.maximumCrestFactor = 3.3,
    this.minimumVerticalEnergyShare = 0.23,
    this.gyroscopeCoverage = 0.55,
    this.rotationRmsStart = 1.15,
    this.rotationRmsHigh = 3.8,
    this.gyroscopeEnergySeconds = 0.22,
    this.minimumConfidence = 0.65,
    this.motionHoldNanos = 1400000000,
    this.maximumAccelerationInput = 100,
    this.maximumSquaredRotationInput = 1600,
    this.gyroProjectionAgeNanos = 40000000,
    this.enableHandlingValidation = true,
    this.minimumRotationSweepRadians = 0.16,
    this.minimumRotationRms = 0.45,
    this.rotationAmbiguousVerticalShare = 0.68,
    this.weakTranslationRms = 0.9,
    this.weakTranslationShare = 0.72,
    this.maximumRotationDominantRms = 1.45,
    this.rotationCouplingThreshold = 0.60,
    this.maximumWaveformVariation = 2.7,
  });

  static const revision = 2;
  final int orientationAgeNanos;
  final int gyroscopeAgeNanos;
  final int inputGapNanos;
  final double smoothingSeconds;
  final double baselineSeconds;
  final double baselineLimit;
  final double noiseSeconds;
  final double quietExcursion;
  final double noiseGain;
  final double initialAmplitude;
  final double minimumAmplitude;
  final double maximumAdaptiveAmplitude;
  final double targetAmplitudeFraction;
  final double adaptationGain;
  final double trustedConfidence;
  final int gaitRetentionNanos;
  final double onsetFraction;
  final double peakFraction;
  final double returnFraction;
  final int minimumCycleNanos;
  final int maximumCycleNanos;
  final int minimumRiseNanos;
  final int maximumRiseNanos;
  final int candidateQuietNanos;
  final int minimumPositiveNanos;
  final int refractoryNanos;
  final int cadenceMaxNanos;
  final double cadenceTolerance;
  final double minimumLobeBalance;
  final double minimumVerticalRms;
  final double maximumVerticalRms;
  final double maximumCrestFactor;
  final double minimumVerticalEnergyShare;
  final double gyroscopeCoverage;
  final double rotationRmsStart;
  final double rotationRmsHigh;
  final double gyroscopeEnergySeconds;
  final double minimumConfidence;
  final int motionHoldNanos;
  final double maximumAccelerationInput;
  final double maximumSquaredRotationInput;
  final int gyroProjectionAgeNanos;
  final bool enableHandlingValidation;
  final double minimumRotationSweepRadians, minimumRotationRms;
  final double rotationAmbiguousVerticalShare, weakTranslationRms;
  final double weakTranslationShare, maximumRotationDominantRms;
  final double rotationCouplingThreshold, maximumWaveformVariation;

  StepDetectorConfig withComparisonOverrides({
    bool? enableHandlingValidation,
    int? gyroProjectionAgeNanos,
  }) => StepDetectorConfig(
    orientationAgeNanos: orientationAgeNanos,
    gyroscopeAgeNanos: gyroscopeAgeNanos,
    inputGapNanos: inputGapNanos,
    smoothingSeconds: smoothingSeconds,
    baselineSeconds: baselineSeconds,
    baselineLimit: baselineLimit,
    noiseSeconds: noiseSeconds,
    quietExcursion: quietExcursion,
    noiseGain: noiseGain,
    initialAmplitude: initialAmplitude,
    minimumAmplitude: minimumAmplitude,
    maximumAdaptiveAmplitude: maximumAdaptiveAmplitude,
    targetAmplitudeFraction: targetAmplitudeFraction,
    adaptationGain: adaptationGain,
    trustedConfidence: trustedConfidence,
    gaitRetentionNanos: gaitRetentionNanos,
    onsetFraction: onsetFraction,
    peakFraction: peakFraction,
    returnFraction: returnFraction,
    minimumCycleNanos: minimumCycleNanos,
    maximumCycleNanos: maximumCycleNanos,
    minimumRiseNanos: minimumRiseNanos,
    maximumRiseNanos: maximumRiseNanos,
    candidateQuietNanos: candidateQuietNanos,
    minimumPositiveNanos: minimumPositiveNanos,
    refractoryNanos: refractoryNanos,
    cadenceMaxNanos: cadenceMaxNanos,
    cadenceTolerance: cadenceTolerance,
    minimumLobeBalance: minimumLobeBalance,
    minimumVerticalRms: minimumVerticalRms,
    maximumVerticalRms: maximumVerticalRms,
    maximumCrestFactor: maximumCrestFactor,
    minimumVerticalEnergyShare: minimumVerticalEnergyShare,
    gyroscopeCoverage: gyroscopeCoverage,
    rotationRmsStart: rotationRmsStart,
    rotationRmsHigh: rotationRmsHigh,
    gyroscopeEnergySeconds: gyroscopeEnergySeconds,
    minimumConfidence: minimumConfidence,
    motionHoldNanos: motionHoldNanos,
    maximumAccelerationInput: maximumAccelerationInput,
    maximumSquaredRotationInput: maximumSquaredRotationInput,
    gyroProjectionAgeNanos:
        gyroProjectionAgeNanos ?? this.gyroProjectionAgeNanos,
    enableHandlingValidation:
        enableHandlingValidation ?? this.enableHandlingValidation,
    minimumRotationSweepRadians: minimumRotationSweepRadians,
    minimumRotationRms: minimumRotationRms,
    rotationAmbiguousVerticalShare: rotationAmbiguousVerticalShare,
    weakTranslationRms: weakTranslationRms,
    weakTranslationShare: weakTranslationShare,
    maximumRotationDominantRms: maximumRotationDominantRms,
    rotationCouplingThreshold: rotationCouplingThreshold,
    maximumWaveformVariation: maximumWaveformVariation,
  );

  Map<String, Object> toJson() => {
    'orientationAgeNanos': orientationAgeNanos,
    'gyroscopeAgeNanos': gyroscopeAgeNanos,
    'inputGapNanos': inputGapNanos,
    'smoothingSeconds': smoothingSeconds,
    'baselineSeconds': baselineSeconds,
    'baselineLimit': baselineLimit,
    'noiseSeconds': noiseSeconds,
    'quietExcursion': quietExcursion,
    'noiseGain': noiseGain,
    'initialAmplitude': initialAmplitude,
    'minimumAmplitude': minimumAmplitude,
    'maximumAdaptiveAmplitude': maximumAdaptiveAmplitude,
    'targetAmplitudeFraction': targetAmplitudeFraction,
    'adaptationGain': adaptationGain,
    'trustedConfidence': trustedConfidence,
    'gaitRetentionNanos': gaitRetentionNanos,
    'onsetFraction': onsetFraction,
    'peakFraction': peakFraction,
    'returnFraction': returnFraction,
    'minimumCycleNanos': minimumCycleNanos,
    'maximumCycleNanos': maximumCycleNanos,
    'minimumRiseNanos': minimumRiseNanos,
    'maximumRiseNanos': maximumRiseNanos,
    'candidateQuietNanos': candidateQuietNanos,
    'minimumPositiveNanos': minimumPositiveNanos,
    'refractoryNanos': refractoryNanos,
    'cadenceMaxNanos': cadenceMaxNanos,
    'cadenceTolerance': cadenceTolerance,
    'minimumLobeBalance': minimumLobeBalance,
    'minimumVerticalRms': minimumVerticalRms,
    'maximumVerticalRms': maximumVerticalRms,
    'maximumCrestFactor': maximumCrestFactor,
    'minimumVerticalEnergyShare': minimumVerticalEnergyShare,
    'gyroscopeCoverage': gyroscopeCoverage,
    'rotationRmsStart': rotationRmsStart,
    'rotationRmsHigh': rotationRmsHigh,
    'gyroscopeEnergySeconds': gyroscopeEnergySeconds,
    'minimumConfidence': minimumConfidence,
    'motionHoldNanos': motionHoldNanos,
    'maximumAccelerationInput': maximumAccelerationInput,
    'maximumSquaredRotationInput': maximumSquaredRotationInput,
    'gyroProjectionAgeNanos': gyroProjectionAgeNanos,
    'enableHandlingValidation': enableHandlingValidation,
    'minimumRotationSweepRadians': minimumRotationSweepRadians,
    'minimumRotationRms': minimumRotationRms,
    'rotationAmbiguousVerticalShare': rotationAmbiguousVerticalShare,
    'weakTranslationRms': weakTranslationRms,
    'weakTranslationShare': weakTranslationShare,
    'maximumRotationDominantRms': maximumRotationDominantRms,
    'rotationCouplingThreshold': rotationCouplingThreshold,
    'maximumWaveformVariation': maximumWaveformVariation,
    'baseScore': baseScore,
    'amplitudeWeight': amplitudeWeight,
    'lobeWeight': lobeWeight,
    'verticalWeight': verticalWeight,
    'periodicityWeight': periodicityWeight,
    'handlingPenalty': handlingPenalty,
    'missingGyroscopePenalty': missingGyroscopePenalty,
  };

  // Weights for the diagnostic confidence score. The score is not calibrated.
  static const baseScore = 0.55;
  static const amplitudeWeight = 0.09;
  static const lobeWeight = 0.11;
  static const verticalWeight = 0.15;
  static const periodicityWeight = 0.07;
  static const handlingPenalty = 0.22;
  static const missingGyroscopePenalty = 0.08;
}
