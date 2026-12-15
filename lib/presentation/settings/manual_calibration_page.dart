import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/ble_scan_controller.dart';
import '../../app/distance_calibration_provider.dart';
import '../../config/distance_calibration.dart';
import '../../config/site_config.dart';
import '../../engine/rssi/log_distance_ranging.dart';

class ManualCalibrationPage extends StatefulWidget {
  const ManualCalibrationPage({
    required this.provider,
    required this.scanner,
    super.key,
  });

  final DistanceCalibrationProvider provider;
  final BleScanController scanner;

  @override
  State<ManualCalibrationPage> createState() => _ManualCalibrationPageState();
}

class _ManualCalibrationPageState extends State<ManualCalibrationPage> {
  final _reference = TextEditingController();
  final _exponent = TextEditingController();
  final _rSquared = TextEditingController();
  final _rmse = TextEditingController();
  final _measuredReference = TextEditingController();
  final _secondDistance = TextEditingController();
  final _secondRssi = TextEditingController();
  final _refresh = ValueNotifier(0);
  late final Timer _previewTimer;
  BeaconConfig? _beacon;
  bool _saving = false;
  String? _message, _calculatorMessage;

  DistanceCalibrationProvider get _provider => widget.provider;

  @override
  void initState() {
    super.initState();
    if (_provider.site.beacons.firstOrNull case final beacon?) {
      _load(beacon);
    }
    _previewTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      _refresh.value = timer.tick;
    });
  }

  void _load(BeaconConfig beacon) {
    _beacon = beacon;
    final fit = _provider.manualFitFor(beacon);
    _reference.text = fit?.referenceRssiDbm.toString() ?? '';
    _exponent.text = fit?.pathLossExponent.toString() ?? '';
    _rSquared.text = fit?.rSquared?.toString() ?? '';
    _rmse.text = fit?.fitRmseDb?.toString() ?? '';
    _measuredReference.clear();
    _secondDistance.clear();
    _secondRssi.clear();
    _message = _calculatorMessage = null;
  }

  double? _parse(
    TextEditingController field,
    String label, {
    bool optional = false,
  }) {
    final value = field.text.trim();
    if (optional && value.isEmpty) return null;
    final parsed = double.tryParse(value);
    if (parsed == null || !parsed.isFinite) {
      throw FormatException('Enter a valid number for $label.');
    }
    return parsed;
  }

  void _calculate() {
    try {
      final reference = _parse(_measuredReference, 'measured RSSI at 1 m')!;
      final exponent = calculateTwoPointExponent(
        referenceRssiDbm: reference,
        distanceMetres: _parse(_secondDistance, 'the second distance')!,
        measuredRssiDbm: _parse(_secondRssi, 'RSSI at the second distance')!,
      );
      _reference.text = reference.toString();
      _exponent.text = exponent.toString();
      _rSquared.clear();
      _rmse.clear();
      setState(
        () => _calculatorMessage =
            'Copied A and n into the form. Tap Save to apply.',
      );
    } on FormatException catch (error) {
      setState(() => _calculatorMessage = error.message);
    }
  }

  Future<void> _update({required bool reset}) async {
    final beacon = _beacon;
    if (beacon == null || _saving) return;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      if (reset) {
        await _provider.resetManualFit(beacon);
      } else {
        await _provider.saveManualFit(
          beacon,
          referenceRssiDbm: _parse(_reference, 'RSSI at 1 m')!,
          pathLossExponent: _parse(_exponent, 'path-loss exponent')!,
          rSquared: _parse(_rSquared, 'R²', optional: true),
          rmseDb: _parse(_rmse, 'RMSE', optional: true),
        );
      }
      if (!mounted) return;
      _load(beacon);
      _message = reset
          ? 'Removed the manual fit for ${beacon.id}.'
          : 'Saved the manual fit for ${beacon.id}.';
    } on FormatException catch (error) {
      _message = error.message;
    } catch (_) {
      _message = 'Could not update the stored manual fit.';
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool signed = true,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: controller,
      enabled: !_saving,
      keyboardType: TextInputType.numberWithOptions(
        decimal: true,
        signed: signed,
      ),
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  Widget _preview(BeaconConfig beacon) => ListenableBuilder(
    listenable: Listenable.merge([_refresh, _reference, _exponent]),
    builder: (context, _) {
      final reading = widget.scanner.readingFor(beacon.id);
      final raw = reading?.isFresh == true ? reading?.rssiDbm : null;
      final filtered = reading?.filteredRssiDbm;
      final reference = double.tryParse(_reference.text.trim());
      final exponent = double.tryParse(_exponent.text.trim());
      final model =
          reference != null &&
              exponent != null &&
              isValidCalibrationReference(reference) &&
              isValidRangingExponent(exponent)
          ? LogDistanceRanging.fromCalibration(
              manualDistanceCalibration(
                referenceRssiDbm: reference,
                pathLossExponent: exponent,
              ),
            )
          : null;
      final estimate = filtered == null ? null : model?.estimate(filtered);
      final excluded =
          estimate != null && !model!.isUsableDistance(estimate.metres);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Raw RSSI ${raw ?? 'unavailable'} · Filtered RSSI ${filtered?.toStringAsFixed(1) ?? 'unavailable'} dBm',
          ),
          Text(
            model == null
                ? 'd = 10^((A − filtered RSSI) / (10 × n)) m'
                : 'd = 10^(($reference − (${filtered?.toStringAsFixed(2) ?? 'filtered RSSI'})) / (10 × $exponent)) m',
          ),
          Text(
            estimate == null
                ? 'Preview requires valid A, n and fresh filtered RSSI.'
                : 'Estimated distance ${estimate.metres.toStringAsFixed(2)} m${excluded
                      ? ' · outside the usable range'
                      : estimate.outsideCalibrationRange
                      ? ' · extrapolated'
                      : ''}',
          ),
        ],
      );
    },
  );

  @override
  void dispose() {
    _previewTimer.cancel();
    _refresh.dispose();
    for (final field in [
      _reference,
      _exponent,
      _rSquared,
      _rmse,
      _measuredReference,
      _secondDistance,
      _secondRssi,
    ]) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final beacon = _beacon;
    return Scaffold(
      appBar: AppBar(title: const Text('Manual Calibration')),
      body: beacon == null
          ? const Center(child: Text('No configured beacons'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Save each beacon separately. These values power positioning when the Manual Calibration profile is selected.',
                ),
                const SizedBox(height: 12),
                DropdownButton<BeaconConfig>(
                  isExpanded: true,
                  value: beacon,
                  items: [
                    for (final option in _provider.site.beacons)
                      DropdownMenuItem(
                        value: option,
                        child: Text(
                          '${option.id} · ${option.macAddress ?? option.name ?? option.id}${option.enabled ? '' : ' (disabled)'}',
                        ),
                      ),
                  ],
                  onChanged: _saving
                      ? null
                      : (choice) {
                          if (choice != null) setState(() => _load(choice));
                        },
                ),
                _field(_reference, 'RSSI at 1 m (A) · dBm'),
                _field(_exponent, 'Path-loss exponent (n)', signed: false),
                _field(_rSquared, 'R² (optional)'),
                _field(_rmse, 'RMSE (optional) · dB', signed: false),
                _preview(beacon),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  children: [
                    FilledButton(
                      onPressed: _saving ? null : () => _update(reset: false),
                      child: const Text('Save'),
                    ),
                    OutlinedButton(
                      onPressed: _saving ? null : () => _update(reset: true),
                      child: const Text('Reset'),
                    ),
                  ],
                ),
                const Text('Reset clears this beacon’s saved manual values.'),
                if (_message case final message?) Text(message),
                const Divider(),
                ExpansionTile(
                  title: const Text('Calculate n from two measurements'),
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  children: [
                    const Text(
                      'Two-point calibration is a quick experiment. Measurements at multiple distances usually produce a more reliable fit.',
                    ),
                    const SizedBox(height: 12),
                    _field(_measuredReference, 'Measured RSSI at 1 m · dBm'),
                    _field(
                      _secondDistance,
                      'Second known distance · m',
                      signed: false,
                    ),
                    _field(_secondRssi, 'RSSI at the second distance · dBm'),
                    FilledButton.tonal(
                      onPressed: _saving ? null : _calculate,
                      child: const Text('Calculate and fill'),
                    ),
                    if (_calculatorMessage case final message?) Text(message),
                  ],
                ),
              ],
            ),
    );
  }
}
