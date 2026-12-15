import 'package:flutter/foundation.dart';

import '../config/site_config.dart';
import '../engine/navigation/destination_service.dart';
import '../engine/navigation/navigation_service.dart';
import '../engine/navigation/route_calculation_service.dart';

/// Publishes independently to painters, the compact guidance panel and tools.
final class NavigationController extends ChangeNotifier {
  NavigationController(
    SiteConfig? site, {
    this.settings = const NavigationSettings(),
  }) {
    _replaceSite(site);
    guidance = ValueNotifier(session.guidance);
  }

  final NavigationSettings settings;
  late DestinationService destinations;
  late NavigationService session;
  late final ValueNotifier<NavigationGuidance> guidance;
  final route = ValueNotifier<NavigationRoute?>(null);
  final access = ValueNotifier<DestinationAccess?>(null);
  final markerPosition = ValueNotifier<double?>(null);
  final markerHeldAge = ValueNotifier<Duration?>(null);

  void _replaceSite(SiteConfig? site) {
    destinations = DestinationService(site);
    session = NavigationService(site?.corridor, settings: settings);
  }

  void updateSite(SiteConfig? site) {
    final selection = session.destination?.config.id;
    final oldPath = session.path;
    final latest = session.fix;
    if (site?.corridor == session.path) {
      destinations = DestinationService(site);
    } else {
      _replaceSite(site);
      if (site != null &&
          oldPath != null &&
          site.corridor.id == oldPath.id &&
          site.corridor.lengthMeters == oldPath.lengthMeters &&
          site.corridor.pointAt(0) == oldPath.pointAt(0) &&
          site.corridor.pointAt(site.corridor.lengthMeters) ==
              oldPath.pointAt(oldPath.lengthMeters)) {
        session.update(latest);
      }
    }
    if (selection != null) {
      if (destinations.byId(selection) case final destination?) {
        session.select(destination);
      } else {
        session.cancel();
      }
    }
    _publish();
  }

  void update(NavigationFix fix) {
    session.update(fix);
    _publish();
  }

  void select(String id) {
    if (destinations.byId(id) case final destination?) {
      session.select(destination);
      _publish();
    }
  }

  void cancel() {
    session.cancel();
    _publish();
  }

  void _publish() {
    final time = session.lastReliableNanos;
    markerHeldAge.value = !session.positionReliable && time != null
        ? Duration(
            seconds: ((session.fix.nowNanos - time) ~/ 1000000000).clamp(
              0,
              1 << 62,
            ),
          )
        : null;
    markerPosition.value = session.lastReliableMetres;
    route.value = session.route;
    access.value = session.access;
    guidance.value = session.guidance;
    notifyListeners();
  }

  @override
  void dispose() {
    route.dispose();
    access.dispose();
    guidance.dispose();
    markerPosition.dispose();
    markerHeldAge.dispose();
    super.dispose();
  }
}
