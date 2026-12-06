import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/site_config.dart';
import '../../config/site_config_parser.dart';
import '../map/corridor_map.dart';
import '../map/floor_plan_projection.dart';

class MapCoordinateInspector extends StatefulWidget {
  const MapCoordinateInspector({
    required this.site,
    required this.onReferencesChanged,
    super.key,
  });

  final SiteConfig site;
  final Future<void> Function(SiteConfig) onReferencesChanged;

  @override
  State<MapCoordinateInspector> createState() => _MapCoordinateInspectorState();
}

class _MapCoordinateInspectorState extends State<MapCoordinateInspector> {
  static const _start = 'corridor:start', _end = 'corridor:end';
  late var _site = widget.site;
  var _target = _start;
  var _geometry = true;
  var _beacons = false;
  var _saving = false;
  MapPick? _pick;

  MapPixel? get _confirmed => switch (_target) {
    _start => _site.references.start,
    _end => _site.references.end,
    _ => _site.references.entrances[_target],
  };

  Future<void> _confirm(MapPixel? point) async {
    final current = _site.references;
    final entrances = Map.of(current.entrances);
    if (_target != _start && _target != _end) {
      if (point == null) {
        entrances.remove(_target);
      } else {
        entrances[_target] = point;
      }
    }
    setState(() => _saving = true);
    try {
      final site = applyFloorPlanReferences(
        _site,
        FloorPlanReferences(
          start: _target == _start ? point : current.start,
          end: _target == _end ? point : current.end,
          entrances: Map.unmodifiable(entrances),
        ),
      );
      await widget.onReferencesChanged(site);
      if (mounted) setState(() => _site = site);
    } on PlatformException catch (error) {
      _message(error.message ?? 'Could not save reference');
    } on FormatException catch (error) {
      _message(error.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _selectPoint(MapPixel point) {
    final projection = FloorPlanProjection(_site);
    final pick = projection.pick(projection.sceneAtSvg(point), 0.07);
    if (pick != null) setState(() => _pick = pick);
  }

  Future<void> _enterCoordinates() async {
    final box = _site.floorPlan!.viewBox;
    final form = GlobalKey<FormState>();
    double? x, y;
    Widget field(
      String label,
      double? initial,
      double min,
      double max,
      ValueChanged<double?> saved,
    ) => TextFormField(
      initialValue: initial?.toString(),
      decoration: InputDecoration(labelText: label),
      keyboardType: const TextInputType.numberWithOptions(
        signed: true,
        decimal: true,
      ),
      validator: (text) {
        final value = double.tryParse(text ?? '');
        return value != null && value.isFinite && value >= min && value <= max
            ? null
            : 'Enter a coordinate inside the viewBox';
      },
      onSaved: (text) => saved(double.tryParse(text ?? '')),
    );
    final point = await showDialog<MapPixel>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Enter SVG coordinates in mm'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              field(
                'X',
                _pick?.svg.x,
                box.x,
                box.x + box.width,
                (value) => x = value,
              ),
              field(
                'Y',
                _pick?.svg.y,
                box.y,
                box.y + box.height,
                (value) => y = value,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                form.currentState!.save();
                Navigator.pop(context, (x: x!, y: y!));
              }
            },
            child: const Text('Select point'),
          ),
        ],
      ),
    );
    if (mounted && point != null) _selectPoint(point);
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    _message('Copied');
  }

  @override
  Widget build(BuildContext context) {
    final floor = _site.floorPlan!;
    final pick = _pick;
    final suggestion = floor.suggestedOpenings[_target];
    final targetPoint = _confirmed;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Map Coordinate Inspector'),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Map overlays and export',
            onSelected: (item) {
              if (item == 'copy') {
                _copy(
                  const JsonEncoder.withIndent('  ')
                      .convert(encodeFloorPlanReferences(_site.references)),
                );
              } else {
                setState(() {
                  if (item == 'geometry') _geometry = !_geometry;
                  if (item == 'beacons') _beacons = !_beacons;
                });
              }
            },
            itemBuilder: (context) => [
              CheckedPopupMenuItem(
                value: 'geometry',
                checked: _geometry,
                child: const Text('Navigation geometry'),
              ),
              CheckedPopupMenuItem(
                value: 'beacons',
                checked: _beacons,
                child: const Text('Beacon positions'),
              ),
              const PopupMenuItem(
                value: 'copy',
                child: Text('Copy alignment JSON'),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              flex: 3,
              child: CorridorMap(
                key: ValueKey((
                  _site.map.originPixels,
                  _site.map.rotationRadians,
                  _site.hasCorridorAlignment,
                )),
                site: _site,
                destination: null,
                showGeometry: _geometry,
                showBeacons: _beacons,
                inspectedPoint: pick?.svg,
                onMapPick: (point) => setState(() => _pick = point),
              ),
            ),
            Flexible(
              flex: 2,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                children: [
                  if (pick == null)
                    const Text('Tap the plan to inspect a point.')
                  else ...[
                    Text('Roomino mm · ${_coordinates(pick.roomino)}'),
                    Text('SVG mm · ${_coordinates(pick.svg)}'),
                    if (pick.geometryId case final id?)
                      Text('Geometry ID · $id'),
                  ],
                  Wrap(
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: pick == null
                            ? null
                            : () => _copy(
                                'Roomino mm: ${_coordinates(pick.roomino)}\nSVG mm: ${_coordinates(pick.svg)}'
                                '${pick.geometryId == null ? '' : '\nGeometry ID: ${pick.geometryId}'}',
                              ),
                        child: const Text('Copy coordinates'),
                      ),
                      TextButton(
                        onPressed: _enterCoordinates,
                        child: const Text('Enter SVG coordinates'),
                      ),
                    ],
                  ),
                  DropdownButton<String>(
                    isExpanded: true,
                    value: _target,
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _target = value!),
                    items: [
                      const DropdownMenuItem(
                        value: _start,
                        child: Text('B1 corridor reference'),
                      ),
                      const DropdownMenuItem(
                        value: _end,
                        child: Text('B3 corridor reference'),
                      ),
                      for (final room in _site.destinations.where(
                        (room) => room.outlineSvg.isNotEmpty,
                      ))
                        DropdownMenuItem(
                          value: room.id,
                          child: Text(
                            room.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                  if (targetPoint != null)
                    Text('Confirmed SVG mm · ${_coordinates(targetPoint)}'),
                  if (suggestion != null)
                    TextButton(
                      onPressed: () => _selectPoint(
                        segmentMidpoint(floor.openings[suggestion]!),
                      ),
                      child: Text('Select provisional door $suggestion'),
                    ),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton(
                        onPressed: _saving || pick == null
                            ? null
                            : () => _confirm(pick.svg),
                        child: const Text('Confirm reference'),
                      ),
                      if (targetPoint != null)
                        TextButton(
                          onPressed: _saving ? null : () => _confirm(null),
                          child: const Text('Clear reference'),
                        ),
                    ],
                  ),
                  if (_site.alignmentIssue case final issue?)
                    Text(issue)
                  else
                    const Text('Corridor aligned to the confirmed references'),
                  if (_beacons && !_site.hasCorridorAlignment)
                    const Text('Beacon overlay requires a corridor alignment.'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _coordinates(MapPixel point) =>
    '${point.x.toStringAsFixed(3)}, ${point.y.toStringAsFixed(3)}';
