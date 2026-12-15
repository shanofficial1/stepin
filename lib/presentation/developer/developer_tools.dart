import 'package:flutter/material.dart';

import '../../app/ble_scan_controller.dart';
import '../../app/corridor_position_controller.dart';
import '../../app/distance_calibration_provider.dart';
import '../../app/fusion_controller.dart';
import '../../app/navigation_controller.dart';
import '../../config/site_config.dart';
import '../../config/map_display_settings.dart';
import '../../domain/path_segment.dart';
import '../../infrastructure/navigation_store.dart';
import 'ble_scanner_page.dart';
import 'corridor_position_page.dart';
import 'fingerprint_page.dart';
import 'heading_alignment_page.dart';
import 'positioning_monitor_page.dart';
import 'map_configuration_page.dart';
import 'map_coordinate_inspector.dart';
import 'motion_test_page.dart';
import 'navigation_debug_page.dart';
import 'navigation_settings_page.dart';
import 'pdr_test_page.dart';
import 'sensor_fusion_page.dart';
import 'step_test_page.dart';
import 'walking_dataset_page.dart';

class DeveloperTools extends StatelessWidget {
  const DeveloperTools({
    required this.scanner,
    this.position,
    this.path,
    this.fusion,
    this.site,
    this.onReferencesChanged,
    this.navigation,
    this.navigationStore,
    this.calibration,
    this.mapDisplay,
    this.saveMapDisplay,
    super.key,
  });

  final BleScanController scanner;
  final CorridorPositionController? position;
  final PathSegment? path;
  final FusionController? fusion;
  final SiteConfig? Function()? site;
  final Future<void> Function(SiteConfig)? onReferencesChanged;
  final NavigationController? navigation;
  final NavigationStore? navigationStore;
  final DistanceCalibrationProvider? calibration;
  final ValueNotifier<MapDisplaySettings>? mapDisplay;
  final Future<void> Function(MapDisplaySettings)? saveMapDisplay;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Developer Tools')),
    body: SafeArea(
      child: ListView(
        children: [
          if (fusion case final controller?) ...[
            ListTile(
              leading: const Icon(Icons.monitor_heart_outlined),
              title: const Text('Positioning Monitor'),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => PositioningMonitorPage(
                    controller: controller,
                    site: site?.call(),
                    calibration: calibration,
                  ),
                ),
              ),
            ),
          ],
          if (mapDisplay != null && saveMapDisplay != null)
            ListTile(
              leading: const Icon(Icons.explore_outlined),
              title: const Text('Heading Alignment'),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => HeadingAlignmentPage(
                    site: site?.call(),
                    heading: fusion?.phoneHeading,
                    diagnostics: fusion?.headingDiagnostics,
                    settings: mapDisplay!,
                    save: saveMapDisplay!,
                  ),
                ),
              ),
            ),
          if (site?.call() case final configured?)
            ListTile(
              leading: const Icon(Icons.fingerprint),
              title: const Text('Fingerprint calibration'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => FingerprintPage(
                    site: configured,
                    scanner: scanner,
                    previewEnabled: calibration?.fingerprintPreview ?? true,
                  ),
                ),
              ),
            ),
          if (navigationStore case final store?)
            ListTile(
              leading: const Icon(Icons.tune),
              title: const Text('Navigation settings'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => NavigationSettingsPage(store),
                ),
              ),
            ),
          if (site?.call() != null)
            ListTile(
              leading: const Icon(Icons.map_outlined),
              title: const Text('Map and Beacon Configuration'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (context) => MapConfigurationPage(
                    site: calibration?.apply(site!.call()!) ?? site!.call()!,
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
            leading: const Icon(Icons.sensors),
            title: const Text('Walking Pattern Dataset Collector'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) => const WalkingDatasetPage(),
              ),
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
            title: const Text('System Test'),
            subtitle: const Text('Live BLE, steps, PDR and sensor fusion'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) => SensorFusionPage(
                  controller: fusion,
                  site: site?.call(),
                  navigation: navigation,
                ),
              ),
            ),
          ),
          if (navigation != null && site?.call() != null)
            ListTile(
              leading: const Icon(Icons.navigation_outlined),
              title: const Text('Navigation Debug'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (context) => NavigationDebugPage(
                    site: site!.call()!,
                    navigation: navigation!,
                    position: fusion?.displayedMetres,
                    heldAge: fusion?.heldAge,
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
