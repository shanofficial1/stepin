import 'package:flutter/material.dart';

import '../../config/map_display_settings.dart';

class MapDisplayPage extends StatefulWidget {
  const MapDisplayPage({required this.settings, required this.save, super.key});
  final ValueNotifier<MapDisplaySettings> settings;
  final Future<void> Function(MapDisplaySettings) save;

  @override
  State<MapDisplayPage> createState() => _MapDisplayPageState();
}

class _MapDisplayPageState extends State<MapDisplayPage> {
  bool _saving = false;

  Future<void> _save(MapDisplaySettings next) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.save(next);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save map display settings.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Map Display')),
    body: ValueListenableBuilder(
      valueListenable: widget.settings,
      builder: (_, settings, _) => ListView(
        children: [
          SwitchListTile(
            title: const Text('Show Beacon Labels'),
            value: settings.beaconLabels,
            onChanged: _saving
                ? null
                : (value) => _save(settings.withVisibility(labels: value)),
          ),
          SwitchListTile(
            title: const Text('Show Beacon Circles'),
            value: settings.beaconCircles,
            onChanged: _saving
                ? null
                : (value) => _save(settings.withVisibility(circles: value)),
          ),
          SwitchListTile(
            title: const Text('Show Corridor Path'),
            value: settings.corridorPath,
            onChanged: _saving
                ? null
                : (value) => _save(settings.withVisibility(path: value)),
          ),
          SwitchListTile(
            title: const Text('Show Phone Direction Indicator'),
            subtitle: settings.headingOffsetDegrees == null
                ? const Text(
                    'Set the map offset in Developer Tools → Heading Alignment.',
                  )
                : null,
            value: settings.phoneDirection,
            onChanged: _saving
                ? null
                : (value) => _save(settings.withVisibility(direction: value)),
          ),
        ],
      ),
    ),
  );
}
