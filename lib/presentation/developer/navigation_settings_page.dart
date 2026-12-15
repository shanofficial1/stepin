import 'package:flutter/material.dart';

import '../../config/navigation_tuning.dart';
import '../../infrastructure/navigation_store.dart';

class NavigationSettingsPage extends StatefulWidget {
  const NavigationSettingsPage(this.store, {super.key});
  final NavigationStore store;

  @override
  State<NavigationSettingsPage> createState() => _NavigationSettingsPageState();
}

class _NavigationSettingsPageState extends State<NavigationSettingsPage> {
  late final Future<NavigationTuning> _load = widget.store.loadSettings();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Navigation settings')),
    body: FutureBuilder<NavigationTuning>(
      future: _load,
      builder: (context, snapshot) => snapshot.hasData
          ? _TuningForm(widget.store, snapshot.data!)
          : const Center(child: CircularProgressIndicator()),
    ),
  );
}

class _TuningForm extends StatefulWidget {
  const _TuningForm(this.store, this.settings);
  final NavigationStore store;
  final NavigationTuning settings;

  @override
  State<_TuningForm> createState() => _TuningFormState();
}

class _TuningFormState extends State<_TuningForm> {
  late bool _relaxed = widget.settings.relaxed;
  late final _inputs = {
    for (final field in NavigationTuning.fields)
      field.key: TextEditingController(
        text: _format(widget.settings[field.key], field.whole),
      ),
  };
  bool _saving = false;
  String? _status;

  String _format(double value, bool whole) =>
      whole ? value.toStringAsFixed(0) : value.toString();

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _status = null;
    });
    try {
      final values = <String, double>{};
      for (final field in NavigationTuning.fields) {
        final parsed = double.tryParse(_inputs[field.key]!.text.trim());
        if (parsed == null) {
          throw FormatException('Enter a value for ${field.label}.');
        }
        values[field.key] = parsed;
      }
      final settings = NavigationTuning.fromJson({
        'version': 1,
        'relaxed': _relaxed,
        'values': values,
      });
      await widget.store.saveSettings(settings);
      _status = 'Saved. Reopen WAY to apply these settings.';
    } on FormatException catch (error) {
      _status = error.message;
    } catch (_) {
      _status = 'Could not save settings.';
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    for (final input in _inputs.values) {
      input.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SwitchListTile(
          title: const Text('Relaxed Adaptive Step Detector'),
          subtitle: Text(
            _relaxed
                ? 'Proposed navigation detector'
                : 'Revision 2 fallback selected',
          ),
          value: _relaxed,
          onChanged: _saving
              ? null
              : (value) => setState(() => _relaxed = value),
        ),
        for (final field in NavigationTuning.fields)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TextField(
              controller: _inputs[field.key],
              enabled: !_saving,
              keyboardType: TextInputType.numberWithOptions(
                decimal: !field.whole,
              ),
              decoration: InputDecoration(
                labelText: field.label,
                helperText:
                    '${_format(field.min, field.whole)} to ${_format(field.max, field.whole)}',
              ),
            ),
          ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('Save for next launch'),
        ),
        if (_status case final status?) Text(status),
      ],
    ),
  );
}
