import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../domain/path_segment.dart';
import 'map_viewport_settings.dart';

typedef CameraPose = ({Offset centerMeters, double zoom});

/// Screen projection for a corridor whose local axis runs down from (0, 0).
final class CorridorCamera {
  CorridorCamera(
    Size size,
    EdgeInsets safeArea,
    double lengthMeters, {
    Rect? fitBounds,
    this.minZoom = MapViewportSettings.minZoom,
    this.maxZoom = MapViewportSettings.maxZoom,
  }) : fitArea = _fitArea(size, safeArea),
       initialPose = (
         centerMeters: fitBounds?.center ?? Offset(0, lengthMeters / 2),
         zoom: MapViewportSettings.initialZoom,
       ),
       _fitBounds = fitBounds ?? Rect.fromLTWH(0, 0, 0, lengthMeters);

  final Rect fitArea;
  final CameraPose initialPose;
  final Rect _fitBounds;
  final double minZoom, maxZoom;

  static Rect _fitArea(Size size, EdgeInsets safeArea) {
    final insets = safeArea + MapViewportSettings.fitInsets;
    return Rect.fromLTRB(
      math.min(insets.left, size.width / 4),
      math.min(insets.top, size.height / 3),
      size.width - math.min(insets.right, size.width / 4),
      size.height - math.min(insets.bottom, size.height / 3),
    );
  }

  late final _baseScale = math.min(
    fitArea.width / _fitBounds.width,
    fitArea.height / _fitBounds.height,
  );

  double scale(CameraPose pose) => pose.zoom * _baseScale;

  Offset screenPoint(Offset point, CameraPose pose) =>
      fitArea.center + (point - pose.centerMeters) * scale(pose);

  Offset corridorPoint(double distanceMeters, CameraPose pose) =>
      screenPoint(Offset(0, distanceMeters), pose);

  Offset pointUnder(Offset screen, CameraPose pose) =>
      pose.centerMeters + (screen - fitArea.center) / scale(pose);

  CameraPose move({
    required double zoom,
    required Offset anchorMeters,
    required Offset focalPoint,
    required Rect contentBounds,
  }) {
    zoom = zoom.clamp(minZoom, maxZoom);
    final pixelsPerMeter = scale((centerMeters: Offset.zero, zoom: zoom));
    final padding = MapViewportSettings.panPadding / pixelsPerMeter;
    final center =
        anchorMeters - (focalPoint - fitArea.center) / pixelsPerMeter;
    final home = initialPose.centerMeters;
    final bounds = contentBounds;
    final halfWidth = fitArea.width / (2 * pixelsPerMeter);
    final halfHeight = fitArea.height / (2 * pixelsPerMeter);

    return (
      centerMeters: Offset(
        center.dx.clamp(
          math.min(home.dx, bounds.left + halfWidth) - padding,
          math.max(home.dx, bounds.right - halfWidth) + padding,
        ),
        center.dy.clamp(
          math.min(home.dy, bounds.top + halfHeight) - padding,
          math.max(home.dy, bounds.bottom - halfHeight) + padding,
        ),
      ),
      zoom: zoom,
    );
  }
}

double? validPositionMeters(PathSegment corridor, double? distance) {
  return distance != null && validPathDistance(corridor, distance)
      ? distance
      : null;
}
