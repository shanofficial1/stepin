import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide NavigationDestination;

import '../../app/navigation_controller.dart';
import '../../app/ble_scan_controller.dart';
import '../../app/distance_calibration_provider.dart';
import '../../app/fusion_controller.dart';
import '../../config/distance_calibration.dart';
import '../../config/navigation_tuning.dart';
import '../../config/map_display_settings.dart';
import '../../config/positioning_options.dart';
import '../../config/site_config.dart';
import '../../engine/navigation/destination_service.dart';
import '../../engine/navigation/navigation_service.dart';
import '../../engine/navigation/route_calculation_service.dart';
import '../../infrastructure/ble/ble_scanner.dart';
import 'corridor_camera.dart';
import 'corridor_map.dart';
import 'map_viewport_settings.dart';
import 'room_search.dart';

class MapHome extends StatefulWidget {
  const MapHome({
    required this.site,
    this.reliablePositionMeters,
    this.heldPositionAge,
    this.navigationFix,
    this.navigationSettings = const NavigationSettings(),
    this.onOpenDeveloperTools,
    this.tuning,
    this.scanner,
    this.calibration,
    this.onOpenSettings,
    this.acquisitionStatus,
    this.onAlignMap,
    this.mapDisplay,
    this.positioningOptions,
    this.phoneHeading,
    super.key,
  });

  final SiteConfig? site;
  final ValueListenable<double?>? reliablePositionMeters;
  final ValueListenable<Duration?>? heldPositionAge;
  final ValueListenable<NavigationFix>? navigationFix;
  final NavigationSettings navigationSettings;
  final ValueChanged<NavigationController>? onOpenDeveloperTools;
  final NavigationTuning? tuning;
  final BleScanController? scanner;
  final DistanceCalibrationProvider? calibration;
  final VoidCallback? onOpenSettings;
  final ValueListenable<BleAcquisitionStatus>? acquisitionStatus;
  final VoidCallback? onAlignMap;
  final ValueListenable<MapDisplaySettings>? mapDisplay;
  final ValueListenable<PositioningOptions>? positioningOptions;
  final ValueListenable<double?>? phoneHeading;

  @override
  State<MapHome> createState() => _MapHomeState();
}

class _MapHomeState extends State<MapHome> {
  late final _navigation = NavigationController(
    widget.site,
    settings: widget.navigationSettings,
  );
  final _positionClock = Stopwatch()..start();

  @override
  void initState() {
    super.initState();
    for (final source in _sources(widget)) {
      source.addListener(_updateGuidance);
    }
    _updateGuidance();
  }

  Iterable<Listenable> _sources(MapHome home) sync* {
    if (home.navigationFix case final source?) {
      yield source;
    } else {
      if (home.reliablePositionMeters case final position?) yield position;
      if (home.heldPositionAge case final age?) yield age;
    }
  }

  void _updateGuidance() {
    final fix = widget.navigationFix?.value;
    if (fix != null) {
      _navigation.update(fix);
    } else if (widget.reliablePositionMeters != null) {
      final now = _positionClock.elapsedMicroseconds * 1000;
      _navigation.update((
        metres: widget.reliablePositionMeters!.value,
        confidence: 1,
        uncertaintyMetres: 0,
        held: widget.heldPositionAge?.value != null,
        walking: false,
        reanchored: false,
        nowNanos: now,
        positionNanos: now,
        radioNanos: null,
      ));
    }
  }

  @override
  void didUpdateWidget(MapHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    final siteChanged = widget.site != oldWidget.site;
    if (siteChanged) _navigation.updateSite(widget.site);
    if (widget.navigationFix != oldWidget.navigationFix ||
        widget.reliablePositionMeters != oldWidget.reliablePositionMeters ||
        widget.heldPositionAge != oldWidget.heldPositionAge) {
      for (final source in _sources(oldWidget)) {
        source.removeListener(_updateGuidance);
      }
      for (final source in _sources(widget)) {
        source.addListener(_updateGuidance);
      }
      _updateGuidance();
    } else if (siteChanged) {
      _updateGuidance();
    }
  }

  @override
  void dispose() {
    for (final source in _sources(widget)) {
      source.removeListener(_updateGuidance);
    }
    _navigation.dispose();
    super.dispose();
  }

  Future<void> _searchRooms() async {
    final destination = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (context) => RoomSearch(
          destinations: _navigation.destinations,
          selectedId: _navigation.session.destination?.config.id,
        ),
      ),
    );
    if (mounted && destination != null) {
      setState(() => _navigation.select(destination));
    }
  }

  @override
  Widget build(BuildContext context) {
    final site = widget.site;
    final colors = Theme.of(context).colorScheme;
    final position =
        widget.reliablePositionMeters ??
        (widget.navigationFix == null ? null : _navigation.markerPosition);
    final heldAge =
        widget.reliablePositionMeters == null && widget.navigationFix != null
        ? _navigation.markerHeldAge
        : widget.heldPositionAge;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: colors.surfaceContainerLow,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (site == null)
            const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('WAY'),
                  SizedBox(height: 8),
                  Text('No building configured'),
                ],
              ),
            )
          else
            ListenableBuilder(
              listenable: Listenable.merge([
                widget.mapDisplay,
                widget.positioningOptions,
              ]),
              builder: (context, _) {
                final display = widget.mapDisplay?.value;
                final simple =
                    widget.positioningOptions?.value.simpleTwoBeaconTracking ??
                    false;
                return CorridorMap(
                  key: ObjectKey(site),
                  site: site,
                  destination: _navigation.session.destination?.config,
                  destinationAccess: _navigation.access,
                  route: _navigation.route,
                  reliablePositionMeters: position,
                  heldPositionAge: heldAge,
                  tuning: widget.tuning,
                  showPath: display?.corridorPath ?? (widget.tuning != null),
                  showBeaconLabels: display?.beaconLabels,
                  showBeaconCircles: display?.beaconCircles,
                  showBeacons: widget.tuning != null,
                  phoneHeading: display?.phoneDirection == true
                      ? widget.phoneHeading
                      : null,
                  headingOffset: display?.headingOffsetDegrees,
                  simpleTracking: simple,
                  animatePosition:
                      simple ||
                      (widget.positioningOptions?.value.usesStepPriority ??
                          false) ||
                      widget.positioningOptions?.value.filter !=
                          BleFilterMode.raw,
                );
              },
            ),
          if (widget.scanner case final scanner?)
            Positioned(
              top: MediaQuery.paddingOf(context).top + 68,
              left: 16,
              right: 16,
              child: _MapRadioAction(scanner),
            ),
          if (widget.calibration case final calibration?)
            Positioned(
              top: MediaQuery.paddingOf(context).top + 119,
              left: 16,
              right: 16,
              child: ListenableBuilder(
                listenable: calibration,
                builder: (context, child) =>
                    calibration.mode == DistanceCalibrationMode.inApp &&
                        !calibration.inAppComplete
                    ? Align(alignment: Alignment.centerLeft, child: child)
                    : const SizedBox.shrink(),
                child: FilledButton.tonal(
                  onPressed: widget.onOpenSettings,
                  child: const Text('Complete beacon calibration'),
                ),
              ),
            ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              minimum: const EdgeInsets.symmetric(horizontal: 16),
              child: Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Material(
                  color: colors.surface,
                  elevation: 2,
                  borderRadius: BorderRadius.circular(24),
                  clipBehavior: Clip.antiAlias,
                  child: Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: _searchRooms,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: SizedBox(
                              height: 48,
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.search,
                                    color: colors.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 12),
                                  const Flexible(
                                    child: Text(
                                      'Search rooms',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (widget.onOpenSettings case final open?)
                        IconButton(
                          tooltip: 'Settings',
                          onPressed: open,
                          icon: const Icon(Icons.settings_outlined),
                        ),
                      if (widget.onOpenDeveloperTools != null)
                        IconButton(
                          tooltip: 'Developer Tools',
                          onPressed: () =>
                              widget.onOpenDeveloperTools!(_navigation),
                          icon: const Icon(Icons.more_vert),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              top: false,
              minimum: const EdgeInsets.symmetric(horizontal: 16),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _NavigationStatus(
                  site: site,
                  navigation: _navigation,
                  reliablePositionMeters: position,
                  heldPositionAge: heldAge,
                  acquisitionStatus: widget.acquisitionStatus,
                  positioningOptions: widget.positioningOptions,
                  onAlignMap: widget.onAlignMap,
                  onClear: () => setState(_navigation.cancel),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MapRadioAction extends StatelessWidget {
  const _MapRadioAction(this.scanner);
  final BleScanController scanner;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scanner,
    builder: (context, _) {
      final (label, action) = switch (scanner.status) {
        BleScanStatus.permissionRequired => (
          'Enable indoor positioning',
          BleScanAction.requestPermissions,
        ),
        BleScanStatus.bluetoothOff => (
          'Turn on Bluetooth',
          BleScanAction.bluetoothSettings,
        ),
        BleScanStatus.locationOff => (
          'Enable Android location services',
          BleScanAction.locationSettings,
        ),
        BleScanStatus.failed => ('Retry beacon scan', BleScanAction.retry),
        _ => ('', null),
      };
      if (action == null) return const SizedBox.shrink();
      return Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.tonalIcon(
          icon: const Icon(Icons.bluetooth_searching),
          label: Text(label),
          onPressed: () async {
            try {
              await scanner.perform(action);
            } catch (_) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Could not open Android settings.'),
                  ),
                );
              }
            }
          },
        ),
      );
    },
  );
}

class _NavigationStatus extends StatelessWidget {
  const _NavigationStatus({
    required this.site,
    required this.navigation,
    required this.reliablePositionMeters,
    required this.heldPositionAge,
    required this.acquisitionStatus,
    required this.positioningOptions,
    required this.onAlignMap,
    required this.onClear,
  });

  final SiteConfig? site;
  final NavigationController navigation;
  final ValueListenable<double?>? reliablePositionMeters;
  final ValueListenable<Duration?>? heldPositionAge;
  final ValueListenable<BleAcquisitionStatus>? acquisitionStatus;
  final ValueListenable<PositioningOptions>? positioningOptions;
  final VoidCallback? onAlignMap;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        navigation.guidance,
        if (navigation.session.destination == null ||
            site?.hasCorridorAlignment == false) ...[
          reliablePositionMeters,
          heldPositionAge,
        ],
        acquisitionStatus,
        positioningOptions,
      ]),
      builder: (context, child) => _buildStatus(
        context,
        reliablePositionMeters?.value,
        heldPositionAge?.value,
      ),
    );
  }

  Widget _buildStatus(
    BuildContext context,
    double? distance,
    Duration? heldAge,
  ) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final corridor = site?.corridor;
    final aligned = site?.hasCorridorAlignment ?? false;
    final position = corridor == null
        ? null
        : validPositionMeters(corridor, distance);
    final selected = navigation.session.destination;
    final state = navigation.guidance.value;
    final alignmentPending = site != null && !aligned;
    final simple = positioningOptions?.value.simpleTwoBeaconTracking ?? false;
    final acquiring = acquisitionStatus?.value;
    final signalNotice = simple && acquiring != BleAcquisitionStatus.available
        ? acquiring?.label ??
              (heldAge == null ? null : 'Position signal reduced')
        : null;
    if (aligned &&
        position != null &&
        selected == null &&
        heldAge == null &&
        signalNotice == null) {
      return const SizedBox.shrink();
    }
    if (simple && aligned && position != null && selected == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Chip(
          avatar: const Icon(Icons.signal_cellular_off, size: 17),
          label: Text(signalNotice ?? 'Position signal reduced'),
        ),
      );
    }
    final String status;
    if (selected != null &&
        (selected.availability != DestinationAvailability.available ||
            state.state != NavigationState.waitingForPosition)) {
      status = _instruction(selected, state);
    } else if (alignmentPending) {
      status = 'Map alignment pending';
    } else if (simple) {
      status =
          position == null &&
              (acquiring == null ||
                  acquiring == BleAcquisitionStatus.waitingForReadings)
          ? 'Waiting for two usable beacons'
          : signalNotice ?? 'Position signal reduced';
    } else if (heldAge != null && position != null) {
      status = 'Last known position · ${heldAge.inSeconds}s ago';
    } else {
      status = acquiring == null || acquiring == BleAcquisitionStatus.available
          ? 'Current position unavailable'
          : acquiring.label;
    }

    return Material(
      color: colors.surface,
      elevation: 2,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Icon(
              selected == null ? Icons.location_disabled : Icons.place_outlined,
              color: selected == null
                  ? colors.onSurfaceVariant
                  : colors.primary,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (selected != null)
                    Text(
                      selected.config.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium,
                    ),
                  if (state.remainingDecimetres case final remaining?)
                    Text('${(remaining / 10).toStringAsFixed(1)} m remaining'),
                  Semantics(
                    liveRegion: selected != null,
                    child: Text(
                      status,
                      style: text.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (selected != null &&
                      signalNotice != null &&
                      signalNotice != status &&
                      !alignmentPending)
                    Text(signalNotice, style: text.bodySmall),
                  if (alignmentPending && selected != null)
                    const Text('Map alignment pending'),
                  if (alignmentPending && position != null)
                    _CorridorPosition(
                      metres: position,
                      length: corridor!.lengthMeters,
                      held: !simple && heldAge != null,
                    )
                  else if (alignmentPending &&
                      acquiring != null &&
                      acquiring != BleAcquisitionStatus.available)
                    Text(acquiring.label, style: text.bodySmall),
                ],
              ),
            ),
            if (alignmentPending && onAlignMap != null)
              IconButton(
                tooltip: 'Align map',
                onPressed: onAlignMap,
                icon: const Icon(Icons.ads_click),
              ),
            if (selected != null)
              IconButton(
                tooltip:
                    selected.availability == DestinationAvailability.available
                    ? 'Cancel navigation'
                    : 'Clear selection',
                onPressed: onClear,
                icon: const Icon(Icons.close),
              ),
          ],
        ),
      ),
    );
  }

  String _instruction(
    NavigationDestination destination,
    NavigationGuidance guidance,
  ) {
    if (destination.availability != DestinationAvailability.available) {
      return switch (destination.availability) {
        DestinationAvailability.alignmentPending =>
          'Align the corridor to start this route',
        DestinationAvailability.entranceUnverified =>
          'This room needs a verified entrance',
        DestinationAvailability.inaccessible =>
          'The configured entrance has no clear corridor access',
        DestinationAvailability.disabled => 'Destination is disabled',
        _ => 'Room guidance unavailable',
      };
    }
    final toward = switch (guidance.direction) {
      CorridorDirection.towardStart => 'the corridor start',
      CorridorDirection.towardEnd => 'the corridor end',
      CorridorDirection.none => null,
    };
    return switch (guidance.state) {
      NavigationState.waitingForPosition => 'Current position unavailable',
      NavigationState.positionUncertain => 'Position signal reduced',
      NavigationState.arrived =>
        destination.config.outlineSvg.isEmpty
            ? 'Destination reached'
            : 'Destination reached · corridor access',
      _ when guidance.movingAway && toward != null =>
        'Moving away · turn back toward $toward',
      NavigationState.approaching when guidance.side == EntranceSide.left =>
        'Entrance is on your left',
      NavigationState.approaching when guidance.side == EntranceSide.right =>
        'Entrance is on your right',
      NavigationState.approaching => 'Approaching your destination',
      NavigationState.navigating when toward != null =>
        'Continue toward $toward',
      _ => 'Room guidance unavailable',
    };
  }
}

/// A chainage indicator with no dependency on the floor plan's SVG transform.
class _CorridorPosition extends StatelessWidget {
  const _CorridorPosition({
    required this.metres,
    required this.length,
    required this.held,
  });

  final double metres, length;
  final bool held;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${held ? 'Last known corridor position' : 'Corridor position'} · ${metres.toStringAsFixed(1)} m from B1',
          style: theme.textTheme.bodySmall,
        ),
        SizedBox(
          height: 14,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(
                child: Divider(
                  thickness: 2,
                  color: theme.colorScheme.outlineVariant,
                ),
              ),
              Align(
                alignment: Alignment(metres / length * 2 - 1, 0),
                child: DecoratedBox(
                  key: const Key('corridor-position-marker'),
                  decoration: BoxDecoration(
                    color: held
                        ? MapViewportSettings.heldMarkerColor
                        : MapViewportSettings.userMarkerColor,
                    shape: BoxShape.circle,
                  ),
                  child: const SizedBox.square(dimension: 10),
                ),
              ),
            ],
          ),
        ),
        const Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [Text('B1'), Text('B2'), Text('B3')],
        ),
      ],
    );
  }
}
