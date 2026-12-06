import 'package:flutter/material.dart';

import '../../app/corridor_position_controller.dart';
import '../../engine/localization/corridor_fix_gate.dart';
import '../../engine/localization/corridor_localizer.dart';

class CorridorPositionPage extends StatelessWidget {
  const CorridorPositionPage({required this.controller, super.key});

  final CorridorPositionController? controller;

  @override
  Widget build(BuildContext context) {
    final position = controller;
    return Scaffold(
      appBar: AppBar(title: const Text('Corridor Position')),
      body: position == null
          ? const Center(child: Text('Position unavailable'))
          : ListenableBuilder(
              listenable: Listenable.merge([
                position.tracking,
                position.heldAge,
              ]),
              builder: (context, child) {
                final state = position.tracking.value;
                final estimate = state.estimate;
                final alternative = estimate.alternativeMeters;
                final accepted = state.fix?.positionMeters;
                final age = position.heldAge.value;
                final contributors = estimate.contributors.keys.join(', ');
                final localizer = position.localizer;
                final height = localizer.phoneHeightMeters.toStringAsFixed(2);
                return SafeArea(
                  child: ListView(
                    children: [
                      ListTile(
                        title: const Text('Estimated corridor position'),
                        subtitle: Text(
                          estimate.positionMeters == null
                              ? 'Position unavailable'
                              : '${_metres(estimate.positionMeters!)} from the start',
                        ),
                      ),
                      if (alternative != null)
                        ListTile(
                          title: const Text('Alternative location'),
                          subtitle: Text(
                            '${_metres(alternative)} from the start',
                          ),
                        ),
                      ListTile(
                        title: const Text('Accepted position'),
                        subtitle: Text(switch ((accepted, age)) {
                          (null, _) => 'No accepted fix',
                          (final double fix, final Duration held) =>
                            '${_metres(fix)} from the start · Held ${held.inSeconds}s since fix',
                          (final double fix, _) =>
                            '${_metres(fix)} from the start',
                        }),
                      ),
                      ListTile(
                        title: const Text('Fix decision'),
                        subtitle: Text(
                          _decision(state, position.requiredConfirmations),
                        ),
                      ),
                      ListTile(
                        title: const Text('Contributing beacons'),
                        subtitle: Text(
                          contributors.isEmpty ? 'None' : contributors,
                        ),
                      ),
                      ListTile(
                        title: const Text('Handheld phone height'),
                        subtitle: Text(
                          localizer.usesFallbackHeight
                              ? '$height m · Default assumption'
                              : '$height m · Site estimate',
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

String _metres(double value) => '${value.toStringAsFixed(2)} m';

String _decision(
  CorridorTrackingState state,
  int required,
) => switch (state.decision) {
  CorridorFixDecision.accepted => 'Accepted a well-supported location',
  CorridorFixDecision.jumpConfirmed =>
    'Accepted the jump after repeated fresh evidence',
  CorridorFixDecision.jumpPending =>
    'Large jump held · ${state.confirmations} of $required fresh confirmations',
  CorridorFixDecision.evidenceHeld => switch (state.estimate.status) {
    CorridorEstimateStatus.noFreshEvidence => 'No fresh calibrated readings',
    CorridorEstimateStatus.poorFit => 'Readings fit the corridor poorly',
    CorridorEstimateStatus.ambiguous =>
      'Separated locations fit similarly well',
    _ => 'Insufficient evidence for a reliable fix',
  },
};
