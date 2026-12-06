import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../config/site_config.dart';
import 'corridor_camera.dart';
import 'floor_plan_projection.dart';
import 'map_viewport_settings.dart';

class CorridorMap extends StatefulWidget {
  const CorridorMap({
    required this.site,
    required this.destination,
    this.reliablePositionMeters,
    this.heldPositionAge,
    this.showGeometry = false,
    this.showBeacons = false,
    this.inspectedPoint,
    this.onMapPick,
    super.key,
  });

  final SiteConfig site;
  final DestinationConfig? destination;

  /// The last accepted fix. A non-null age marks it as held.
  final ValueListenable<double?>? reliablePositionMeters;
  final ValueListenable<Duration?>? heldPositionAge;
  final bool showGeometry, showBeacons;
  final MapPixel? inspectedPoint;
  final ValueChanged<MapPick>? onMapPick;

  @override
  State<CorridorMap> createState() => _CorridorMapState();
}

class _CorridorMapState extends State<CorridorMap>
    with SingleTickerProviderStateMixin {
  late var _projection = FloorPlanProjection(widget.site);
  late final _pose = ValueNotifier<CameraPose>((
    centerMeters: Offset(0, widget.site.corridor.lengthMeters / 2),
    zoom: 1,
  ));
  CorridorCamera? _camera;
  AssetBundle? _bundle;
  PictureInfo? _floorPlan;
  late Offset _gestureAnchor;
  late double _gestureZoom;
  late final AnimationController _markerMotion;
  late final ValueNotifier<double?> _displayedPosition;
  late double _markerFrom;
  late double _markerTo;
  bool _reduceMotion = false;

  Rect get _contentBounds => _floorPlan == null && widget.site.floorPlan == null
      ? _projection.corridorBounds
      : _projection.imageBounds;

  double? get _acceptedPosition => validPositionMeters(
    widget.site.corridor,
    widget.reliablePositionMeters?.value,
  );

  @override
  void initState() {
    super.initState();
    _displayedPosition = ValueNotifier(_acceptedPosition);
    _markerMotion = AnimationController(
      vsync: this,
      duration: MapViewportSettings.markerAnimationDuration,
    )..addListener(_moveMarker);
    widget.reliablePositionMeters?.addListener(_onAcceptedPosition);
    widget.heldPositionAge?.addListener(_onHeldPosition);
  }

  void _moveMarker() {
    final progress = Curves.easeOutCubic.transform(_markerMotion.value);
    _displayedPosition.value =
        _markerFrom + (_markerTo - _markerFrom) * progress;
  }

  void _onAcceptedPosition() {
    final target = _acceptedPosition;
    final displayed = _displayedPosition.value;
    if (target == null ||
        displayed == null ||
        _reduceMotion ||
        widget.heldPositionAge?.value != null ||
        (!_markerMotion.isAnimating &&
            (target - displayed).abs() >
                MapViewportSettings.markerReanchorMeters)) {
      _markerMotion.stop();
      _displayedPosition.value = target;
      return;
    }
    if (target == displayed) {
      _markerMotion.stop();
      return;
    }
    _markerFrom = displayed;
    _markerTo = target;
    _markerMotion.forward(from: 0);
  }

  void _onHeldPosition() {
    if (widget.heldPositionAge?.value != null) {
      _markerMotion.stop();
    } else {
      _onAcceptedPosition();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion && _markerMotion.isAnimating) _onAcceptedPosition();
    final bundle = DefaultAssetBundle.of(context);
    if (_bundle == bundle) return;
    _bundle = bundle;
    _floorPlan?.picture.dispose();
    _floorPlan = null;
    _loadFloorPlan(bundle);
  }

  Future<void> _loadFloorPlan(AssetBundle bundle) async {
    final asset = widget.site.map.asset;
    if (!asset.toLowerCase().endsWith('.svg')) return;

    final PictureInfo picture;
    try {
      picture = await vg.loadPicture(
        SvgAssetLoader(asset, assetBundle: bundle),
        null,
      );
    } catch (_) {
      // A missing or unreadable asset leaves the corridor preview visible.
      return;
    }

    final expectedAspect =
        widget.site.map.widthPixels / widget.site.map.heightPixels;
    if (!mounted ||
        _bundle != bundle ||
        picture.size.isEmpty ||
        !picture.size.isFinite ||
        (picture.size.aspectRatio / expectedAspect - 1).abs() > 1e-6) {
      picture.picture.dispose();
      return;
    }
    setState(() => _floorPlan = picture);
  }

  @override
  void didUpdateWidget(CorridorMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.site != oldWidget.site) {
      _projection = FloorPlanProjection(widget.site);
    }
    if (oldWidget.reliablePositionMeters != widget.reliablePositionMeters) {
      oldWidget.reliablePositionMeters?.removeListener(_onAcceptedPosition);
      widget.reliablePositionMeters?.addListener(_onAcceptedPosition);
      _onAcceptedPosition();
    }
    if (oldWidget.heldPositionAge != widget.heldPositionAge) {
      oldWidget.heldPositionAge?.removeListener(_onHeldPosition);
      widget.heldPositionAge?.addListener(_onHeldPosition);
      _onHeldPosition();
    }
    final destination = widget.destination;
    final camera = _camera;
    if (camera == null ||
        destination == null ||
        destination == oldWidget.destination) {
      return;
    }
    final current = _pose.value;
    final target = _destinationScene(destination, _projection);
    if (target == null) return;
    if (!camera.fitArea
        .inflate(1)
        .contains(camera.screenPoint(target, current))) {
      _pose.value = camera.move(
        zoom: current.zoom,
        anchorMeters: target,
        focalPoint: camera.fitArea.center,
        contentBounds: _contentBounds,
      );
    }
  }

  @override
  void dispose() {
    widget.reliablePositionMeters?.removeListener(_onAcceptedPosition);
    widget.heldPositionAge?.removeListener(_onHeldPosition);
    _markerMotion.dispose();
    _displayedPosition.dispose();
    _floorPlan?.picture.dispose();
    _pose.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final safeArea = MediaQuery.paddingOf(context);
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size.isEmpty) return const SizedBox.shrink();
        final nextCamera = CorridorCamera(
          size,
          safeArea,
          widget.site.corridor.lengthMeters,
          fitBounds: widget.site.floorPlan == null
              ? null
              : _projection.imageBounds,
        );
        if (_camera == null) _pose.value = nextCamera.initialPose;
        if (_camera?.fitArea != nextCamera.fitArea) _camera = nextCamera;
        final camera = _camera!;
        return Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              key: const Key('corridor-map-gestures'),
              behavior: HitTestBehavior.opaque,
              onTapUp: widget.onMapPick == null || _floorPlan == null
                  ? null
                  : (details) {
                      final view = _pose.value;
                      final pick = _projection.pick(
                        camera.pointUnder(details.localPosition, view),
                        12 / camera.scale(view),
                      );
                      if (pick != null) widget.onMapPick!(pick);
                    },
              onScaleStart: (details) {
                _gestureAnchor = camera.pointUnder(
                  details.localFocalPoint,
                  _pose.value,
                );
                _gestureZoom = _pose.value.zoom;
              },
              onScaleUpdate: (details) {
                _pose.value = camera.move(
                  zoom: _gestureZoom * details.scale,
                  anchorMeters: _gestureAnchor,
                  focalPoint: details.localFocalPoint,
                  contentBounds: _contentBounds,
                );
              },
              child: ClipRect(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(
                      child: CustomPaint(
                        key: const Key('floor-plan-layer'),
                        painter: _FloorPlanPainter(
                          camera: camera,
                          pose: _pose,
                          projection: _projection,
                          floorPlan: _floorPlan,
                          colors: colors,
                        ),
                      ),
                    ),
                    if (_floorPlan != null &&
                        (widget.showGeometry ||
                            widget.showBeacons ||
                            widget.inspectedPoint != null))
                      RepaintBoundary(
                        child: CustomPaint(
                          key: const Key('map-configuration-layer'),
                          painter: _ConfigurationPainter(
                            camera: camera,
                            pose: _pose,
                            projection: _projection,
                            geometry: widget.showGeometry,
                            beacons: widget.showBeacons,
                            inspectedPoint: widget.inspectedPoint,
                          ),
                        ),
                      ),
                    RepaintBoundary(
                      child: CustomPaint(
                        key: const Key('position-and-route-layer'),
                        painter: _PositionPainter(
                          camera: camera,
                          pose: _pose,
                          site: widget.site,
                          destination: widget.destination,
                          position: _displayedPosition,
                          heldPositionAge: widget.heldPositionAge,
                          routeColor: colors.primary,
                          available:
                              widget.site.floorPlan == null ||
                              _floorPlan != null,
                        ),
                      ),
                    ),
                    RepaintBoundary(
                      child: CustomPaint(
                        key: const Key('destination-layer'),
                        painter: _EntrancePainter(
                          camera: camera,
                          pose: _pose,
                          destinations: widget.site.destinations,
                          selected: widget.destination,
                          colors: colors,
                          projection: _projection,
                          available:
                              widget.site.floorPlan == null ||
                              _floorPlan != null,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_floorPlan == null)
              Positioned(
                top: safeArea.top + 65,
                left: safeArea.left + 16,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      child: Text(
                        widget.site.floorPlan == null
                            ? 'Development preview'
                            : 'Floor plan unavailable',
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _FloorPlanPainter extends CustomPainter {
  _FloorPlanPainter({
    required this.camera,
    required this.pose,
    required this.projection,
    required this.floorPlan,
    required this.colors,
  }) : super(repaint: pose);

  final CorridorCamera camera;
  final ValueListenable<CameraPose> pose;
  final FloorPlanProjection projection;
  final PictureInfo? floorPlan;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final view = pose.value;
    final start = camera.corridorPoint(0, view);
    final picture = floorPlan;
    if (picture != null) {
      final map = projection.map;
      final scale = camera.scale(view) / map.pixelsPerMeter;
      canvas.save();
      canvas.translate(start.dx, start.dy);
      canvas.rotate(projection.rotation);
      canvas.scale(scale);
      canvas.translate(-projection.start.x, -projection.start.y);
      canvas.scale(map.widthPixels / picture.size.width);
      canvas.drawPicture(picture.picture);
      canvas.restore();
      return;
    }

    if (projection.site.floorPlan != null) return;
    final end = camera.corridorPoint(projection.lengthMeters, view);
    // This stroke depicts the corridor axis. Its width is purely visual.
    final width = 46 * view.zoom;
    final stroke = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = width
      ..color = colors.outlineVariant;
    canvas.drawLine(start, end, stroke);
    stroke
      ..strokeWidth = width - 2
      ..color = colors.surface;
    canvas.drawLine(start, end, stroke);
    canvas.drawLine(start, end, Paint()..color = colors.outlineVariant);
  }

  @override
  bool shouldRepaint(_FloorPlanPainter old) =>
      old.camera != camera ||
      old.pose != pose ||
      old.projection != projection ||
      old.floorPlan != floorPlan ||
      old.colors != colors;
}

class _EntrancePainter extends CustomPainter {
  _EntrancePainter({
    required this.camera,
    required this.pose,
    required this.destinations,
    required this.selected,
    required this.colors,
    required this.projection,
    required this.available,
  }) : super(repaint: pose);

  final CorridorCamera camera;
  final ValueListenable<CameraPose> pose;
  final List<DestinationConfig> destinations;
  final DestinationConfig? selected;
  final ColorScheme colors;
  final FloorPlanProjection projection;
  final bool available;

  @override
  void paint(Canvas canvas, Size size) {
    if (!available) return;
    final view = pose.value;
    final paint = Paint()..color = colors.outline;
    for (final destination in destinations) {
      final scene = _destinationScene(destination, projection);
      if (destination == selected || scene == null) continue;
      canvas.drawCircle(camera.screenPoint(scene, view), 3, paint);
    }
    final destination = selected;
    if (destination == null) return;

    final scene = _destinationScene(destination, projection);
    if (scene == null) {
      final outline = destination.outlineSvg;
      if (outline.isEmpty) return;
      final path = Path()
        ..addPolygon([
          for (final svg in outline)
            camera.screenPoint(projection.sceneAtSvg(svg), view),
        ], true);
      paint.color = colors.primary.withValues(alpha: 0.18);
      canvas.drawPath(path, paint);
      paint
        ..color = colors.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5;
      canvas.drawPath(path, paint);
      return;
    }
    final center = camera.screenPoint(scene, view);
    paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..color = colors.surface;
    canvas.drawCircle(center, 10, paint);
    paint
      ..strokeWidth = 2.5
      ..color = colors.primary;
    canvas.drawCircle(center, 10, paint);
  }

  @override
  bool shouldRepaint(_EntrancePainter old) =>
      old.camera != camera ||
      old.pose != pose ||
      old.destinations != destinations ||
      old.selected != selected ||
      old.projection != projection ||
      old.available != available ||
      old.colors != colors;
}

class _PositionPainter extends CustomPainter {
  _PositionPainter({
    required this.camera,
    required this.pose,
    required this.site,
    required this.destination,
    required this.position,
    required this.heldPositionAge,
    required this.routeColor,
    required this.available,
  }) : super(repaint: Listenable.merge([pose, position, heldPositionAge]));

  final CorridorCamera camera;
  final ValueListenable<CameraPose> pose;
  final SiteConfig site;
  final DestinationConfig? destination;
  final ValueListenable<double?> position;
  final ValueListenable<Duration?>? heldPositionAge;
  final Color routeColor;
  final bool available;

  @override
  void paint(Canvas canvas, Size size) {
    if (!available || !site.hasCorridorAlignment) return;
    final distance = validPositionMeters(site.corridor, position.value);
    if (distance == null) return;

    final view = pose.value;
    final start = camera.corridorPoint(distance, view);
    final end = destination?.distanceMeters;
    final held = heldPositionAge?.value != null;
    if (!held && end != null && end != distance) {
      canvas.drawLine(
        start,
        camera.corridorPoint(end, view),
        Paint()
          ..color = routeColor
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round,
      );
    }

    canvas.drawCircle(start, 8, Paint()..color = Colors.white);
    canvas.drawCircle(
      start,
      6,
      Paint()..color = held ? const Color(0xFF666E77) : const Color(0xFF1968BF),
    );
  }

  @override
  bool shouldRepaint(_PositionPainter old) =>
      old.camera != camera ||
      old.pose != pose ||
      old.site != site ||
      old.destination != destination ||
      old.position != position ||
      old.heldPositionAge != heldPositionAge ||
      old.available != available ||
      old.routeColor != routeColor;
}

Offset? _destinationScene(
  DestinationConfig destination,
  FloorPlanProjection projection,
) {
  if (destination.entranceSvg case final entrance?) {
    return projection.sceneAtSvg(entrance);
  }
  if (destination.distanceMeters case final distance?) {
    return Offset(0, distance);
  }
  return null;
}

class _ConfigurationPainter extends CustomPainter {
  _ConfigurationPainter({
    required this.camera,
    required this.pose,
    required this.projection,
    required this.geometry,
    required this.beacons,
    required this.inspectedPoint,
  }) : super(repaint: pose);

  final CorridorCamera camera;
  final ValueListenable<CameraPose> pose;
  final FloorPlanProjection projection;
  final bool geometry, beacons;
  final MapPixel? inspectedPoint;

  @override
  void paint(Canvas canvas, Size size) {
    final site = projection.site;
    final view = pose.value;
    final paint = Paint()..strokeWidth = 2;
    Offset at(MapPixel point) =>
        camera.screenPoint(projection.sceneAtSvg(point), view);
    if (geometry) {
      if (site.hasCorridorAlignment) {
        paint.color = Colors.blueGrey;
        canvas.drawLine(
          camera.corridorPoint(0, view),
          camera.corridorPoint(site.corridor.lengthMeters, view),
          paint,
        );
      }
      paint.color = Colors.deepOrange;
      for (final opening
          in site.floorPlan?.openings.values ?? const <MapSegment>[]) {
        canvas.drawLine(at(opening.start), at(opening.end), paint);
      }
      paint.color = Colors.purple;
      for (final point in [
        site.references.start,
        site.references.end,
        ...site.references.entrances.values,
      ].nonNulls) {
        canvas.drawCircle(at(point), 4, paint);
      }
    }
    if (beacons && site.hasCorridorAlignment) {
      for (final beacon in site.beacons.where((beacon) => beacon.enabled)) {
        final svg = projection.svgAtSite((
          x: beacon.position.x,
          y: beacon.position.y,
        ));
        if (svg == null ||
            !site.map.contains((x: beacon.position.x, y: beacon.position.y))) {
          continue;
        }
        final point = at(svg);
        paint.color = Colors.deepPurple;
        canvas.drawCircle(point, 5, paint);
        final label = TextPainter(
          text: TextSpan(
            text:
                '${beacon.id}${beacon.hasHorizontalCoordinates ? '' : ' ref.'}',
            style: const TextStyle(
              color: Colors.deepPurple,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        label.paint(canvas, point + const Offset(7, -8));
        label.dispose();
      }
    }
    if (inspectedPoint case final point?) {
      paint.color = Colors.deepPurple;
      final center = at(point);
      canvas.drawLine(
        center - const Offset(7, 0),
        center + const Offset(7, 0),
        paint,
      );
      canvas.drawLine(
        center - const Offset(0, 7),
        center + const Offset(0, 7),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_ConfigurationPainter old) =>
      old.camera != camera ||
      old.pose != pose ||
      old.projection != projection ||
      old.geometry != geometry ||
      old.beacons != beacons ||
      old.inspectedPoint != inspectedPoint;
}
