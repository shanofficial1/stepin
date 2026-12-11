import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app/navigation_controller.dart';
import '../../config/site_config.dart';
import '../map/corridor_map.dart';
import '../map/floor_plan_projection.dart';

class NavigationDebugPage extends StatefulWidget {
  const NavigationDebugPage({
    required this.site,
    required this.navigation,
    this.position,
    this.heldAge,
    super.key,
  });

  final SiteConfig site;
  final NavigationController navigation;
  final ValueListenable<double?>? position;
  final ValueListenable<Duration?>? heldAge;

  @override
  State<NavigationDebugPage> createState() => _NavigationDebugPageState();
}

class _NavigationDebugPageState extends State<NavigationDebugPage> {
  bool _showGeometry = false;
  late final _projection = FloorPlanProjection(widget.site);

  @override
  Widget build(BuildContext context) {
    final navigation = widget.navigation;
    return Scaffold(
      appBar: AppBar(title: const Text('Navigation Debug')),
      body: SafeArea(
        child: Column(
          children: [
            SwitchListTile(
              title: const Text('Show navigation geometry'),
              value: _showGeometry,
              onChanged: (value) => setState(() => _showGeometry = value),
            ),
            if (_showGeometry)
              Expanded(
                child: CorridorMap(
                  site: widget.site,
                  destination: navigation.session.destination?.config,
                  destinationAccess: navigation.access,
                  route: navigation.route,
                  reliablePositionMeters: widget.position,
                  heldPositionAge: widget.heldAge,
                  showGeometry: true,
                ),
              ),
            Expanded(
              child: ListenableBuilder(
                listenable: navigation,
                builder: (context, _) {
                  final session = navigation.session;
                  final destination = session.destination;
                  final access = session.access;
                  final config = destination?.config;
                  final selectedDoor =
                      access?.doorId ??
                      config?.entrances.firstOrNull?.reference.doorId;
                  final proposedDoor = config?.provisionalDoorId;
                  final confirmedSvg =
                      access?.entranceSvg ?? config?.entranceSvg;
                  final proposal =
                      widget.site.floorPlan?.openings[proposedDoor];
                  final doorSvg =
                      confirmedSvg ??
                      (proposal == null ? null : segmentMidpoint(proposal));
                  final accessSvg = access == null
                      ? null
                      : _projection.svgAtSite(access.point);
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text('Destination ID · ${config?.id ?? '—'}'),
                      Text(
                        'Door ID · ${selectedDoor ?? (proposedDoor == null ? '—' : '$proposedDoor (provisional)')}',
                      ),
                      Text(
                        'Availability · ${destination?.availability.name ?? '—'}',
                      ),
                      Text(
                        'Entrance verification · ${confirmedSvg != null ? 'confirmed' : (proposal != null ? 'provisional' : '—')}',
                      ),
                      Text('Door SVG mm · ${_coordinates(doorSvg)}'),
                      Text(
                        'Corridor access SVG mm · ${_coordinates(accessSvg)}',
                      ),
                      Text(
                        'Destination longitudinal · ${_metres(access?.metres)}',
                      ),
                      Text(
                        'Accepted fused position · ${_metres(session.fix.metres)}',
                      ),
                      Text(
                        'Last reliable position · ${_metres(session.lastReliableMetres)}',
                      ),
                      Text(
                        'Remaining distance · ${_metres(session.remainingMetres)}',
                      ),
                      Text(
                        'Movement direction · ${session.movementDirection.name}',
                      ),
                      Text('Navigation state · ${session.state.name}'),
                      Text(
                        'Confidence · ${session.fix.confidence.toStringAsFixed(2)}',
                      ),
                      Text(
                        'Uncertainty · ${_metres(session.fix.uncertaintyMetres)}',
                      ),
                      Text(
                        'Arrival radius · ${_metres(session.settings.arrivalRadiusMetres)}',
                      ),
                      Text(
                        'Arrival validation · ${session.arrivalValidation.name}',
                      ),
                      Text(
                        'Route calculation · ${session.routeCalculationMicros == null ? '—' : '${session.routeCalculationMicros} μs'}',
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _coordinates(MapPixel? point) => point == null
    ? '—'
    : '${point.x.toStringAsFixed(1)}, ${point.y.toStringAsFixed(1)}';
String _metres(double? metres) =>
    metres == null ? '—' : '${metres.toStringAsFixed(2)} m';
