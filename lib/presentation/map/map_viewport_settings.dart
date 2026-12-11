import 'package:flutter/widgets.dart';

/// Camera settings for the corridor map.
abstract final class MapViewportSettings {
  /// Zoom multipliers relative to the first-open corridor fit (1.0).
  /// Keep 0 < minZoom <= initialZoom <= maxZoom.
  static const minZoom = 0.8;
  static const initialZoom = 1.0;
  static const maxZoom = 4.0;

  /// Additional pan travel beyond the content bounds, in logical pixels.
  /// Keep this nonnegative. At zero the camera still allows the initial fit.
  static const panPadding = 56.0;

  /// Space to leave around the initial fit for the controls and map margins.
  /// Safe area insets are added separately.
  static const fitInsets = EdgeInsets.fromLTRB(24, 104, 24, 116);

  /// Short visual correction for accepted positions. Larger relocations snap.
  static const markerAnimationDuration = Duration(milliseconds: 180);
  static const markerReanchorMeters = 3.0;

  static const routeColor = Color(0xFF1968BF);
  static const routeWidth = 4.0;
  static const userMarkerColor = Color(0xFF1968BF);
  static const heldMarkerColor = Color(0xFF666E77);
  static const userMarkerRadius = 6.0;
  static const destinationRadius = 10.0;
}
