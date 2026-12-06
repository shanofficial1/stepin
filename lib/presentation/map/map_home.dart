import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../config/site_config.dart';
import 'corridor_camera.dart';
import 'corridor_map.dart';
import 'room_search.dart';

class MapHome extends StatefulWidget {
  const MapHome({
    required this.site,
    this.reliablePositionMeters,
    this.heldPositionAge,
    this.onOpenDeveloperTools,
    super.key,
  });

  final SiteConfig? site;
  final ValueListenable<double?>? reliablePositionMeters;
  final ValueListenable<Duration?>? heldPositionAge;
  final VoidCallback? onOpenDeveloperTools;

  @override
  State<MapHome> createState() => _MapHomeState();
}

class _MapHomeState extends State<MapHome> {
  DestinationConfig? _destination;

  @override
  void didUpdateWidget(MapHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_destination case final selected? when widget.site != oldWidget.site) {
      _destination = widget.site?.destinations
          .where((room) => room.id == selected.id)
          .firstOrNull;
    }
  }

  Future<void> _searchRooms() async {
    final destination = await Navigator.of(context).push<DestinationConfig>(
      MaterialPageRoute(
        builder: (context) => RoomSearch(
          destinations: widget.site?.destinations ?? const [],
          selected: _destination,
        ),
      ),
    );
    if (mounted && destination != null) {
      setState(() => _destination = destination);
    }
  }

  @override
  Widget build(BuildContext context) {
    final site = widget.site;
    final colors = Theme.of(context).colorScheme;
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
              destination: _destination,
              reliablePositionMeters: widget.reliablePositionMeters,
              heldPositionAge: widget.heldPositionAge,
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
                          onPressed: widget.onOpenDeveloperTools,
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
                  destination: _destination,
                  reliablePositionMeters: widget.reliablePositionMeters,
                  heldPositionAge: widget.heldPositionAge,
                  onClear: () => setState(() => _destination = null),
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
    required this.destination,
    required this.reliablePositionMeters,
    required this.heldPositionAge,
    required this.onClear,
  });

  final SiteConfig? site;
  final DestinationConfig? destination;
  final ValueListenable<double?>? reliablePositionMeters;
  final ValueListenable<Duration?>? heldPositionAge;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final position = reliablePositionMeters;
    if (position == null) return _buildStatus(context, null, null);
    return ListenableBuilder(
      listenable: Listenable.merge([position, heldPositionAge]),
      builder: (context, child) =>
          _buildStatus(context, position.value, heldPositionAge?.value),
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
    final selected = destination;
    final target = selected?.distanceMeters;
    if (position != null && selected == null && heldAge == null) {
      return const SizedBox.shrink();
    }
    final status = switch ((aligned, position, heldAge, target)) {
      (false, _, _, _) when site != null =>
        selected == null
            ? 'Map alignment pending'
            : 'Room guidance unavailable',
      (_, _, _, null) when selected != null => 'Room guidance unavailable',
      (_, null, _, _) => 'Current position unavailable',
      (_, _, final Duration age, _) =>
        'Last known position · ${age.inSeconds}s ago',
      (_, final double live, _, final double target) =>
        '${(target - live).abs().toStringAsFixed(1)} m remaining',
      _ => 'Current position unavailable',
    };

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
                      selected.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium,
                    ),
                  Text(
                    status,
                    style: text.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (selected != null)
              IconButton(
                tooltip: 'Clear selection',
                onPressed: onClear,
                icon: const Icon(Icons.close),
              ),
          ],
        ),
      ),
    );
  }
}
