import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/ble_scan_controller.dart';
import '../../infrastructure/ble/ble_scanner.dart';

class BleScannerPage extends StatefulWidget {
  const BleScannerPage({required this.scanner, super.key});

  final BleScanController scanner;

  @override
  State<BleScannerPage> createState() => _BleScannerPageState();
}

class _BleScannerPageState extends State<BleScannerPage> {
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    widget.scanner.addListener(_onScannerState);
    _updateRefreshTimer();
  }

  void _onScannerState() {
    _updateRefreshTimer();
    setState(() {});
  }

  void _updateRefreshTimer() {
    if (widget.scanner.status == BleScanStatus.scanning) {
      _refreshTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    } else {
      _refreshTimer?.cancel();
      _refreshTimer = null;
    }
  }

  @override
  void dispose() {
    widget.scanner.removeListener(_onScannerState);
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _perform(BleScanAction action) async {
    try {
      await widget.scanner.perform(action);
    } on Exception {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not complete the scanner action.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scanner = widget.scanner;
    final ids = scanner.beaconIds;
    final (message, actions) = switch (scanner.status) {
      BleScanStatus.noBeacons => (
        'No beacons configured',
        const <(String, BleScanAction)>[],
      ),
      BleScanStatus.starting => (
        'Starting scanner…',
        const <(String, BleScanAction)>[],
      ),
      BleScanStatus.scanning => (
        'Scanning for configured beacons',
        const <(String, BleScanAction)>[],
      ),
      BleScanStatus.inactive => (
        'Scanning paused',
        const <(String, BleScanAction)>[],
      ),
      BleScanStatus.cooldown => (
        'Waiting to restart after several quick scan restarts',
        const <(String, BleScanAction)>[],
      ),
      BleScanStatus.unsupported => (
        'BLE scanning unavailable on this device',
        const <(String, BleScanAction)>[],
      ),
      BleScanStatus.permissionRequired => (
        'Allow precise location and Nearby devices when Android asks for access.',
        const [
          ('Grant permissions', BleScanAction.requestPermissions),
          ('App settings', BleScanAction.appSettings),
        ],
      ),
      BleScanStatus.bluetoothOff => (
        'Bluetooth is off',
        const [('Bluetooth settings', BleScanAction.bluetoothSettings)],
      ),
      BleScanStatus.locationOff => (
        'Android location services are off',
        const [('Location settings', BleScanAction.locationSettings)],
      ),
      BleScanStatus.failed => (
        scanner.errorCode == null
            ? 'BLE scan failed'
            : 'BLE scan failed (Android error ${scanner.errorCode})',
        const [('Retry scan', BleScanAction.retry)],
      ),
    };

    return Scaffold(
      appBar: AppBar(title: const Text('BLE Scanner')),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 12),
          itemCount: ids.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      message,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (scanner.calibrationMode case final mode?)
                      Text(mode.label),
                    if (actions.isNotEmpty)
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final (label, action) in actions)
                            TextButton(
                              onPressed: () => _perform(action),
                              child: Text(label),
                            ),
                        ],
                      ),
                  ],
                ),
              );
            }

            final id = ids[index - 1];
            final reading = scanner.readingFor(id);
            final filtered = reading?.filteredRssiDbm;
            final distance = reading?.distance;
            return ListTile(
              title: Text(id),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (reading == null)
                    const Text('Waiting for signal')
                  else ...[
                    Text(
                      'Raw RSSI ${reading.rssiDbm} dBm · '
                      '${reading.age.inSeconds}s ago · '
                      '${reading.isFresh ? 'Fresh' : 'Stale'}',
                    ),
                    if (reading.isOutlier) const Text('RSSI sample flagged'),
                    if (filtered != null)
                      Text('Filtered RSSI ${filtered.toStringAsFixed(1)} dBm'),
                  ],
                  if (scanner.needsCalibration(id))
                    const Text('Calibration needed')
                  else if (distance != null) ...[
                    Text(
                      'Estimated distance ${distance.metres.toStringAsFixed(2)} m',
                    ),
                    if (scanner.hasProvisionalCalibration(id))
                      const Text(
                        'Provisional calibration · measured range unavailable',
                      )
                    else if (distance.outsideCalibrationRange)
                      Text(
                        scanner.calibrationMode == null
                            ? 'Outside measured calibration range'
                            : 'Outside measured calibration range · extrapolated',
                      ),
                  ] else if (reading != null)
                    const Text('Distance unavailable'),
                  if (reading?.rawDistance case final estimate?
                      when scanner.calibrationMode != null)
                    Text(
                      'Raw RSSI distance ${estimate.metres.toStringAsFixed(2)} m${estimate.outsideCalibrationRange ? ' · extrapolated' : ''}',
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
