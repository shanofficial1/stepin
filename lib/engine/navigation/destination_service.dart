import 'dart:math' as math;

import '../../config/site_config.dart';
import '../../domain/path_segment.dart';

enum DestinationAvailability {
  available,
  alignmentPending,
  entranceUnverified,
  inaccessible,
  disabled,
}

final class DestinationAccess {
  DestinationAccess({
    required this.metres,
    required this.point,
    this.doorId,
    this.entranceSvg,
    this.transverseEnd,
    this.side = 0,
  }) : transverseMetres = transverseEnd == null
           ? 0
           : math.sqrt(
               math.pow(transverseEnd.x - point.x, 2) +
                   math.pow(transverseEnd.y - point.y, 2),
             );

  final double metres;
  final SitePoint point;
  final String? doorId;
  final MapPixel? entranceSvg;
  final SitePoint? transverseEnd;
  final double transverseMetres;

  /// Positive is left when walking toward the corridor end.
  final int side;
}

final class NavigationDestination {
  const NavigationDestination(this.config, this.availability, this.accesses);

  final DestinationConfig config;
  final DestinationAvailability availability;
  final List<DestinationAccess> accesses;

  DestinationAccess? nearestAccess(double originMetres) {
    DestinationAccess? result;
    var best = double.infinity;
    for (final access in accesses) {
      final metres =
          (originMetres - access.metres).abs() + access.transverseMetres;
      if (metres < best) {
        result = access;
        best = metres;
      }
    }
    return result;
  }
}

/// Builds the searchable catalogue once per deployed map revision.
final class DestinationService {
  DestinationService(SiteConfig? site)
    : all = List.unmodifiable([
        if (site != null)
          for (final config in site.destinations) _destination(site, config),
      ]);

  final List<NavigationDestination> all;
  late final _byId = {for (final entry in all) entry.config.id: entry};
  late final _searchable = [
    for (final entry in all)
      (
        entry: entry,
        names: [
          entry.config.name.toLowerCase(),
          ...entry.config.aliases.map((alias) => alias.toLowerCase()),
        ],
      ),
  ];

  NavigationDestination? byId(String id) => _byId[id];

  Iterable<NavigationDestination> search(String query) {
    final term = query.trim().toLowerCase();
    if (term.isEmpty) return all;
    return _searchable
        .where((item) => item.names.any((name) => name.contains(term)))
        .map((item) => item.entry);
  }

  static NavigationDestination _destination(
    SiteConfig site,
    DestinationConfig config,
  ) {
    if (!config.enabled) {
      return NavigationDestination(
        config,
        DestinationAvailability.disabled,
        const [],
      );
    }
    if (!site.hasCorridorAlignment) {
      return NavigationDestination(
        config,
        DestinationAvailability.alignmentPending,
        const [],
      );
    }
    final corridor = site.corridor;
    final accesses = <DestinationAccess>[];
    for (final entrance in config.entrances) {
      final metres = entrance.accessMetres;
      if (metres == null || !validPathDistance(corridor, metres)) continue;
      final point = corridor.pointAt(metres);
      final svg = entrance.reference.svg;
      final box = site.floorPlan?.viewBox;
      final door = site.map.siteAt((
        x: svg.x - (box?.x ?? 0),
        y: svg.y - (box?.y ?? 0),
      ));
      final dx = (corridor.end.x - corridor.start.x) / corridor.lengthMeters;
      final dy = (corridor.end.y - corridor.start.y) / corridor.lengthMeters;
      final signedOffset = dx * (door.y - point.y) - dy * (door.x - point.x);
      accesses.add(
        DestinationAccess(
          metres: metres,
          point: point,
          doorId: entrance.reference.doorId,
          entranceSvg: entrance.reference.accessOnly ? null : svg,
          transverseEnd: entrance.transverseEnd,
          side: entrance.reference.accessOnly || signedOffset.abs() < 0.05
              ? 0
              : signedOffset.sign.toInt(),
        ),
      );
    }
    if (config.distanceMeters case final double metres
        when config.entrances.isEmpty && validPathDistance(corridor, metres)) {
      accesses.add(
        DestinationAccess(
          metres: metres,
          point: corridor.pointAt(metres),
          entranceSvg: config.entranceSvg,
        ),
      );
    }
    return NavigationDestination(config, switch ((
      accesses.isEmpty,
      config.entrances.isEmpty,
    )) {
      (false, _) => DestinationAvailability.available,
      (true, true) => DestinationAvailability.entranceUnverified,
      (true, false) => DestinationAvailability.inaccessible,
    }, List.unmodifiable(accesses));
  }
}
