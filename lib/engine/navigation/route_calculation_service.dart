import '../../domain/path_segment.dart';
import 'destination_service.dart';

enum CorridorDirection { towardStart, towardEnd, none }

final class NavigationRoute {
  const NavigationRoute({
    required this.originMetres,
    required this.points,
    required this.longitudinalMetres,
    required this.transverseMetres,
    required this.direction,
  });

  final double originMetres;
  final List<SitePoint> points;
  final double longitudinalMetres, transverseMetres;
  final CorridorDirection direction;
  double get remainingMetres => longitudinalMetres + transverseMetres;
}

abstract interface class RouteCalculationService {
  NavigationRoute? calculate(
    PathSegment path,
    double positionMetres,
    DestinationAccess access,
  );
}

/// Routes only on the surveyed segment and an explicitly verified connector.
final class CorridorRouteCalculationService implements RouteCalculationService {
  const CorridorRouteCalculationService();

  @override
  NavigationRoute? calculate(
    PathSegment path,
    double positionMetres,
    DestinationAccess access,
  ) {
    if (!validPathDistance(path, positionMetres) ||
        !validPathDistance(path, access.metres) ||
        !access.transverseMetres.isFinite ||
        access.point != path.pointAt(access.metres)) {
      return null;
    }
    final delta = access.metres - positionMetres;
    return NavigationRoute(
      originMetres: positionMetres,
      points: List.unmodifiable([
        path.pointAt(positionMetres),
        access.point,
        if (access.transverseEnd case final end?
            when access.transverseMetres > 0)
          end,
      ]),
      longitudinalMetres: delta.abs(),
      transverseMetres: access.transverseMetres,
      direction: directionOf(delta),
    );
  }
}

CorridorDirection directionOf(double signedMetres) => switch (signedMetres) {
  < 0 => CorridorDirection.towardStart,
  > 0 => CorridorDirection.towardEnd,
  _ => CorridorDirection.none,
};
