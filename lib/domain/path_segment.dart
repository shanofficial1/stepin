import 'dart:math' as math;

typedef SitePoint = ({double x, double y});

abstract interface class PathSegment {
  String get id;
  double get lengthMeters;

  SitePoint pointAt(double distanceMeters);
}

bool validPathDistance(PathSegment path, double metres) =>
    metres.isFinite && metres >= 0 && metres <= path.lengthMeters;

final class StraightCorridor implements PathSegment {
  factory StraightCorridor({
    required String id,
    required SitePoint start,
    required SitePoint end,
  }) {
    final dx = (end.x - start.x).abs();
    final dy = (end.y - start.y).abs();
    final scale = math.max(dx, dy);
    final ratio = math.min(dx, dy) / scale;
    final length = scale * math.sqrt(1 + ratio * ratio);
    if (!length.isFinite || length <= 0) {
      throw ArgumentError('Corridor length must be finite and positive.');
    }
    return StraightCorridor._(id, start, end, length);
  }

  const StraightCorridor._(this.id, this.start, this.end, this.lengthMeters);

  @override
  final String id;
  final SitePoint start;
  final SitePoint end;
  @override
  final double lengthMeters;

  @override
  SitePoint pointAt(double distanceMeters) {
    if (!distanceMeters.isFinite ||
        distanceMeters < 0 ||
        distanceMeters > lengthMeters) {
      throw RangeError.value(
        distanceMeters,
        'distanceMeters',
        'Expected a finite distance between 0 and $lengthMeters metres',
      );
    }
    if (distanceMeters == lengthMeters) return end;

    final fraction = distanceMeters / lengthMeters;
    return (
      x: start.x + fraction * (end.x - start.x),
      y: start.y + fraction * (end.y - start.y),
    );
  }
}
