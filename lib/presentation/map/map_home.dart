import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide NavigationDestination;

import '../../app/navigation_controller.dart';
import '../../config/site_config.dart';
import '../../engine/navigation/destination_service.dart';
import '../../engine/navigation/navigation_service.dart';
import '../../engine/navigation/route_calculation_service.dart';
import 'corridor_camera.dart';
import 'corridor_map.dart';
import 'room_search.dart';

class MapHome extends StatefulWidget {
  const MapHome({
    required this.site,
    this.reliablePositionMeters,
    this.heldPositionAge,
    this.navigationFix,
    this.navigationSettings = const NavigationSettings(),
    this.onOpenDeveloperTools,
    super.key,
  });

  final SiteConfig? site;
  final ValueListenable<double?>? reliablePositionMeters;
  final ValueListenable<Duration?>? heldPositionAge;
  final ValueListenable<NavigationFix>? navigationFix;
  final NavigationSettings navigationSettings;
  final ValueChanged<NavigationController>? onOpenDeveloperTools;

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
    if (widget.site != oldWidget.site) _navigation.updateSite(widget.site);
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
    final navigating =
        widget.navigationFix != null &&
        _navigation.session.destination?.availability ==
            DestinationAvailability.available;
    final position = navigating
        ? _navigation.markerPosition
        : widget.reliablePositionMeters;
    final heldAge = navigating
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
            CorridorMap(
              key: ObjectKey(site),
              site: site,
              destination: _navigation.session.destination?.config,
              destinationAccess: _navigation.access,
              route: _navigation.route,
              reliablePositionMeters: position,
              heldPositionAge: heldAge,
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

class _NavigationStatus extends StatelessWidget {
  const _NavigationStatus({
    required this.site,
    required this.navigation,
    required this.reliablePositionMeters,
    required this.heldPositionAge,
    required this.onClear,
  });

  final SiteConfig? site;
  final NavigationController navigation;
  final ValueListenable<double?>? reliablePositionMeters;
  final ValueListenable<Duration?>? heldPositionAge;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        navigation.guidance,
        if (navigation.session.destination == null) reliablePositionMeters,
        if (navigation.session.destination == null) heldPositionAge,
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
    final position = corridor == null || !aligned
        ? null
        : validPositionMeters(corridor, distance);
    final selected = navigation.session.destination;
    final state = navigation.guidance.value;
    if (position != null && selected == null && heldAge == null) {
      return const SizedBox.shrink();
    }
    final String status;
    if (selected != null) {
      status = _instruction(selected, state);
    } else if (!aligned && site != null) {
      status = 'Map alignment pending';
    } else if (heldAge != null && position != null) {
      status = 'Last known position · ${heldAge.inSeconds}s ago';
    } else {
      status = 'Current position unavailable';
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
                ],
              ),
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
      return 'Room guidance unavailable';
    }
    final toward = switch (guidance.direction) {
      CorridorDirection.towardStart => 'the corridor start',
      CorridorDirection.towardEnd => 'the corridor end',
      CorridorDirection.none => null,
    };
    return switch (guidance.state) {
      NavigationState.waitingForPosition => 'Current position unavailable',
      NavigationState.positionUncertain =>
        'Position uncertain · guidance paused',
      NavigationState.arrived =>
        destination.config.outlineSvg.isEmpty
            ? 'You have arrived'
            : 'Arrived at the corridor access point',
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
