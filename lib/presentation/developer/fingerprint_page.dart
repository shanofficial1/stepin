import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/ble_scan_controller.dart';
import '../../app/fingerprint_reference.dart';
import '../../config/site_config.dart';
import '../../infrastructure/ble/ble_scanner.dart';
import '../../infrastructure/motion/pdr_csv_store.dart';

class FingerprintPage extends StatefulWidget {
  const FingerprintPage({
    required this.site,
    required this.scanner,
    this.previewEnabled = true,
    super.key,
  });
  final SiteConfig site;
  final BleScanController scanner;
  final bool previewEnabled;

  @override
  State<FingerprintPage> createState() => _FingerprintPageState();
}

class _FingerprintPageState extends State<FingerprintPage> {
  final _label = TextEditingController();
  final _store = DiagnosticCsvStore<DiagnosticCsvTrial>(
    DiagnosticCsvKind.fingerprint,
  );
  FingerprintReference? _reference;
  final _rows = <List<Object?>>[];
  List<SavedPdrTrial> _saved = [];
  StreamSubscription<BleAdvertisement>? _subscription;
  Timer? _captureTimer, _previewTimer;
  FingerprintMatch? _match;
  DateTime? _started;
  bool _busy = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    widget.scanner.addListener(_onScanState);
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      if (widget.previewEnabled) {
        _reference = await FingerprintReference.load(widget.site);
      }
    } catch (_) {
      _reference = null;
    }
    if (!mounted) return;
    try {
      _saved = await _store.list();
    } catch (_) {
      _saved = [];
    }
    if (!mounted) return;
    _onScanState();
  }

  void _updateMatch() =>
      setState(() => _match = _reference?.match(widget.scanner));

  void _onScanState() {
    if (widget.scanner.status == BleScanStatus.scanning &&
        (_reference?.pointCount ?? 0) > 0) {
      _previewTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _updateMatch(),
      );
    } else {
      _previewTimer?.cancel();
      _previewTimer = null;
      _match = null;
      if (_subscription != null &&
          widget.scanner.status != BleScanStatus.scanning) {
        unawaited(_stop());
      }
    }
    setState(() {});
  }

  void _start() {
    final metres = double.tryParse(_label.text.trim());
    if (metres == null ||
        !metres.isFinite ||
        metres < 0 ||
        metres > widget.site.corridor.lengthMeters) {
      setState(() => _status = 'Enter a measured distance along the corridor.');
      return;
    }
    _rows.clear();
    _started = DateTime.now().toUtc();
    _subscription = widget.scanner.rawUpdates.listen((reading) {
      if (_rows.length < 4096) {
        _rows.add([
          metres,
          reading.beaconId,
          reading.rssiDbm,
          reading.timestampMicros,
          widget.scanner.readingFor(reading.beaconId)?.isOutlier,
        ]);
      }
    });
    _captureTimer = Timer(const Duration(seconds: 8), () => unawaited(_stop()));
    setState(() => _status = 'Recording measurements for up to 8 seconds.');
  }

  Future<void> _stop() async {
    final subscription = _subscription;
    if (subscription == null) return;
    _subscription = null;
    _captureTimer?.cancel();
    setState(() => _busy = true);
    try {
      await subscription.cancel();
      if (_rows.isEmpty) {
        _status = 'No beacon readings were received.';
      } else {
        final trial = DiagnosticCsvTrial(_started!, List.of(_rows), const [
          'distance_m',
          'beacon_id',
          'raw_rssi_dbm',
          'sensor_timestamp_us',
          'outlier',
        ], DiagnosticCsvKind.fingerprint);
        await _store.save(trial);
        _saved = await _store.list();
        _status = 'Saved ${_rows.length} beacon readings.';
      }
    } catch (_) {
      _status = 'Could not save the fingerprint measurements.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export(String id) async {
    setState(() => _busy = true);
    try {
      await _store.export(id);
    } catch (_) {
      _status = 'Could not export the fingerprint CSV.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    widget.scanner.removeListener(_onScanState);
    _captureTimer?.cancel();
    _previewTimer?.cancel();
    unawaited(_subscription?.cancel());
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Fingerprint calibration')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.previewEnabled) ...[
            Text(
              'Reference points · ${_reference?.pointCount ?? 0} · Matching beacons ${_reference?.matchedAnchors ?? 0}',
            ),
            Text(
              'Diagnostic fingerprint position · ${_match?.metres.toStringAsFixed(2) ?? '—'} m',
            ),
            if (_match case final match?)
              Text(
                'Match score ${match.score.toStringAsFixed(2)} · ${match.anchors} beacons (lower is closer)',
              ),
          ] else
            const Text('Fingerprint position preview disabled'),
          const ExpansionTile(
            title: Text('Instructions'),
            childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '1. Turn on the configured beacons. Confirm their MAC addresses and fresh readings in BLE Scanner.',
              ),
              Text(
                '2. Measure along the corridor from B1 to the point you want to capture. Enter the distance between 0 and 19.2 m.',
              ),
              Text(
                '3. Stand at the mark. Hold the phone in a normal navigation pose. Tap Start calibration capture and keep still for eight seconds.',
              ),
              Text(
                '4. Check that the capture saved. Export its CSV. For the reference preview, collect usable readings from at least two matching beacons at the mark.',
              ),
              Text(
                '5. To recalibrate one point, repeat at the same distance and export the new CSV. Reference updates are made offline. The saved capture stays separate from the bundled preview table.',
              ),
              Text(
                'Capture only the points you need. Navigation works without fingerprints.',
              ),
            ],
          ),
          TextField(
            controller: _label,
            enabled: _subscription == null && !_busy,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Measured distance from B1 (m)',
            ),
          ),
          FilledButton(
            onPressed: _busy || widget.scanner.status != BleScanStatus.scanning
                ? null
                : _subscription == null
                ? _start
                : _stop,
            child: Text(
              _subscription == null
                  ? 'Start calibration capture'
                  : 'Stop and save',
            ),
          ),
          if (_status case final status?) Text(status),
          for (final trial in _saved)
            ListTile(
              title: Text(trial.startedAt.toLocal().toString()),
              trailing: IconButton(
                tooltip: 'Export fingerprint CSV',
                icon: const Icon(Icons.download),
                onPressed: _busy || _subscription != null
                    ? null
                    : () => _export(trial.id),
              ),
            ),
        ],
      ),
    ),
  );
}
