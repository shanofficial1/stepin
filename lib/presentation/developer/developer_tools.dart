import 'package:flutter/material.dart';

import '../../app/ble_scan_controller.dart';
import '../../app/corridor_position_controller.dart';
import '../../app/fusion_controller.dart';
import '../../config/site_config.dart';
import '../../domain/path_segment.dart';
import 'ble_scanner_page.dart';
import 'corridor_position_page.dart';
import 'map_configuration_page.dart';
import 'map_coordinate_inspector.dart';
import 'motion_test_page.dart';
import 'pdr_test_page.dart';
import 'sensor_fusion_page.dart';
import 'step_test_page.dart';

class DeveloperTools extends StatelessWidget {
  const DeveloperTools({
    required this.scanner,
    this.position,
    this.path,
    this.fusion,
    this.site,
    this.onReferencesChanged,
    super.key,
  });

  final BleScanController scanner;
  final CorridorPositionController? position;
  final PathSegment? path;
  final FusionController? fusion;
  final SiteConfig? Function()? site;
  final Future<void> Function(SiteConfig)? onReferencesChanged;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Developer Tools')),
    body: SafeArea(
      child: ListView(
        children: [
          if (site?.call() != null)
            ListTile(
              leading: const Icon(Icons.map_outlined),
              title: const Text('Map and Beacon Configuration'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (context) => MapConfigurationPage(
                    site: site!.call()!,
                    scanner: scanner,
                    fusion: fusion,
                  ),
                ),
              ),
            ),
          if (site?.call()?.floorPlan != null && onReferencesChanged != null)
            ListTile(
              leading: const Icon(Icons.ads_click),
              title: const Text('Map Coordinate Inspector'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (context) => MapCoordinateInspector(
                    site: site!.call()!,
                    onReferencesChanged: onReferencesChanged!,
                  ),
                ),
              ),
            ),
          ListTile(
            leading: const Icon(Icons.bluetooth_searching),
            title: const Text('BLE Scanner'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) => BleScannerPage(scanner: scanner),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.my_location),
            title: const Text('Corridor Position'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) =>
                    CorridorPositionPage(controller: position),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.show_chart),
            title: const Text('Motion Test'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (context) => const MotionTestPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.directions_walk),
            title: const Text('Step Test'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (context) => const StepTestPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.route_outlined),
            title: const Text('PDR Test'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) => PdrTestPage(
                  path: path,
                  position: position,
                  scanner: scanner,
                ),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.track_changes),
            title: const Text('Sensor Fusion Debug'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) => SensorFusionPage(controller: fusion),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
