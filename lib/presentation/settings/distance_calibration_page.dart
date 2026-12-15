import 'package:flutter/material.dart';

import '../../app/ble_scan_controller.dart';
import '../../app/distance_calibration_provider.dart';
import '../../config/distance_calibration.dart';
import '../../config/map_display_settings.dart';
import '../../config/positioning_options.dart';
import '../../config/site_config.dart';
import 'in_app_calibration_page.dart';
import 'manual_calibration_page.dart';
import 'map_display_page.dart';
import 'positioning_settings_page.dart';

class CalibrationSettingsPage extends StatelessWidget {
  const CalibrationSettingsPage({
    this.provider,
    required this.scanner,
    required this.mapDisplay,
    required this.saveMapDisplay,
    this.positioning,
    this.savePositioning,
    super.key,
  });

  final DistanceCalibrationProvider? provider;
  final BleScanController scanner;
  final ValueNotifier<MapDisplaySettings> mapDisplay;
  final Future<void> Function(MapDisplaySettings) saveMapDisplay;
  final ValueNotifier<PositioningOptions>? positioning;
  final Future<void> Function(PositioningOptions)? savePositioning;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Settings')),
    body: SafeArea(
      child: ListView(
        children: [
          if ((positioning, savePositioning) case (final options?, final save?))
            ListTile(
              leading: const Icon(Icons.my_location),
              title: const Text('Positioning'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) =>
                      PositioningSettingsPage(options: options, save: save),
                ),
              ),
            ),
          if (provider case final calibration?)
            ListTile(
              leading: const Icon(Icons.straighten),
              title: const Text('Distance Calibration'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => DistanceCalibrationPage(
                    provider: calibration,
                    scanner: scanner,
                  ),
                ),
              ),
            ),
          ListTile(
            leading: const Icon(Icons.layers_outlined),
            title: const Text('Map Display'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    MapDisplayPage(settings: mapDisplay, save: saveMapDisplay),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class DistanceCalibrationPage extends StatefulWidget {
  const DistanceCalibrationPage({
    required this.provider,
    required this.scanner,
    super.key,
  });

  final DistanceCalibrationProvider provider;
  final BleScanController scanner;

  @override
  State<DistanceCalibrationPage> createState() =>
      _DistanceCalibrationPageState();
}

class _DistanceCalibrationPageState extends State<DistanceCalibrationPage> {
  bool _saving = false;

  Future<void> _save(Future<void> Function() operation) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await operation();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save the calibration setting.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = widget.provider;
    return Scaffold(
      appBar: AppBar(title: const Text('Distance Calibration')),
      body: ListenableBuilder(
        listenable: provider,
        builder: (context, _) {
          final waiting =
              provider.mode == DistanceCalibrationMode.inApp &&
              !provider.inAppComplete;
          return ListView(
            padding: const EdgeInsets.only(bottom: 16),
            children: [
              RadioGroup<DistanceCalibrationMode>(
                groupValue: provider.mode,
                onChanged: (mode) {
                  if (mode != null) _save(() => provider.select(mode));
                },
                child: Column(
                  children: [
                    RadioListTile(
                      value: DistanceCalibrationMode.inApp,
                      title: Text(DistanceCalibrationMode.inApp.label),
                      subtitle: Text(
                        provider.inAppComplete
                            ? 'Measured on this installation'
                            : 'Requires completed beacon calibration',
                      ),
                      enabled: !_saving,
                    ),
                    RadioListTile(
                      value: DistanceCalibrationMode.original,
                      title: Text(DistanceCalibrationMode.original.label),
                      subtitle: const Text(
                        'User-provided original experiment · read-only',
                      ),
                      enabled: !_saving,
                    ),
                    RadioListTile(
                      value: DistanceCalibrationMode.corrected,
                      title: Text(DistanceCalibrationMode.corrected.label),
                      subtitle: const Text(
                        'Experimental · screenshot-derived · read-only',
                      ),
                      enabled: !_saving,
                    ),
                    RadioListTile(
                      value: DistanceCalibrationMode.manual,
                      title: Text(DistanceCalibrationMode.manual.label),
                      subtitle: const Text(
                        'User-entered parameters for each beacon',
                      ),
                      enabled: !_saving,
                    ),
                  ],
                ),
              ),
              if (waiting)
                const ListTile(
                  title: Text(
                    'Distance-based positioning is paused until calibration is complete.',
                  ),
                ),
              if (provider.mode == DistanceCalibrationMode.corrected)
                const ListTile(
                  subtitle: Text(
                    'R² and RMSE describe the adjusted screenshot data. Both fixed profiles use the same per-beacon uncertainty priors.',
                  ),
                ),
              ListTile(
                leading: const Icon(Icons.sensors),
                title: const Text('Measure beacon distances'),
                trailing: const Icon(Icons.chevron_right),
                enabled: !_saving,
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => InAppCalibrationPage(
                      provider: provider,
                      scanner: widget.scanner,
                    ),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.tune),
                title: const Text('Edit manual beacon values'),
                trailing: const Icon(Icons.chevron_right),
                enabled: !_saving,
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => ManualCalibrationPage(
                      provider: provider,
                      scanner: widget.scanner,
                    ),
                  ),
                ),
              ),
              const Divider(),
              ListTile(
                title: Text(
                  waiting ? 'Saved in-app fits' : 'Active beacon parameters',
                ),
              ),
              for (final beacon in provider.site.beacons.where(
                (beacon) => beacon.enabled,
              ))
                _FitTile(beacon, provider.fitFor(beacon)),
              const Divider(),
              SwitchListTile(
                title: const Text('Fingerprint position preview'),
                subtitle: const Text(
                  'In Developer Tools. Navigation uses the selected distance calibration.',
                ),
                value: provider.fingerprintPreview,
                onChanged: _saving
                    ? null
                    : (value) =>
                          _save(() => provider.setFingerprintPreview(value)),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FitTile extends StatelessWidget {
  const _FitTile(this.beacon, this.fit);

  final BeaconConfig beacon;
  final LogDistanceCalibration? fit;

  @override
  Widget build(BuildContext context) {
    final fit = this.fit;
    return ListTile(
      title: Text('${beacon.id} · ${beacon.macAddress ?? 'No MAC configured'}'),
      subtitle: fit == null
          ? const Text('Calibration unavailable')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'RSSI at 1 m ${fit.referenceRssiDbm.toStringAsFixed(2)} dBm · Path-loss exponent ${fit.pathLossExponent.toStringAsFixed(3)}',
                ),
                Text(
                  'R² ${fit.rSquared?.toStringAsFixed(4) ?? '—'} · RMSE ${fit.fitRmseDb?.toStringAsFixed(3) ?? '—'} dB',
                ),
                Text(
                  '${fit.version == 'manual-v1' ? 'Nominal model' : 'Measured distance'} interval ${fit.minDistanceMeters}–${fit.maxDistanceMeters} m',
                ),
                Text(fit.validationReference),
              ],
            ),
    );
  }
}
