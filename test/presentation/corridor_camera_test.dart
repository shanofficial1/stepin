import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/presentation/map/corridor_camera.dart';
import 'package:way/presentation/map/map_viewport_settings.dart';

void main() {
  final camera = CorridorCamera(const Size(400, 800), EdgeInsets.zero, 10);
  const bounds = Rect.fromLTRB(0, 0, 0, 10);

  test('clamps zoom to the configured bounds', () {
    CameraPose move(double zoom) => camera.move(
      zoom: zoom,
      anchorMeters: camera.initialPose.centerMeters,
      focalPoint: camera.fitArea.center,
      contentBounds: bounds,
    );

    expect(move(0.1).zoom, MapViewportSettings.minZoom);
    expect(move(50).zoom, MapViewportSettings.maxZoom);
    expect(move(1.5).zoom, 1.5);
  });

  test('limits pan travel beyond the fitted corridor', () {
    final moved = camera.move(
      zoom: 1,
      anchorMeters: camera.initialPose.centerMeters,
      focalPoint: camera.fitArea.center + const Offset(5000, 5000),
      contentBounds: bounds,
    );
    final initial = camera.corridorPoint(0, camera.initialPose);
    final afterPan = camera.corridorPoint(0, moved);

    expect(
      afterPan.dx - initial.dx,
      closeTo(MapViewportSettings.panPadding, 1e-9),
    );
    expect(
      afterPan.dy - initial.dy,
      closeTo(MapViewportSettings.panPadding, 1e-9),
    );
  });
}
