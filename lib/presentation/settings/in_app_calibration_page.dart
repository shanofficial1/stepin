import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/ble_scan_controller.dart';
import '../../app/distance_calibration_provider.dart';
import '../../config/site_config.dart';
import '../../infrastructure/ble/ble_scanner.dart';
import '../developer/ble_scanner_page.dart';

/// Measures physical distances with the same raw advertisement stream as the
/// fingerprint tool. Saving a fit is an explicit developer calibration action.
class InAppCalibrationPage extends StatefulWidget {
  const InAppCalibrationPage({
    required this.provider,
    required this.scanner,
    super.key,
  });

  final DistanceCalibrationProvider provider;
  final BleScanController scanner;

  @override
  State<InAppCalibrationPage> createState() => _InAppCalibrationPageState();
}

class _InAppCalibrationPageState extends State<InAppCalibrationPage> {
  final _distance = TextEditingController(text: '1');
  final _captures = <String, Map<double, List<int>>>{};
  late final _beacons = widget.provider.site.beacons
      .where((beacon) => beacon.enabled && beacon.macAddress != null)
      .toList();
  late BeaconConfig? _selected = _beacons.firstOrNull;
  StreamSubscription<BleAdvertisement>? _capture;
  Timer? _timer;
  bool _saving = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    widget.scanner.addListener(_scanStateChanged);
  }

  void _scanStateChanged() {
    if (widget.scanner.status != BleScanStatus.scanning && _capture != null) {
      _cancelCapture();
      _status =
          'Capture interrupted. Resume scanning and repeat this distance.';
    }
    setState(() {});
  }

  void _cancelCapture() {
    unawaited(_capture?.cancel());
    _capture = null;
    _timer?.cancel();
  }

  void _start(BeaconConfig beacon) {
    final distance = double.tryParse(_distance.text.trim());
    if (distance == null ||
        !distance.isFinite ||
        distance < 1 ||
        distance > 10) {
      setState(() => _status = 'Enter a measured distance between 1 and 10 m.');
      return;
    }
    final readingsByDistance = _captures.putIfAbsent(beacon.id, () => {});
    if (readingsByDistance.length >= 20 &&
        !readingsByDistance.containsKey(distance)) {
      setState(
        () => _status = 'Up to 20 distances per beacon. Save the fit or repeat a captured distance.',
      );
      return;
    }
    final raw = <int>[];
    _capture = widget.scanner.rawUpdates.listen((packet) {
      if (packet.beaconId == beacon.id &&
          packet.rssiDbm <= 0 &&
          raw.length < 256) {
        raw.add(packet.rssiDbm);
      }
    });
    _timer = Timer(const Duration(seconds: 8), () {
      _cancelCapture();
      setState(() {
        if (raw.length < 5) {
          _status =
              'Received fewer than five samples. Check the beacon and repeat.';
        } else {
          readingsByDistance[distance] = raw;
          _status = 'Captured ${raw.length} samples at $distance m.';
        }
      });
    });
    setState(() => _status = 'Hold the phone still for eight seconds.');
  }

  Future<void> _save(BeaconConfig beacon) async {
    setState(() => _saving = true);
    try {
      await widget.provider.saveFit(beacon, _captures[beacon.id] ?? const {});
      _status = 'Saved independent fit for ${beacon.id}.';
    } on FormatException catch (error) {
      _status = error.message;
    } catch (_) {
      _status = 'Could not save this beacon calibration.';
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    widget.scanner.removeListener(_scanStateChanged);
    _cancelCapture();
    _distance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final beacon = _selected;
    final scanning = widget.scanner.status == BleScanStatus.scanning;
    final capture = _capture != null;
    final sampled = _captures[beacon?.id]?.keys.toList() ?? [];
    sampled.sort();
    return Scaffold(
      appBar: AppBar(title: const Text('Measure beacon distances')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Measure straight from the selected beacon to the phone. Capture at 1 m and at least two other distances between 1 and 10 m. Repeat for each enabled beacon.',
          ),
          if (!scanning)
            TextButton(
              child: const Text('Open BLE Scanner'),
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => BleScannerPage(scanner: widget.scanner),
                ),
              ),
            ),
          DropdownButton<BeaconConfig>(
            value: beacon,
            items: [
              for (final beacon in _beacons)
                DropdownMenuItem(
                  value: beacon,
                  child: Text('${beacon.id} · ${beacon.macAddress}'),
                ),
            ],
            onChanged: capture || _saving
                ? null
                : (value) => setState(() {
                    _selected = value;
                    _status = null;
                    _distance.text = '1';
                  }),
          ),
          if (beacon != null && widget.provider.inAppFitFor(beacon) != null)
            const Text(
              'This beacon has a saved fit. Saving again replaces it.',
            ),
          TextField(
            controller: _distance,
            enabled: !capture && !_saving,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Physical distance (m)',
            ),
          ),
          FilledButton(
            onPressed: !scanning || beacon == null || capture || _saving
                ? null
                : () => _start(beacon),
            child: Text(capture ? 'Capturing RSSI…' : 'Capture RSSI'),
          ),
          if (capture)
            TextButton(
              onPressed: () => setState(() {
                _cancelCapture();
                _status = 'Capture cancelled.';
              }),
              child: const Text('Cancel capture'),
            ),
          if (sampled.isNotEmpty)
            Text('Captured distances (m) ${sampled.join(', ')}'),
          FilledButton.tonal(
            onPressed:
                beacon == null ||
                    sampled.length < 3 ||
                    !sampled.contains(1) ||
                    capture ||
                    _saving
                ? null
                : () => _save(beacon),
            child: const Text('Fit and save this beacon'),
          ),
          if (_status case final status?) Text(status),
        ],
      ),
    );
  }
}
