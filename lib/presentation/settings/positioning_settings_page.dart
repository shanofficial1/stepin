import 'package:flutter/material.dart';

import '../../config/positioning_options.dart';

class PositioningSettingsPage extends StatefulWidget {
  const PositioningSettingsPage({
    required this.options,
    required this.save,
    super.key,
  });
  final ValueNotifier<PositioningOptions> options;
  final Future<void> Function(PositioningOptions) save;

  @override
  State<PositioningSettingsPage> createState() =>
      _PositioningSettingsPageState();
}

class _PositioningSettingsPageState extends State<PositioningSettingsPage> {
  bool _saving = false;

  Future<void> _save(PositioningOptions options) async {
    setState(() => _saving = true);
    try {
      await widget.save(options);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save positioning settings.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _correctionSetting<T extends num>(
    String label,
    String unit,
    T active,
    List<T> choices,
    ValueChanged<T> onChanged,
  ) => ListTile(
    title: Text(label),
    trailing: DropdownButton<T>(
      value: active,
      onChanged: _saving
          ? null
          : (value) {
              if (value != null) onChanged(value);
            },
      items: [
        for (final value in {...choices, active}.toList()..sort())
          DropdownMenuItem(value: value, child: Text('$value $unit')),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Positioning')),
    body: ValueListenableBuilder(
      valueListenable: widget.options,
      builder: (_, options, _) => ListView(
        children: [
          SwitchListTile(
            title: const Text('Simple Two-Beacon Tracking'),
            subtitle: const Text(
              'Follow fresh BLE ranges with a gradual marker. Other positioning preferences are saved for when this is off.',
            ),
            value: options.simpleTwoBeaconTracking,
            onChanged: _saving
                ? null
                : (value) =>
                      _save(options.copyWith(simpleTwoBeaconTracking: value)),
          ),
          const ListTile(title: Text('Positioning mode')),
          RadioGroup<PositioningMode>(
            groupValue: options.mode,
            onChanged: (value) {
              if (value != null) _save(options.copyWith(mode: value));
            },
            child: Column(
              children: [
                for (final mode in PositioningMode.values)
                  RadioListTile(
                    value: mode,
                    title: Text(mode.label),
                    enabled: !_saving,
                  ),
              ],
            ),
          ),
          if (options.mode == PositioningMode.stepPriority) ...[
            ListTile(
              subtitle: Text(
                options.usesStepPriority
                    ? 'Uses 0.50 m steps when BLE shows a clear travel direction. BLE corrections require sustained agreement.'
                    : 'Enable step detection and step-based position updates to use Step-Priority. BLE positioning continues meanwhile.',
              ),
            ),
            _correctionSetting(
              'Correction validation',
              's',
              options.correctionValidation.inMilliseconds / 1000,
              [1.0, 1.5, 2.0, 2.4, 3.0, 4.0, 5.0, 6.0, 8.0],
              (seconds) => _save(
                options.copyWith(
                  correctionValidation: Duration(
                    milliseconds: (seconds * 1000).round(),
                  ),
                ),
              ),
            ),
            _correctionSetting(
              'Minimum BLE disagreement',
              'm',
              options.correctionDisagreementMetres,
              [.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0],
              (metres) =>
                  _save(options.copyWith(correctionDisagreementMetres: metres)),
            ),
            _correctionSetting(
              'Agreement tolerance between rounds',
              'm',
              options.correctionAgreementMetres,
              [.2, .35, .5, .6, .8, 1.0, 1.5],
              (metres) =>
                  _save(options.copyWith(correctionAgreementMetres: metres)),
            ),
          ],
          SwitchListTile(
            title: const Text('Enable Step Detection'),
            value: options.stepDetection,
            onChanged: _saving
                ? null
                : (value) => _save(options.copyWith(stepDetection: value)),
          ),
          SwitchListTile(
            title: const Text('Enable Step-Based Position Updates'),
            value: options.stepUpdates,
            onChanged: _saving
                ? null
                : (value) => _save(options.copyWith(stepUpdates: value)),
            subtitle: options.stepDetection
                ? null
                : const Text(
                    'Step updates take effect when step detection is enabled.',
                  ),
          ),
          ListTile(
            title: const Text('Step direction'),
            subtitle: options.usesStepPriority
                ? const Text(
                    'Applies to Normal mode. Step-Priority uses BLE travel direction.',
                  )
                : null,
          ),
          RadioGroup<StepDirectionMode>(
            groupValue: options.direction,
            onChanged: (value) {
              if (value != null) _save(options.copyWith(direction: value));
            },
            child: Column(
              children: [
                for (final mode in StepDirectionMode.values)
                  RadioListTile(
                    value: mode,
                    title: Text(mode.label),
                    enabled: !_saving,
                  ),
              ],
            ),
          ),
          const ListTile(title: Text('BLE filtering')),
          RadioGroup<BleFilterMode>(
            groupValue: options.filter,
            onChanged: (value) {
              if (value != null) _save(options.copyWith(filter: value));
            },
            child: Column(
              children: [
                for (final mode in BleFilterMode.values)
                  RadioListTile(
                    value: mode,
                    title: Text(mode.label),
                    enabled: !_saving,
                  ),
              ],
            ),
          ),
          if (options.filter.incrementDb != null ||
              options.distanceFilter.incrementMetres != null)
            ListTile(
              title: const Text('Logical increment interval'),
              trailing: DropdownButton<int>(
                value: options.incrementInterval.inMilliseconds,
                onChanged: _saving
                    ? null
                    : (ms) {
                        if (ms != null) {
                          _save(
                            options.copyWith(
                              incrementInterval: Duration(milliseconds: ms),
                            ),
                          );
                        }
                      },
                items: [
                  for (final ms in {
                    ...[50, 100, 150, 200, 250, 300, 400, 500],
                    options.incrementInterval.inMilliseconds,
                  }.toList()..sort())
                    DropdownMenuItem(value: ms, child: Text('$ms ms')),
                ],
              ),
            ),
          const ListTile(title: Text('Estimated Distance Filter')),
          RadioGroup<EstimatedDistanceMode>(
            groupValue: options.distanceFilter,
            onChanged: (value) {
              if (value != null) _save(options.copyWith(distanceFilter: value));
            },
            child: Column(
              children: [
                for (final mode in EstimatedDistanceMode.values)
                  RadioListTile(
                    value: mode,
                    title: Text(mode.label),
                    enabled: !_saving,
                  ),
              ],
            ),
          ),
          const ListTile(title: Text('Position Estimation Method')),
          RadioGroup<PositionEstimationMode>(
            groupValue: options.estimator,
            onChanged: (value) {
              if (value != null) _save(options.copyWith(estimator: value));
            },
            child: Column(
              children: [
                for (final mode in PositionEstimationMode.values)
                  RadioListTile(
                    value: mode,
                    title: Text(mode.label),
                    enabled: !_saving,
                  ),
              ],
            ),
          ),
          SwitchListTile(
            title: const Text('Stationary Position Hold'),
            subtitle: const Text(
              'Wait for movement before updating an established position.',
            ),
            value: options.stationaryHold,
            onChanged: _saving
                ? null
                : (value) => _save(options.copyWith(stationaryHold: value)),
          ),
        ],
      ),
    ),
  );
}
