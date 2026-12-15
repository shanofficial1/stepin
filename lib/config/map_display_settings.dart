final class MapDisplaySettings {
  const MapDisplaySettings({
    this.beaconLabels = false,
    this.beaconCircles = false,
    this.corridorPath = true,
    this.phoneDirection = false,
    this.headingOffsetDegrees,
  });

  final bool beaconLabels, beaconCircles, corridorPath, phoneDirection;
  final double? headingOffsetDegrees;

  factory MapDisplaySettings.fromJson(Object? data) {
    if (data is! Map || data['version'] != 1) return const MapDisplaySettings();
    final offset = data['headingOffsetDegrees'];
    return MapDisplaySettings(
      beaconLabels: data['beaconLabels'] == true,
      beaconCircles: data['beaconCircles'] == true,
      corridorPath: data['corridorPath'] != false,
      phoneDirection: data['phoneDirection'] == true,
      headingOffsetDegrees:
          offset is num && offset.isFinite && offset >= 0 && offset < 360
          ? offset.toDouble()
          : null,
    );
  }

  MapDisplaySettings withVisibility({
    bool? labels,
    bool? circles,
    bool? path,
    bool? direction,
  }) => MapDisplaySettings(
    beaconLabels: labels ?? beaconLabels,
    beaconCircles: circles ?? beaconCircles,
    corridorPath: path ?? corridorPath,
    phoneDirection: direction ?? phoneDirection,
    headingOffsetDegrees: headingOffsetDegrees,
  );

  MapDisplaySettings withHeading(double? offset) => MapDisplaySettings(
    beaconLabels: beaconLabels,
    beaconCircles: beaconCircles,
    corridorPath: corridorPath,
    phoneDirection: phoneDirection,
    headingOffsetDegrees: offset,
  );

  Map<String, Object?> toJson() => {
    'version': 1,
    'beaconLabels': beaconLabels,
    'beaconCircles': beaconCircles,
    'corridorPath': corridorPath,
    'phoneDirection': phoneDirection,
    'headingOffsetDegrees': headingOffsetDegrees,
  };
}
