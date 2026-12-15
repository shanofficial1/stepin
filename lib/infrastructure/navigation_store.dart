import 'dart:convert';

import 'package:flutter/services.dart';

import '../config/navigation_tuning.dart';
import '../config/map_display_settings.dart';
import '../config/positioning_options.dart';
import '../config/site_config.dart';
import '../engine/pdr/beacon_direction.dart';

final class PositionSnapshot {
  const PositionSnapshot({
    required this.metres,
    required this.timestamp,
    required this.confidence,
    required this.direction,
    this.calibrationMode,
    this.beacons = const {},
  });

  final double metres, confidence;
  final DateTime timestamp;
  final CorridorDirection direction;
  final String? calibrationMode;
  final Map<String, Object?> beacons;

  Map<String, Object?> toJson(SiteConfig site) => {
    'version': 1,
    'siteId': site.siteId,
    'siteVersion': site.siteVersion,
    'pathId': site.corridor.id,
    'pathLengthMetres': site.corridor.lengthMeters,
    'utc': timestamp.toUtc().toIso8601String(),
    'metres': metres,
    'confidence': confidence,
    'direction': direction.name,
    if (calibrationMode != null) 'calibrationMode': calibrationMode,
    'beacons': beacons,
  };

  static PositionSnapshot? decode(Object? data, SiteConfig site) {
    if (data
        case {
          'version': 1,
          'siteId': final String id,
          'siteVersion': final String siteVersion,
          'pathId': final String path,
          'pathLengthMetres': final num length,
          'utc': final String stamp,
          'metres': final num metres,
          'confidence': final num confidence,
          'direction': final String direction,
          'beacons': final Map<String, Object?> beacons,
        }
        when id == site.siteId &&
            siteVersion == site.siteVersion &&
            path == site.corridor.id &&
            length == site.corridor.lengthMeters &&
            metres.isFinite &&
            metres >= 0 &&
            metres <= length &&
            confidence.isFinite &&
            confidence >= 0 &&
            confidence <= 1) {
      final timestamp = DateTime.tryParse(stamp);
      final matching = CorridorDirection.values
          .where((value) => value.name == direction)
          .firstOrNull;
      if (timestamp == null || matching == null) return null;
      return PositionSnapshot(
        metres: metres.toDouble(),
        timestamp: timestamp,
        confidence: confidence.toDouble(),
        direction: matching,
        calibrationMode: data['calibrationMode'] is String
            ? data['calibrationMode'] as String
            : null,
        beacons: beacons,
      );
    }
    return null;
  }
}

final class NavigationStore {
  const NavigationStore();

  static const _channel = MethodChannel('com.way.indoornav.way/map_references');

  Future<PositioningOptions> loadPositioningOptions() async {
    try {
      return PositioningOptions.fromJson(await _read('readPositioningOptions'));
    } on FormatException {
      return const PositioningOptions();
    }
  }

  Future<void> savePositioningOptions(PositioningOptions settings) =>
      _channel.invokeMethod<void>(
        'writePositioningOptions',
        jsonEncode(settings.toJson()),
      );

  Future<MapDisplaySettings> loadMapDisplay() async {
    try {
      return MapDisplaySettings.fromJson(await _read('readMapDisplay'));
    } on FormatException {
      return const MapDisplaySettings();
    }
  }

  Future<void> saveMapDisplay(MapDisplaySettings settings) => _channel
      .invokeMethod<void>('writeMapDisplay', jsonEncode(settings.toJson()));

  Future<NavigationTuning> loadSettings() async {
    try {
      return NavigationTuning.fromJson(await _read('readSettings'));
    } on FormatException {
      return const NavigationTuning();
    }
  }

  Future<PositionSnapshot?> loadPosition(SiteConfig site) async {
    try {
      return PositionSnapshot.decode(await _read('readPosition'), site);
    } on FormatException {
      return null;
    }
  }

  Future<Object?> _read(String operation) async {
    try {
      final text = await _channel.invokeMethod<String>(operation);
      return text == null ? null : jsonDecode(text);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> saveSettings(NavigationTuning settings) => _channel
      .invokeMethod<void>('writeSettings', jsonEncode(settings.toJson()));

  Future<void> savePosition(SiteConfig site, PositionSnapshot snapshot) =>
      _channel.invokeMethod<void>(
        'writePosition',
        jsonEncode(snapshot.toJson(site)),
      );
}
