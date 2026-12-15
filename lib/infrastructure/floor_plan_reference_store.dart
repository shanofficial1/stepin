import 'dart:convert';

import 'package:flutter/services.dart';

import '../config/site_config.dart';
import '../config/site_config_parser.dart';

final class FloorPlanReferenceStore {
  const FloorPlanReferenceStore();

  static const _channel = MethodChannel('com.way.indoornav.way/map_references');

  Future<SiteConfig?> restore(SiteConfig? site) async {
    if (site == null || site.floorPlan == null) return site;
    try {
      final text = await _channel.invokeMethod<String>('read');
      if (text == null) return site;
      final stored = jsonDecode(text);
      if (stored
          case {
            'siteId': final String id,
            'siteVersion': final String version,
            'alignment': final Object alignment,
          }
          when id == site.siteId && version == site.siteVersion) {
        final restored = applyFloorPlanReferences(
          site,
          readFloorPlanReferences(site, alignment),
        );
        // The inspector saves the entire local draft, including partial or
        // cleared endpoints. Keep a usable deployment alignment in that case.
        if (restored.hasCorridorAlignment || !site.hasCorridorAlignment) {
          return restored;
        }
      }
    } on FormatException {
      return site;
    } on PlatformException {
      return site;
    } on MissingPluginException {
      return site;
    }
    return site;
  }

  Future<void> save(SiteConfig site) => _channel.invokeMethod<void>(
    'write',
    jsonEncode({
      'siteId': site.siteId,
      'siteVersion': site.siteVersion,
      'alignment': encodeFloorPlanReferences(site.references),
    }),
  );
}
