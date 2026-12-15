import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../config/site_config.dart';
import '../../domain/path_segment.dart';

typedef MapPick = ({MapPixel svg, MapPixel roomino, String? geometryId});

/// Converts between the SVG viewport and the map scene shared by all layers.
final class FloorPlanProjection {
  FloorPlanProjection(this.site) {
    if (site.hasCorridorAlignment) {
      start = site.map.pixelAt(site.corridor.start);
      rotation =
          math.pi / 2 +
          math.atan2(
            site.corridor.end.y - site.corridor.start.y,
            site.corridor.end.x - site.corridor.start.x,
          ) +
          site.map.rotationRadians;
    } else {
      start = (x: 0, y: 0);
      rotation = 0;
    }
  }

  final SiteConfig site;
  late final MapPixel start;
  late final double rotation;
  late final double _cos = math.cos(rotation), _sin = math.sin(rotation);
  MapConfig get map => site.map;
  double get lengthMeters => site.corridor.lengthMeters;

  double? get corridorHeadingDegrees {
    final a = svgAtSite(site.corridor.start);
    final b = svgAtSite(site.corridor.end);
    if (a == null || b == null) return null;
    final vector = sceneAtSvg(b) - sceneAtSvg(a);
    return (math.atan2(vector.dx, -vector.dy) * 180 / math.pi) % 360;
  }

  Offset sceneAtDistance(double metres) {
    final scale = site.hasCorridorAlignment
        ? map.longitudinalPixelsPerMeter / map.pixelsPerMeter
        : 1.0;
    return Offset(0, metres * scale);
  }

  Rect get corridorBounds =>
      Rect.fromPoints(sceneAtDistance(0), sceneAtDistance(lengthMeters));
  SvgViewBox get _box =>
      site.floorPlan?.viewBox ??
      (x: 0, y: 0, width: map.widthPixels, height: map.heightPixels);

  Offset sceneAtSvg(MapPixel svg) {
    final dx = (svg.x - _box.x - start.x) / map.pixelsPerMeter;
    final dy = (svg.y - _box.y - start.y) / map.pixelsPerMeter;
    return Offset(dx * _cos - dy * _sin, dx * _sin + dy * _cos);
  }

  MapPixel svgAtScene(Offset point) => (
    x:
        _box.x +
        start.x +
        (point.dx * _cos + point.dy * _sin) * map.pixelsPerMeter,
    y:
        _box.y +
        start.y +
        (-point.dx * _sin + point.dy * _cos) * map.pixelsPerMeter,
  );

  MapPixel? svgAtSite(SitePoint point) {
    if (!site.hasCorridorAlignment) return null;
    final pixel = map.pixelAt(point);
    return (x: _box.x + pixel.x, y: _box.y + pixel.y);
  }

  late final Rect imageBounds = _imageBounds();

  Rect _imageBounds() {
    final box = _box;
    final corners = [
      for (final x in [box.x, box.x + box.width])
        for (final y in [box.y, box.y + box.height]) sceneAtSvg((x: x, y: y)),
    ];
    var bounds = Rect.fromPoints(corners[0], corners[1]);
    for (final point in corners.skip(2)) {
      bounds = bounds.expandToInclude(Rect.fromPoints(point, point));
    }
    return bounds;
  }

  MapPick? pick(Offset scene, double toleranceMeters) {
    final floor = site.floorPlan;
    if (floor == null) return null;
    final svg = svgAtScene(scene);
    final box = floor.viewBox;
    if (svg.x < box.x ||
        svg.x > box.x + box.width ||
        svg.y < box.y ||
        svg.y > box.y + box.height) {
      return null;
    }
    final tolerance = toleranceMeters * map.pixelsPerMeter;
    String? closest(Map<String, MapSegment> segments) {
      var bestDistance = tolerance;
      String? best;
      final point = Offset(svg.x, svg.y);
      for (final MapEntry(key: id, value: segment) in segments.entries) {
        final start = Offset(segment.start.x, segment.start.y);
        final vector = Offset(segment.end.x, segment.end.y) - start;
        final delta = point - start;
        final fraction = vector.distanceSquared == 0
            ? 0.0
            : ((delta.dx * vector.dx + delta.dy * vector.dy) /
                      vector.distanceSquared)
                  .clamp(0.0, 1.0);
        final distance = (delta - vector * fraction).distance;
        if (distance <= bestDistance) {
          bestDistance = distance;
          best = id;
        }
      }
      return best;
    }

    return (
      svg: svg,
      roomino: (
        x: svg.x + floor.roominoOriginMm.x,
        y: svg.y + floor.roominoOriginMm.y,
      ),
      geometryId: closest(floor.openings) ?? closest(floor.walls),
    );
  }
}
