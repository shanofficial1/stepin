import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';

import '../config/site_config.dart';
import 'ble_scan_controller.dart';

typedef FingerprintMatch = ({double metres, double score, int anchors});

/// The shared fingerprint preview. Its result is never submitted to fusion.
final class FingerprintReference {
  FingerprintReference._(this.matchedAnchors, this._points);

  final int matchedAnchors;
  final List<(double, Map<String, (double, double)>)> _points;
  int get pointCount => _points.length;

  static Future<FingerprintReference> load(SiteConfig site) async {
    final data = jsonDecode(
      await rootBundle.loadString('assets/config/fingerprint_session_002.json'),
    ) as Map;
    final references = data['beacons'] as Map;
    final matching = {
      for (final beacon in site.beacons)
        if (beacon.enabled &&
            beacon.macAddress != null &&
            beacon.macAddress!.toUpperCase() == references[beacon.id])
          beacon.id,
    };
    final points = <(double, Map<String, (double, double)>)>[];
    if (data['lengthMetres'] == site.corridor.lengthMeters &&
        matching.length >= 2) {
      for (final row in data['points'] as List) {
        final metres = (row[0] as num).toDouble();
        if (!metres.isFinite ||
            metres < 0 ||
            metres > site.corridor.lengthMeters) {
          continue;
        }
        final profile = {
          for (final entry in (row[1] as Map).entries)
            if (matching.contains(entry.key))
              entry.key as String: (
                (entry.value[0] as num).toDouble(),
                (entry.value[1] as num).toDouble(),
              ),
        };
        if (profile.length >= 2) points.add((metres, profile));
      }
    }
    return FingerprintReference._(matching.length, points);
  }

  FingerprintMatch? match(BleScanController scanner) {
    final now = scanner.nowMicros;
    final live = {
      for (final id in scanner.beaconIds)
        if (scanner.filteredReadingFor(id, now) case final r?
            when now - r.timestampMicros < 2200000)
          id: r.rssiDbm,
    };
    FingerprintMatch? best;
    for (final (metres, anchors) in _points) {
      var cost = 0.0, used = 0;
      for (final entry in live.entries) {
        if (anchors[entry.key] case final point?) {
          final residual = (entry.value - point.$1) / math.max(2, point.$2);
          cost += residual * residual;
          used++;
        }
      }
      if (used < 2) continue;
      final score = cost / used;
      if (score <= 9 && (best == null || score < best.score)) {
        best = (metres: metres, score: score, anchors: used);
      }
    }
    return best;
  }
}
