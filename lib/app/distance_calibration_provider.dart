import 'package:flutter/foundation.dart';

import '../config/distance_calibration.dart';
import '../config/site_config.dart';
import '../infrastructure/distance_calibration_store.dart';

/// Owns the selected profile and supplies one consistent set of beacon models.
final class DistanceCalibrationProvider extends ChangeNotifier {
  DistanceCalibrationProvider._(
    this.site,
    this._store,
    this._selection,
    this._inApp,
    this._manual,
  );

  final SiteConfig site;
  final DistanceCalibrationStore _store;
  DistanceCalibrationSelection _selection;
  Map<String, LogDistanceCalibration> _inApp;
  Map<String, LogDistanceCalibration> _manual;
  Future<void> _lastWrite = Future.value();
  bool _disposed = false;
  int _revision = 0;

  static Future<DistanceCalibrationProvider> load(
    SiteConfig site,
    DistanceCalibrationStore store,
  ) async {
    final selection = store.loadSelection();
    final fits = store.loadFits(site.siteId);
    final manual = store.loadManualFits(site.siteId);
    return DistanceCalibrationProvider._(
      site,
      store,
      await selection,
      await fits,
      await manual,
    );
  }

  DistanceCalibrationMode get mode => _selection.mode;
  bool get fingerprintPreview => _selection.fingerprintPreview;
  int get revision => _revision;

  LogDistanceCalibration? fitFor(BeaconConfig beacon) => switch (mode) {
    DistanceCalibrationMode.inApp => inAppFitFor(beacon),
    DistanceCalibrationMode.manual => manualFitFor(beacon),
    _ => fixedDistanceCalibration(mode, beacon.macAddress),
  };

  String _manualKey(BeaconConfig beacon) =>
      beacon.macAddress?.toUpperCase() ?? 'id:${beacon.id}';

  LogDistanceCalibration? manualFitFor(BeaconConfig beacon) =>
      _manual[_manualKey(beacon)];

  Future<void> saveManualFit(
    BeaconConfig beacon, {
    required double referenceRssiDbm,
    required double pathLossExponent,
    double? rSquared,
    double? rmseDb,
  }) => _save(() async {
    final fit = manualDistanceCalibration(
      referenceRssiDbm: referenceRssiDbm,
      pathLossExponent: pathLossExponent,
      rSquared: rSquared,
      rmseDb: rmseDb,
    );
    await _updateManualFit(beacon, fit);
  });

  Future<void> resetManualFit(BeaconConfig beacon) =>
      _save(() => _updateManualFit(beacon, null));

  Future<void> _updateManualFit(
    BeaconConfig beacon,
    LogDistanceCalibration? fit,
  ) async {
    if (!site.beacons.contains(beacon)) {
      throw const FormatException('Select a configured beacon.');
    }
    final key = _manualKey(beacon);
    if (fit == null && !_manual.containsKey(key)) return;
    final next = {..._manual};
    if (fit == null) {
      next.remove(key);
    } else {
      next[key] = fit;
    }
    await _store.saveManualFits(site.siteId, next);
    _manual = next;
    if (mode == DistanceCalibrationMode.manual && beacon.enabled) {
      _calibrationChanged();
    } else if (!_disposed) {
      notifyListeners();
    }
  }

  LogDistanceCalibration? inAppFitFor(BeaconConfig beacon) =>
      _inApp[beacon.macAddress?.toUpperCase()];

  bool get inAppComplete {
    final enabled = site.beacons.where((beacon) => beacon.enabled);
    return enabled.isNotEmpty &&
        enabled.every((beacon) => inAppFitFor(beacon) != null);
  }

  SiteConfig apply(SiteConfig geometry) => geometry.withBeaconCalibrations({
    if (mode != DistanceCalibrationMode.inApp || inAppComplete)
      for (final beacon in geometry.beacons) beacon.id: ?fitFor(beacon),
  });

  Future<void> select(DistanceCalibrationMode mode) => _save(() async {
    if (mode == _selection.mode) return;
    final next = (mode: mode, fingerprintPreview: fingerprintPreview);
    await _store.saveSelection(next);
    _selection = next;
    _calibrationChanged();
  });

  Future<void> setFingerprintPreview(bool enabled) => _save(() async {
    if (enabled == fingerprintPreview) return;
    final next = (mode: mode, fingerprintPreview: enabled);
    await _store.saveSelection(next);
    _selection = next;
    if (!_disposed) notifyListeners();
  });

  Future<void> saveFit(
    BeaconConfig beacon,
    Map<double, List<int>> samples,
  ) async {
    final mac = beacon.macAddress?.toUpperCase();
    if (mac == null || !beacon.enabled || !site.beacons.contains(beacon)) {
      throw const FormatException(
        'Select a configured beacon with a MAC address.',
      );
    }
    final fit = fitDistanceCalibration(samples);
    await _save(() async {
      final next = {..._inApp, mac: fit};
      await _store.saveFits(site.siteId, next);
      _inApp = next;
      if (mode == DistanceCalibrationMode.inApp && inAppComplete) {
        _calibrationChanged();
      } else if (!_disposed) {
        notifyListeners();
      }
    });
  }

  Future<void> _save(Future<void> Function() operation) {
    final next = _lastWrite.then((_) async {
      if (!_disposed) await operation();
    });
    _lastWrite = next.catchError((Object _) {});
    return next;
  }

  void _calibrationChanged() {
    _revision++;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
