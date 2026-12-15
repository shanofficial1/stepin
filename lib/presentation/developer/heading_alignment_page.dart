import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../config/map_display_settings.dart';
import '../../config/site_config.dart';
import '../../engine/motion/phone_heading.dart';
import '../../infrastructure/motion/motion_source.dart';
import '../map/floor_plan_projection.dart';

class HeadingAlignmentPage extends StatefulWidget {
  const HeadingAlignmentPage({
    required this.site,
    required this.heading,
    required this.settings,
    required this.save,
    this.diagnostics,
    super.key,
  });
  final SiteConfig? site;
  final ValueListenable<double?>? heading;
  final ValueListenable<HeadingDiagnostics>? diagnostics;
  final ValueNotifier<MapDisplaySettings> settings;
  final Future<void> Function(MapDisplaySettings) save;

  @override
  State<HeadingAlignmentPage> createState() => _HeadingAlignmentPageState();
}

class _HeadingAlignmentPageState extends State<HeadingAlignmentPage> {
  late double? _draft = widget.settings.value.headingOffsetDegrees;
  late final double? _corridorBearing = widget.site == null
      ? null
      : FloorPlanProjection(widget.site!).corridorHeadingDegrees;
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await widget.save(
        widget.settings.value.withHeading(
          _draft == null ? null : wrapHeading(_draft!),
        ),
      );
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Heading alignment saved.')),
        );
      }
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not save heading alignment.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _accuracy(int? code) => switch (code) {
    3 => 'high',
    2 => 'medium',
    1 => 'low',
    0 => 'unreliable',
    _ => 'unknown',
  };

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Heading Alignment')),
    body: ListenableBuilder(
      listenable: Listenable.merge([widget.heading, widget.diagnostics]),
      builder: (_, _) {
        final measured = widget.heading?.value;
        final detail = widget.diagnostics?.value ?? noHeadingDiagnostics;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              measured == null
                  ? 'Phone heading unavailable or unreliable'
                  : 'Phone heading ${measured.toStringAsFixed(0)}°',
            ),
            Text(
              'Rotation vector ${detail.rotationVector?.name ?? 'unknown'} · Accuracy ${_accuracy(detail.rotationAccuracy)}',
            ),
            if (detail.rotationErrorDegrees case final degrees?)
              Text('Reported heading error ${degrees.toStringAsFixed(0)}°'),
            Text('Accelerometer ${detail.accelerometer?.name ?? 'unknown'}'),
            Text(
              'Magnetometer ${detail.magnetometer?.name ?? 'unknown'} · Accuracy ${_accuracy(detail.magneticAccuracy)}',
            ),
            if (detail.source case final source?)
              Text('Heading source $source'),
            Text(
              'Saved map heading offset ${widget.settings.value.headingOffsetDegrees?.toStringAsFixed(0) ?? '—'}°',
            ),
            if (_corridorBearing case final bearing?)
              Text(
                'B1 → B3 on the displayed map ${bearing.toStringAsFixed(0)}°',
              )
            else
              const Text(
                'Confirm the B1 and B3 map references to use corridor alignment.',
              ),
            if (measured != null)
              Semantics(
                label: 'Phone direction preview',
                child: Center(
                  child: Transform.rotate(
                    angle: (measured + (_draft ?? 0)) * math.pi / 180,
                    child: const Icon(Icons.navigation, size: 64),
                  ),
                ),
              ),
            Text('Manual adjustment ${_draft?.toStringAsFixed(0) ?? '—'}°'),
            Slider(
              min: 0,
              max: 360,
              divisions: 360,
              value: _draft ?? 0,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _draft = value),
            ),
            const Text(
              'Hold the phone in your normal viewing pose. Face from B1 toward B3, then tap Align to corridor and Save.',
            ),
            if (measured == null)
              const Text(
                'Automatic alignment needs a reliable live heading. Hold the phone steady away from nearby metal or magnets. You can still set and save the manual offset.',
              ),
            FilledButton.tonal(
              onPressed: _saving || measured == null || _corridorBearing == null
                  ? null
                  : () {
                      final current = widget.heading?.value;
                      if (current != null) {
                        setState(
                          () => _draft = mapHeadingOffset(
                            current,
                            _corridorBearing,
                          ),
                        );
                      }
                    },
              child: const Text('Align to corridor'),
            ),
            Wrap(
              spacing: 12,
              children: [
                TextButton(
                  onPressed: _saving
                      ? null
                      : () => setState(() => _draft = null),
                  child: const Text('Reset'),
                ),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        );
      },
    ),
  );
}
