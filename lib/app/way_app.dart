import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../config/site_config.dart';
import '../engine/fusion/ble_reliability.dart';
import '../engine/localization/corridor_localizer.dart';
import '../infrastructure/ble/ble_scanner.dart';
import '../infrastructure/motion/motion_source.dart';
import '../presentation/developer/developer_tools.dart';
import '../presentation/map/map_home.dart';
import 'ble_scan_controller.dart';
import 'corridor_position_controller.dart';
import 'fusion_controller.dart';

class WayApp extends StatefulWidget {
  const WayApp({
    required this.loadConfig,
    this.bleScanner,
    this.motionEvents,
    this.reliablePositionMeters,
    this.saveReferences,
    super.key,
  });

  final Future<SiteConfig?> Function() loadConfig;
  final BleScanner? bleScanner;
  final Stream<MotionEvent> Function()? motionEvents;
  final ValueListenable<double?>? reliablePositionMeters;
  final Future<void> Function(SiteConfig)? saveReferences;

  @override
  State<WayApp> createState() => _WayAppState();
}

class _WayAppState extends State<WayApp> {
  late final Future<SiteConfig?> _config;

  @override
  void initState() {
    super.initState();
    _config = widget.loadConfig();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'WAY',
    theme: ThemeData(colorSchemeSeed: const Color(0xFF166857)),
    home: FutureBuilder<SiteConfig?>(
      future: _config,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(
              child: CircularProgressIndicator(
                semanticsLabel: 'Loading building configuration',
              ),
            ),
          );
        }
        if (snapshot.hasError) {
          return Scaffold(
            body: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Building configuration unavailable'),
                      if (snapshot.error case FormatException(:final message))
                        Text(message, textAlign: TextAlign.center),
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        return _ConfiguredHome(
          site: snapshot.data,
          scanner: widget.bleScanner,
          motionEvents: widget.motionEvents,
          reliablePositionMeters: widget.reliablePositionMeters,
          saveReferences: widget.saveReferences,
        );
      },
    ),
  );
}

class _ConfiguredHome extends StatefulWidget {
  const _ConfiguredHome({
    required this.site,
    required this.scanner,
    required this.motionEvents,
    required this.reliablePositionMeters,
    required this.saveReferences,
  });

  final SiteConfig? site;
  final BleScanner? scanner;
  final Stream<MotionEvent> Function()? motionEvents;
  final ValueListenable<double?>? reliablePositionMeters;
  final Future<void> Function(SiteConfig)? saveReferences;

  @override
  State<_ConfiguredHome> createState() => _ConfiguredHomeState();
}

class _ConfiguredHomeState extends State<_ConfiguredHome> {
  late final BleScanController _ble;
  CorridorPositionController? _position;
  FusionController? _fusion;
  late SiteConfig? _site;

  @override
  void initState() {
    super.initState();
    _site = widget.site;
    _ble = BleScanController(
      beacons: widget.site?.beacons ?? const [],
      scanner: widget.scanner,
    );
    final site = widget.site;
    if (site != null) {
      final localizer = CorridorLocalizer(site);
      _position = CorridorPositionController(_ble, localizer: localizer);
      if (widget.scanner != null || widget.motionEvents != null) {
        _fusion = FusionController(
          path: site.corridor,
          radio: _position!,
          scanner: _ble,
          reliability: BleReliabilityEstimator(site, localizer),
          motionEvents: widget.motionEvents?.call(),
        );
      }
    }
  }

  Future<void> _updateMap(SiteConfig site) async {
    await widget.saveReferences?.call(site);
    if (mounted) setState(() => _site = site);
  }

  @override
  void dispose() {
    _fusion?.dispose();
    _position?.dispose();
    _ble.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MapHome(
    site: _site,
    reliablePositionMeters:
        widget.reliablePositionMeters ?? _fusion?.displayedMetres,
    heldPositionAge: widget.reliablePositionMeters == null
        ? _fusion?.heldAge
        : null,
    navigationFix: widget.reliablePositionMeters == null
        ? _fusion?.navigationFix
        : null,
    onOpenDeveloperTools: (navigation) => Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => DeveloperTools(
          scanner: _ble,
          position: _position,
          path: _site?.corridor,
          fusion: _fusion,
          site: () => _site,
          onReferencesChanged: _updateMap,
          navigation: navigation,
        ),
      ),
    ),
  );
}
