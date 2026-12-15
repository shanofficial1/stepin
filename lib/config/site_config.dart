import 'dart:math' as math;

import '../domain/path_segment.dart';

final class SiteConfig {
  SiteConfig({
    required this.schemaVersion,
    required this.siteId,
    required this.siteVersion,
    required this.siteName,
    required this.corridor,
    required this.map,
    required Iterable<DestinationConfig> destinations,
    required Iterable<BeaconConfig> beacons,
    this.phoneHeight,
    this.floorPlan,
    this.alignmentIssue,
    this.alignmentNotice,
    this.references = const FloorPlanReferences(),
  }) : destinations = List.unmodifiable(destinations),
       beacons = List.unmodifiable(beacons);

  final int schemaVersion;
  final String siteId;
  final String siteVersion;
  final String siteName;
  final StraightCorridor corridor;
  final MapConfig map;
  final List<DestinationConfig> destinations;
  final List<BeaconConfig> beacons;
  final PhoneHeightConfig? phoneHeight;
  final FloorPlanGeometry? floorPlan;
  final String? alignmentIssue;
  final String? alignmentNotice;
  final FloorPlanReferences references;

  bool get hasCorridorAlignment => alignmentIssue == null;

  SiteConfig withBeaconCalibrations(
    Map<String, LogDistanceCalibration> calibrations,
  ) => SiteConfig(
    schemaVersion: schemaVersion,
    siteId: siteId,
    siteVersion: siteVersion,
    siteName: siteName,
    corridor: corridor,
    map: map,
    destinations: destinations,
    beacons: beacons.map(
      (beacon) => BeaconConfig(
        id: beacon.id,
        macAddress: beacon.macAddress,
        name: beacon.name,
        enabled: beacon.enabled,
        position: beacon.position,
        longitudinalMeters: beacon.longitudinalMeters,
        lateralOffsetMeters: beacon.lateralOffsetMeters,
        calibration: calibrations[beacon.id],
      ),
    ),
    phoneHeight: phoneHeight,
    floorPlan: floorPlan,
    alignmentIssue: alignmentIssue,
    alignmentNotice: alignmentNotice,
    references: references,
  );
}

typedef MapPixel = ({double x, double y});
typedef SvgViewBox = ({double x, double y, double width, double height});
typedef MapSegment = ({MapPixel start, MapPixel end});

final class FloorPlanReferences {
  const FloorPlanReferences({
    this.start,
    this.end,
    this.entrances = const {},
    this.entranceOptions = const {},
    this.visualAlignment = false,
  });

  final MapPixel? start, end;
  final Map<String, MapPixel> entrances;
  final Map<String, List<EntranceReference>> entranceOptions;
  final bool visualAlignment;

  List<EntranceReference> optionsFor(String roomId) =>
      entranceOptions[roomId] ??
      [if (entrances[roomId] case final point?) EntranceReference(svg: point)];
}

final class EntranceReference {
  const EntranceReference({
    required this.svg,
    this.doorId,
    this.transverseVerified = false,
    this.accessOnly = false,
  });

  final MapPixel svg;
  final String? doorId;
  final bool transverseVerified;
  final bool accessOnly;
}

/// A confirmed threshold and its optional validated access along the corridor.
final class DestinationEntranceConfig {
  const DestinationEntranceConfig({
    required this.reference,
    this.accessMetres,
    this.transverseEnd,
  });

  final EntranceReference reference;
  final double? accessMetres;
  final SitePoint? transverseEnd;
}

/// Measured positions in the original SVG coordinate space.
final class FloorPlanGeometry {
  const FloorPlanGeometry({
    required this.jsonAsset,
    required this.viewBox,
    required this.units,
    required this.roominoOriginMm,
    required this.wallPolygons,
    required this.doorLeafPolygons,
    required this.walls,
    required this.openings,
    required this.suggestedOpenings,
    this.configuredOpenings = const {},
    this.corridorSuggestion,
  });

  final String jsonAsset;
  final SvgViewBox viewBox;
  final String units;
  final MapPixel roominoOriginMm;
  final List<List<MapPixel>> wallPolygons, doorLeafPolygons;
  final Map<String, MapSegment> walls, openings;
  final Map<String, String> suggestedOpenings;
  final Map<String, String> configuredOpenings;
  final ({MapSegment overlap, double shorterWallMm, double longerWallMm})?
  corridorSuggestion;
}

MapPixel segmentMidpoint(MapSegment segment) => (
  x: (segment.start.x + segment.end.x) / 2,
  y: (segment.start.y + segment.end.y) / 2,
);

final class MapConfig {
  MapConfig({
    required this.asset,
    required this.widthPixels,
    required this.heightPixels,
    required this.originPixels,
    required this.pixelsPerMeter,
    required this.rotationRadians,
    double? longitudinalPixelsPerMeter,
  }) : longitudinalPixelsPerMeter =
           longitudinalPixelsPerMeter ?? pixelsPerMeter,
       _cosRotation = math.cos(rotationRadians),
       _sinRotation = math.sin(rotationRadians);

  final String asset;
  final double widthPixels;
  final double heightPixels;
  final MapPixel originPixels;
  final double pixelsPerMeter;
  final double longitudinalPixelsPerMeter;
  final double rotationRadians;
  final double _cosRotation;
  final double _sinRotation;

  MapPixel pixelAt(SitePoint point) => (
    x:
        originPixels.x +
        longitudinalPixelsPerMeter * point.x * _cosRotation -
        pixelsPerMeter * point.y * _sinRotation,
    y:
        originPixels.y -
        longitudinalPixelsPerMeter * point.x * _sinRotation -
        pixelsPerMeter * point.y * _cosRotation,
  );

  SitePoint siteAt(MapPixel pixel) {
    final x = pixel.x - originPixels.x;
    final y = originPixels.y - pixel.y;
    return (
      x: (x * _cosRotation + y * _sinRotation) / longitudinalPixelsPerMeter,
      y: (y * _cosRotation - x * _sinRotation) / pixelsPerMeter,
    );
  }

  bool contains(SitePoint point) {
    final pixel = pixelAt(point);
    // Rotating an endpoint on the image edge can introduce rounding error.
    const edgeTolerancePixels = 1e-9;
    return pixel.x >= -edgeTolerancePixels &&
        pixel.x <= widthPixels + edgeTolerancePixels &&
        pixel.y >= -edgeTolerancePixels &&
        pixel.y <= heightPixels + edgeTolerancePixels;
  }
}

final class DestinationConfig {
  const DestinationConfig({
    required this.id,
    required this.name,
    required this.distanceMeters,
    this.outlineSvg = const [],
    this.entranceSvg,
    this.aliases = const [],
    this.enabled = true,
    this.entrances = const [],
    this.provisionalDoorId,
  });

  final String id;
  final String name;
  final double? distanceMeters;
  final List<MapPixel> outlineSvg;
  final MapPixel? entranceSvg;
  final List<String> aliases;
  final bool enabled;
  final List<DestinationEntranceConfig> entrances;
  final String? provisionalDoorId;
}

final class BeaconConfig {
  const BeaconConfig({
    required this.id,
    required this.position,
    required this.calibration,
    this.macAddress,
    this.name,
    this.enabled = true,
    this.longitudinalMeters,
    this.lateralOffsetMeters,
  });

  final String id;

  /// Horizontal model projection and optional measured installation height.
  final ({double x, double y, double? z}) position;
  final LogDistanceCalibration? calibration;
  final String? macAddress, name;
  final bool enabled;
  final double? longitudinalMeters, lateralOffsetMeters;

  bool get hasHorizontalCoordinates =>
      longitudinalMeters == null || lateralOffsetMeters != null;

  double verticalSeparationFrom(double phoneHeightMeters) =>
      position.z == null ? 0 : phoneHeightMeters - position.z!;
}

/// Fitted parameters for the R1 log-distance model.
final class LogDistanceCalibration {
  const LogDistanceCalibration({
    required this.version,
    required this.phoneModel,
    required this.validationReference,
    required this.referenceRssiDbm,
    required this.pathLossExponent,
    required this.minDistanceMeters,
    required this.maxDistanceMeters,
    required this.rssiNoiseDb,
    this.provisional = false,
    this.rSquared,
    this.fitRmseDb,
  });

  final String version;
  final String phoneModel;
  final String validationReference;
  final double referenceRssiDbm;
  final double pathLossExponent;
  final double? minDistanceMeters;
  final double? maxDistanceMeters;
  final double rssiNoiseDb;
  final bool provisional;
  final double? rSquared;
  final double? fitRmseDb;
}

final class PhoneHeightConfig {
  const PhoneHeightConfig({
    required this.meanMeters,
    required this.standardDeviationMeters,
  });

  final double meanMeters;
  final double standardDeviationMeters;
}
