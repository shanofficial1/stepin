import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../config/navigation_tuning.dart';
import '../config/map_display_settings.dart';
import '../config/positioning_options.dart';
import '../config/site_config.dart';
import '../engine/fusion/ble_reliability.dart';
import '../engine/localization/corridor_localizer.dart';
import '../infrastructure/ble/ble_scanner.dart';
import '../infrastructure/distance_calibration_store.dart';
import '../infrastructure/motion/motion_source.dart';
import '../infrastructure/navigation_store.dart';
import '../presentation/developer/developer_tools.dart';
import '../presentation/developer/map_coordinate_inspector.dart';
import '../presentation/map/map_home.dart';
import '../presentation/map/floor_plan_projection.dart';
import '../presentation/settings/distance_calibration_page.dart';
import 'ble_scan_controller.dart';
import 'corridor_position_controller.dart';
import 'distance_calibration_provider.dart';
import 'fusion_controller.dart';

class WayApp extends StatefulWidget {
  const WayApp({
    required this.loadConfig,
    this.bleScanner,
    this.motionEvents,
    this.reliablePositionMeters,
    this.saveReferences,
    this.navigationStore,
    this.calibrationStore,
    super.key,
  });

  final Future<SiteConfig?> Function() loadConfig;
  final BleScanner? bleScanner;
  final Stream<MotionEvent> Function()? motionEvents;
  final ValueListenable<double?>? reliablePositionMeters;
  final Future<void> Function(SiteConfig)? saveReferences;
  final NavigationStore? navigationStore;
  final DistanceCalibrationStore? calibrationStore;

  @override
  State<WayApp> createState() => _WayAppState();
}

class _WayAppState extends State<WayApp> {
  late final Future<
    (SiteConfig?, NavigationTuning, MapDisplaySettings, PositioningOptions)
  >
  _config;
  DistanceCalibrationProvider? _calibration;

  @override
  void initState() {
    super.initState();
    _config = _load();
  }

  Future<
    (SiteConfig?, NavigationTuning, MapDisplaySettings, PositioningOptions)
  >
  _load() async {
    final pendingSite = widget.loadConfig();
    final tuning = widget.navigationStore?.loadSettings();
    final display = widget.navigationStore?.loadMapDisplay();
    final positioning = widget.navigationStore?.loadPositioningOptions();
    final site = await pendingSite;
    if (widget.calibrationStore case final store? when site != null) {
      final calibration = await DistanceCalibrationProvider.load(site, store);
      if (mounted) {
        _calibration = calibration;
      } else {
        calibration.dispose();
      }
    }
    return (
      site,
      await tuning ?? const NavigationTuning(),
      await display ?? const MapDisplaySettings(),
      await positioning ?? const PositioningOptions(),
    );
  }

  @override
  void dispose() {
    _calibration?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'WAY',
    theme: ThemeData(colorSchemeSeed: const Color(0xFF166857)),
    home:
        FutureBuilder<
          (
            SiteConfig?,
            NavigationTuning,
            MapDisplaySettings,
            PositioningOptions,
          )
        >(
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
                          if (snapshot.error case FormatException(
                            :final message,
                          ))
                            Text(message, textAlign: TextAlign.center),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }
            return _ConfiguredHome(
              site: snapshot.data?.$1,
              tuning: snapshot.data!.$2,
              mapDisplay: snapshot.data!.$3,
              positioning: snapshot.data!.$4,
              navigationStore: widget.navigationStore,
              calibration: _calibration,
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
    required this.tuning,
    required this.mapDisplay,
    required this.positioning,
    this.navigationStore,
    this.calibration,
  });

  final SiteConfig? site;
  final BleScanner? scanner;
  final Stream<MotionEvent> Function()? motionEvents;
  final ValueListenable<double?>? reliablePositionMeters;
  final Future<void> Function(SiteConfig)? saveReferences;
  final NavigationTuning tuning;
  final MapDisplaySettings mapDisplay;
  final PositioningOptions positioning;
  final NavigationStore? navigationStore;
  final DistanceCalibrationProvider? calibration;

  @override
  State<_ConfiguredHome> createState() => _ConfiguredHomeState();
}

class _ConfiguredHomeState extends State<_ConfiguredHome> {
  late final BleScanController _ble;
  CorridorPositionController? _position;
  FusionController? _fusion;
  late SiteConfig? _site;
  late final _mapDisplay = ValueNotifier(widget.mapDisplay);
  late final _positioning = ValueNotifier(widget.positioning);
  double? _corridorHeading;
  int _calibrationRevision = 0;
  NavigationTuning? get _tuning =>
      widget.navigationStore == null ? null : widget.tuning;

  @override
  void initState() {
    super.initState();
    _site = widget.site;
    final original = widget.site;
    if (original != null) {
      _corridorHeading = FloorPlanProjection(original).corridorHeadingDegrees;
    }
    final calibration = widget.calibration;
    final site = original == null
        ? null
        : calibration?.apply(original) ?? original;
    _ble = BleScanController(
      beacons: site?.beacons ?? const [],
      scanner: widget.scanner,
      filterSettings: _tuning?.rssi,
      staleTimeout: _tuning?.staleTimeout,
      options: _positioning.value,
      calibrationMode: calibration?.mode,
    );
    if (site != null) {
      final localizer = _localizerFor(site);
      _position = CorridorPositionController(
        _ble,
        localizer: localizer,
        updateInterval:
            _tuning?.updateInterval ?? const Duration(milliseconds: 100),
        staleTimeout: _tuning?.staleTimeout,
      );
      if (widget.scanner != null || widget.motionEvents != null) {
        _fusion = FusionController(
          path: site.corridor,
          radio: _position!,
          scanner: _ble,
          reliability: BleReliabilityEstimator(
            site,
            localizer,
            settings: _tuning?.reliability ?? const BleReliabilitySettings(),
          ),
          motionEvents: widget.motionEvents?.call(),
          tuning: _tuning,
          store: widget.navigationStore,
          site: site,
          options: _positioning.value,
          headingAlignment: _tuning == null
              ? null
              : () => (
                  corridorDegrees: _corridorHeading,
                  offsetDegrees: _mapDisplay.value.headingOffsetDegrees,
                ),
        );
      }
    }
    calibration?.addListener(_applyCalibration);
  }

  CorridorLocalizer _localizerFor(SiteConfig site) => CorridorLocalizer(
    site,
    settings: _tuning == null
        ? null
        : CorridorEstimatorSettings(
            maxMultiBeaconSpanMeters:
                2 * _tuning!.fusion.displayUncertaintyLimitMeters,
          ),
  );

  void _applyCalibration() {
    final calibration = widget.calibration!;
    final position = _position;
    if (calibration.revision == _calibrationRevision || position == null) {
      return;
    }
    _calibrationRevision = calibration.revision;
    final site = calibration.apply(widget.site!);
    final cutoff = position.radioClockMicros;
    final localizer = _localizerFor(site);
    _ble.applyCalibration(calibration.mode, site.beacons);
    if (_fusion case final fusion?) {
      fusion.replaceRadioCalibration(
        BleReliabilityEstimator(
          site,
          localizer,
          settings: fusion.reliability.settings,
        ),
        cutoff,
      );
    }
    position.replaceEstimator(localizer, afterMicros: cutoff);
  }

  Future<void> _updateMap(SiteConfig site) async {
    await widget.saveReferences?.call(site);
    if (mounted) {
      setState(() {
        _site = site;
        _corridorHeading = FloorPlanProjection(site).corridorHeadingDegrees;
      });
    }
  }

  Future<void> _saveMapDisplay(MapDisplaySettings next) async {
    await widget.navigationStore?.saveMapDisplay(next);
    if (mounted) _mapDisplay.value = next;
  }

  Future<void> _savePositioning(PositioningOptions next) async {
    await widget.navigationStore?.savePositioningOptions(next);
    if (!mounted) return;
    final current = _positioning.value;
    final filterChanged =
        next.filter != current.filter ||
        (next.filter.incrementDb != null &&
            next.incrementInterval != current.incrementInterval);
    final distanceFilterChanged =
        next.distanceFilter != current.distanceFilter ||
        (next.distanceFilter.incrementMetres != null &&
            next.incrementInterval != current.incrementInterval);
    final estimatorChanged = next.estimator != current.estimator;
    _ble.applyFilterOptions(next);
    final fusion = _fusion;
    fusion?.applyPositioningOptions(next);
    if (_position case final position?
        when filterChanged || distanceFilterChanged || estimatorChanged) {
      final cutoff = position.radioClockMicros;
      if (fusion != null) {
        fusion.reliability.reset();
        fusion.replaceRadioCalibration(
          fusion.reliability,
          cutoff,
          filterChanged: filterChanged,
          distanceFilterChanged: distanceFilterChanged,
          estimatorChanged: estimatorChanged,
        );
      }
      position.replaceEstimator(position.localizer, afterMicros: cutoff);
    } else if (next.simpleTwoBeaconTracking !=
        current.simpleTwoBeaconTracking) {
      _position?.refreshTrackingMode();
    }
    _positioning.value = next;
  }

  @override
  void dispose() {
    widget.calibration?.removeListener(_applyCalibration);
    _fusion?.dispose();
    _position?.dispose();
    _ble.dispose();
    _mapDisplay.dispose();
    _positioning.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MapHome(
    site: _site,
    tuning: _tuning,
    scanner: _ble,
    mapDisplay: widget.navigationStore == null ? null : _mapDisplay,
    positioningOptions: _positioning,
    phoneHeading: _fusion?.phoneHeading,
    acquisitionStatus: _tuning == null ? null : _fusion?.acquisitionStatus,
    onAlignMap: _site?.floorPlan == null
        ? null
        : () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => MapCoordinateInspector(
                site: _site!,
                onReferencesChanged: _updateMap,
              ),
            ),
          ),
    calibration: widget.calibration,
    onOpenSettings: widget.calibration == null && widget.navigationStore == null
        ? null
        : () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => CalibrationSettingsPage(
                provider: widget.calibration,
                scanner: _ble,
                mapDisplay: _mapDisplay,
                saveMapDisplay: _saveMapDisplay,
                positioning: _positioning,
                savePositioning: _savePositioning,
              ),
            ),
          ),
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
          navigationStore: widget.navigationStore,
          calibration: widget.calibration,
          mapDisplay: _mapDisplay,
          saveMapDisplay: _saveMapDisplay,
        ),
      ),
    ),
  );
}
