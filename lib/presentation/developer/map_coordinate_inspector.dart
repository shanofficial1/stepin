import 'dart:convert';
import 'dart:math' as math;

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
  SiteConfig? _preview;
  bool get _corridorTarget => _target == _start || _target == _end;

  MapPixel? get _confirmed => switch (_target) {
    _start => (_preview ?? _site).references.start,
    _end => (_preview ?? _site).references.end,
    _ => _site.references.optionsFor(_target).firstOrNull?.svg,
  };

  Future<void> _confirm(MapPixel? point, {bool accessOnly = false}) async {
    if (_corridorTarget) {
      _previewCorridor(
        _target == _start ? point : (_preview ?? _site).references.start,
        _target == _end ? point : (_preview ?? _site).references.end,
      );
      return;
    }
    final current = _site.references;
    final entrances = Map.of(current.entrances);
    final entranceOptions = Map.of(current.entranceOptions);
    final choices = current.optionsFor(_target);
    final previous = choices.firstOrNull;
    final doorId = _pick?.geometryId;
    final opening = _site.floorPlan!.openings[doorId];
    if (point != null && !accessOnly) {
      final room = _site.destinations.firstWhere((room) => room.id == _target);
      if (opening != null && room.provisionalDoorId == doorId) {
        point = segmentMidpoint(opening);
      } else if (opening != null || !_nearOutline(point, room.outlineSvg)) {
        _message('Choose a threshold on the selected room boundary.');
        return;
      }
    }
    final unchanged =
        previous?.svg == point && previous?.accessOnly == accessOnly;
    final updated = point == null
        ? null
        : EntranceReference(
            svg: point,
            doorId: !accessOnly && opening != null
                ? doorId
                : (unchanged ? previous?.doorId : null),
            transverseVerified:
                unchanged && (previous?.transverseVerified ?? false),
            accessOnly: accessOnly,
          );
    final options = [
      ?updated,
      ...choices
          .skip(1)
          .where(
            (option) =>
                option.svg != updated?.svg &&
                (updated?.doorId == null || option.doorId != updated!.doorId),
          ),
    ];
    if (options.isEmpty) {
      entrances.remove(_target);
      entranceOptions.remove(_target);
    } else {
      entrances[_target] = options.first.svg;
      entranceOptions[_target] = List.unmodifiable(options);
    }
    final references = FloorPlanReferences(
      start: current.start,
      end: current.end,
      entrances: Map.unmodifiable(entrances),
      entranceOptions: Map.unmodifiable(entranceOptions),
      visualAlignment: current.visualAlignment,
    );
    try {
      final site = applyFloorPlanReferences(_site, references);
      final selected = site.destinations.firstWhere(
        (room) => room.id == _target,
      );
      if (point != null &&
          site.hasCorridorAlignment &&
          selected.entrances.firstOrNull?.accessMetres == null) {
        _message(
          accessOnly
              ? 'Pick the verified access near the corridor centreline.'
              : 'This threshold has no clear route to the corridor.',
        );
        return;
      }
      await _save(site);
    } on FormatException catch (error) {
      _message(error.message);
    }
  }

  void _previewCorridor(MapPixel? start, MapPixel? end) {
    final current = _site.references;
    final preview = applyFloorPlanReferences(
      _site,
      FloorPlanReferences(
        start: start,
        end: end,
        entrances: current.entrances,
        entranceOptions: current.entranceOptions,
        visualAlignment: true,
      ),
    );
    setState(() {
      _preview = preview;
      _pick = null;
      if (start != null && end == null) _target = _end;
    });
  }

  Future<void> _save(SiteConfig site) async {
    setState(() => _saving = true);
    try {
      await widget.onReferencesChanged(site);
      if (mounted) {
        setState(() {
          _site = site;
          _preview = null;
          _pick = null;
        });
        _message('Map configuration saved');
      }
    } catch (_) {
      _message('Could not save map configuration');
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
    final mapSite = _preview ?? _site;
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
                  mapSite.map.originPixels,
                  mapSite.map.rotationRadians,
                  mapSite.hasCorridorAlignment,
                )),
                site: mapSite,
                destination: _corridorTarget
                    ? null
                    : mapSite.destinations.firstWhere(
                        (room) => room.id == _target,
                      ),
                showGeometry: _geometry,
                showBeacons: _beacons || _preview?.hasCorridorAlignment == true,
                inspectedPoint: pick?.svg,
                onMapPick: (point) => setState(() => _pick = point),
              ),
            ),
            Flexible(
              flex: 2,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                children: [
                  if (_corridorTarget) ...[
                    Text(
                      _target == _start
                          ? 'B1 · top centreline at the High Performance and MSc II partition.'
                          : 'B3 · bottom centreline at the verified Faculty Chamber end.',
                    ),
                    const Text(
                      'Check the halfway B2 marker against the A11 middle light.',
                    ),
                    if (floor.corridorSuggestion case final guide?) ...[
                      Text(
                        'Side walls span '
                        '${(guide.shorterWallMm / 1000).toStringAsFixed(3)} m and '
                        '${(guide.longerWallMm / 1000).toStringAsFixed(3)} m. '
                        'Verify the beacon endpoints on site.',
                      ),
                      TextButton(
                        onPressed: _saving
                            ? null
                            : () => _previewCorridor(
                                guide.overlap.start,
                                guide.overlap.end,
                              ),
                        child: const Text('Preview suggested corridor'),
                      ),
                    ],
                  ] else
                    const Text(
                      'Tap the room threshold or its verified corridor access point.',
                    ),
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
                      if (pick != null)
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
                        : (value) => setState(() {
                            _target = value!;
                            _pick = null;
                          }),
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
                    Text(
                      '${_corridorTarget && _preview != null ? 'Preview' : 'Confirmed'} SVG mm · ${_coordinates(targetPoint)}',
                    ),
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
                        onPressed:
                            _saving ||
                                pick == null ||
                                (!_corridorTarget && _preview != null)
                            ? null
                            : () => _confirm(pick.svg),
                        child: Text(
                          _corridorTarget
                              ? 'Use endpoint'
                              : 'Confirm threshold',
                        ),
                      ),
                      if (!_corridorTarget && _site.hasCorridorAlignment)
                        TextButton(
                          onPressed: _saving || pick == null || _preview != null
                              ? null
                              : () => _confirm(pick.svg, accessOnly: true),
                          child: const Text('Confirm corridor access'),
                        ),
                      if (targetPoint != null)
                        TextButton(
                          onPressed: _saving ? null : () => _confirm(null),
                          child: const Text('Clear reference'),
                        ),
                    ],
                  ),
                  if (_preview case final draft?)
                    Wrap(
                      spacing: 8,
                      children: [
                        FilledButton(
                          onPressed:
                              !_saving &&
                                  (draft.hasCorridorAlignment ||
                                      (draft.references.start == null &&
                                          draft.references.end == null))
                              ? () => _save(draft)
                              : null,
                          child: Text(
                            draft.hasCorridorAlignment
                                ? 'Save corridor'
                                : 'Save reset',
                          ),
                        ),
                        TextButton(
                          onPressed: _saving
                              ? null
                              : () => setState(() => _preview = null),
                          child: const Text('Discard preview'),
                        ),
                      ],
                    ),
                  if (_corridorTarget && _site.hasCorridorAlignment)
                    TextButton(
                      onPressed: _saving
                          ? null
                          : () => _previewCorridor(null, null),
                      child: const Text('Reset corridor'),
                    ),
                  if (mapSite.alignmentIssue case final issue?)
                    Text(issue)
                  else
                    Text(
                      _preview == null
                          ? 'Corridor aligned to the confirmed references'
                          : 'Preview · B2 is halfway between B1 and B3',
                    ),
                  if (mapSite.alignmentNotice case final notice?) Text(notice),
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

bool _nearOutline(MapPixel p, List<MapPixel> outline) {
  var a = outline.last;
  for (final b in outline) {
    final dx = b.x - a.x, dy = b.y - a.y;
    final square = dx * dx + dy * dy;
    if (square > 0) {
      final t = (((p.x - a.x) * dx + (p.y - a.y) * dy) / square).clamp(
        0.0,
        1.0,
      );
      final x = p.x - a.x - t * dx, y = p.y - a.y - t * dy;
      if (math.sqrt(x * x + y * y) <= 350) return true;
    }
    a = b;
  }
  return false;
}
