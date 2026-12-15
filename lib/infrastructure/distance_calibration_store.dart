import 'dart:convert';

import 'package:flutter/services.dart';

import '../config/distance_calibration.dart';
import '../config/site_config.dart';

typedef DistanceCalibrationSelection = ({
  DistanceCalibrationMode mode,
  bool fingerprintPreview,
});

final class DistanceCalibrationStore {
  const DistanceCalibrationStore();

  static const _channel = MethodChannel('com.way.indoornav.way/map_references');

  Future<DistanceCalibrationSelection> loadSelection() async {
    final json = await _read('readCalibrationSelection');
    const defaults = (
      mode: DistanceCalibrationMode.original,
      fingerprintPreview: true,
    );
    if (json case {'version': 1, 'mode': final String name}) {
      return (
        mode:
            DistanceCalibrationMode.values
                .where((mode) => mode.name == name)
                .firstOrNull ??
            defaults.mode,
        fingerprintPreview: json['fingerprintPreview'] is bool
            ? json['fingerprintPreview'] as bool
            : defaults.fingerprintPreview,
      );
    }
    return defaults;
  }

  Future<void> saveSelection(DistanceCalibrationSelection selection) =>
      _write('writeCalibrationSelection', {
        'version': 1,
        'mode': selection.mode.name,
        'fingerprintPreview': selection.fingerprintPreview,
      });

  Future<Map<String, LogDistanceCalibration>> loadFits(String siteId) async {
    if (await _read('readInAppCalibration')
        case {
          'version': 1,
          'siteId': final String savedSite,
          'byMac': final Map entries,
        }
        when savedSite == siteId) {
      return {
        for (final entry in entries.entries)
          if (entry.key case final String mac)
            mac: ?decodeInAppCalibration(entry.value),
      };
    }
    return {};
  }

  Future<void> saveFits(
    String siteId,
    Map<String, LogDistanceCalibration> fits,
  ) => _write('writeInAppCalibration', {
    'version': 1,
    'siteId': siteId,
    'byMac': {
      for (final entry in fits.entries)
        entry.key: encodeInAppCalibration(entry.value),
    },
  });

  Future<Map<String, LogDistanceCalibration>> loadManualFits(
    String siteId,
  ) async {
    if (await _read('readManualCalibration')
        case {
          'version': 1,
          'siteId': final String savedSite,
          'byBeacon': final Map entries,
        }
        when savedSite == siteId) {
      return {
        for (final entry in entries.entries)
          if (entry.key case final String key)
            key: ?decodeManualCalibration(entry.value),
      };
    }
    return {};
  }

  Future<void> saveManualFits(
    String siteId,
    Map<String, LogDistanceCalibration> fits,
  ) => _write('writeManualCalibration', {
    'version': 1,
    'siteId': siteId,
    'byBeacon': {
      for (final entry in fits.entries)
        entry.key: {
          'referenceRssiDbm': entry.value.referenceRssiDbm,
          'pathLossExponent': entry.value.pathLossExponent,
          'rSquared': entry.value.rSquared,
          'rmseDb': entry.value.fitRmseDb,
        },
    },
  });

  Future<Object?> _read(String method) async {
    try {
      final data = await _channel.invokeMethod<String>(method);
      return data == null ? null : jsonDecode(data);
    } on FormatException {
      return null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> _write(String method, Map<String, Object> data) =>
      _channel.invokeMethod<void>(method, jsonEncode(data));
}
