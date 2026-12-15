# WAY — Gait experiment reproduction and diagnostic addendum
**12 December 2026 | Research only | No production positioning changes**

## Scope and provenance

The earlier WAY walking-pattern package, its 19 new collector trials and 26 unique archived trials were available locally. The current Windows Flutter project (including the latest Revision 2 and Revision 4 implementations) was not mounted; the remaining detector replay results below are those reported by the user's Codex session and are not claimed as a fresh local Flutter replay.

All seven saved result CSVs were regenerated and compared exactly: data audit (19 rows), new-only summary (16) and trial results (45), combined summary (11) and trial results (29), spacing summary (2) and trial results (19). The regenerated model JSON matched the supplied structure and values exactly. Its prediction parity with sklearn was confirmed on 1,458 sensor-derived feature vectors (maximum absolute error 3.33e-16). The separate candidate diagnostic rerun agrees with every combined RF held-out trial count. No new detector release, Flutter build or APK was attempted.

## Comparison on the same trials

| Method | New absolute count error | New stationary false counts | Archive absolute count error | Provenance |
|---|---:|---:|---:|---|
| Revision 2 | 108 | 66 | 172 | New from Codex; archive confirmed saved Revision 2 accepted counts |
| Revision 4 | 85 | 52 | 22 | Codex reported reconstructed-batch replay |
| Android native | 113 | 61 | 144 | Independently counted recorded native events |
| Random Forest | 59 | 6 | 44 | Independent rerun |
| One-Class SVM | 59 | 5 | 73 | Independent rerun |
| DTW | 72 | 16 | 82 | Independent rerun |

New RF and DTW training use the 18 other new trials plus 16 explicitly counted archive trials per fold. The new SVM row uses new-only folds. Archive learned-model evaluation trains exclusively on the 19 new trials. This is trial holdout, not person/device holdout; the unequal training procedures limit direct model-family comparisons. Ten archive trial counts are protocol-inferred and excluded from combined-model training. Check the original package for explicit-only archive metrics.

Independent archive native checks: 84 expected walking steps, zero native detector events within walking trial time windows, 60 stationary native detector events, absolute error 144. The previously saved Rev 2 accepted counts total 20 walking counts and 108 stationary false counts, absolute error 172. These are logged decisions, not a fresh execution. New native events all lie within their recording time windows. A cumulative counter can span or lag the trial boundary and is not interchangeable with step-detector events.

## Failure diagnosis: candidate scoring

A separate combined leave-one-trial-out RF run captured the candidate scores and timestamps. The training labels remain weak prominence-ranked proposals; no individual contact labels are inferred as fact. Model scores are uncalibrated classifier scores, not probabilities of verified foot contact.

| activity | actual_steps | candidates | accepted | threshold | max_score | nth_highest_score | min_accepted_gap_seconds |
|---|---|---|---|---|---|---|---|
| Normal walking | 10 | 28 | 17 | 0.684 | 0.927 | 0.861 | 0.28 |
| Slow walking | 10 | 36 | 1 | 0.673 | 0.902 | 0.046 | — |
| Fast walking | 10 | 16 | 8 | 0.683 | 0.868 | 0.617 | 0.3 |
| Backward walking | 10 | 24 | 7 | 0.7 | 0.922 | 0.587 | 0.34 |
| Sideways walking | 10 | 27 | 19 | 0.676 | 0.93 | 0.912 | 0.28 |
| Walking at different phone inclinations | 10 | 20 | 7 | 0.683 | 0.87 | 0.663 | 0.34 |
| Single genuine step | 1 | 10 | 2 | 0.706 | 0.834 | 0.834 | 0.48 |
| Two genuine steps | 2 | 8 | 2 | 0.664 | 0.896 | 0.885 | 0.7 |
| Walking while shaking | 10 | 32 | 0 | 0.763 | 0.636 | 0.38 | — |
| Walking while rotating | 10 | 36 | 1 | 0.69 | 0.929 | 0.405 | — |
| Stationary | 0 | 55 | 2 | 0.689 | 0.887 | — | 16.84 |
| Small stationary shaking | 0 | 52 | 2 | 0.74 | 0.797 | — | 0.32 |
| Gentle repeated stationary shaking | 0 | 43 | 1 | 0.669 | 0.677 | — | — |
| Large stationary shaking | 0 | 51 | 0 | 0.651 | 0.505 | — | — |
| Natural hand shivering | 0 | 25 | 0 | 0.717 | 0.16 | — | — |
| Stationary X-axis rotation | 0 | 76 | 1 | 0.695 | 0.761 | — | — |
| Stationary Y-axis rotation | 0 | 73 | 0 | 0.645 | 0.529 | — | — |
| Stationary Z-axis rotation | 0 | 58 | 0 | 0.678 | 0.055 | — | — |
| Stationary phone handling | 0 | 102 | 0 | 0.636 | 0.308 | — | — |

- Slow walking: 36 candidates, one accepted at 13.179 s. Its tenth-highest score is 0.046 versus threshold 0.673. Candidate generation alone is not the count bottleneck, though it is unknown which proposals are real contacts.
- Walking while shaking: 32 candidates, zero accepted; highest score 0.636 versus threshold 0.763. Walking while rotating: 36 candidates, one accepted; tenth-highest 0.405 versus 0.690. Strong handling and gait motions are poorly separated by the current training.
- Single step: two accepted at 2.624 and 3.104 s (0.480 s apart), against one manual step. Two-step trial produces two counts separated by 0.700 s; this is exact count, not proof of correct events.
- Normal and sideways walking overcount, with six accepted gaps below 0.45 s in each. Fast walking also contains two accepted gaps below 0.45 s. A longer fixed refractory period therefore cannot be justified as the universal solution.
- The original 0.28 s candidate spacing was chosen by all RF spacing folds; the small count-error improvement (59 to 55) arose from threshold-grid differences, not longer spacing.

### Post-hoc threshold sensitivity (diagnostic, not a new accepted model)

| threshold_reduction | walking_counts | stationary_false | absolute_error | Slow walking | Walking while shaking | Walking while rotating | Single genuine step | Fast walking |
|---|---|---|---|---|---|---|---|---|
| 0.0 | 64 | 6 | 59 | 1 | 0 | 1 | 2 | 8 |
| 0.05 | 77 | 6 | 58 | 1 | 0 | 4 | 2 | 9 |
| 0.1 | 85 | 9 | 59 | 1 | 0 | 6 | 2 | 11 |
| 0.15 | 95 | 16 | 66 | 2 | 1 | 8 | 2 | 12 |
| 0.2 | 100 | 18 | 69 | 2 | 3 | 8 | 3 | 12 |
| 0.3 | 117 | 29 | 85 | 2 | 7 | 11 | 3 | 14 |
| 0.4 | 127 | 66 | 122 | 4 | 10 | 11 | 3 | 14 |
| 0.6 | 165 | 290 | 378 | 7 | 21 | 23 | 3 | 16 |

Lowering every held-out fold threshold by 0.10 raises walking totals to 85 (83 expected), but increases stationary errors from 6 to 9, while slow walking remains 1/10 and shaking stays 0/10. A reduction of 0.40 achieves a count of 10/10 during mixed shaking but introduces 66 stationary false counts and still counts slow walking only 4/10. This is evidence against treating threshold adjustment alone as the solution; the sweep is not a fresh independent evaluation.

## Sensor synchronization audit

Analyze the original callback order of the four common streams (accelerometer, linearAcceleration, gyroscope, rotationVector; 67,311 events). A timestamp is late if it is earlier than the largest sensor timestamp already observed in callback order. Arrival delay is recorded arrival minus sensor timestamp. Neither is footfall-to-detection latency.

- 5,571 events (8.28%) have earlier timestamps than a previously observed event, in 14/19 trials.
- Timestamp lateness p95 4.97 ms, p99 9.95 ms, max 59.67 ms. Only 12 exceed 20 ms; 3 exceed 40 ms. Arrival delay median 13.54 ms, p95 23.87 ms, p99 25.37 ms, max 94.95 ms.
- None of the new trials carries actual Step Test batch identifiers. Archived JSONL rows do contain batch timestamps. The reported 52-to-143 Revision 4 stationary false-count change warrants an exact batch-aware replay; arrival order alone does not demonstrate a specific detector bug.

For each linear-acceleration callback with available orientation, compare the world-vertical acceleration computed with the most recently delivered rotation vector against timestamp-interpolated orientation (SLERP). This is a relative offline alignment discrepancy, not a measured true orientation error. It uses recorded quaternion data and may itself contain sensor errors.

| activity | late_to_previous_max | arrival_delay_p95_ms | vertical_abs_error_p95_mps2 | vertical_abs_error_max_mps2 |
|---|---|---|---|---|
| Normal walking | 487 | 24.571 | 0.023 | 0.053 |
| Slow walking | 0 | 24.44 | 0.009 | 0.025 |
| Fast walking | 305 | 24.508 | 0.044 | 0.191 |
| Backward walking | 416 | 24.519 | 0.027 | 0.082 |
| Sideways walking | 445 | 24.563 | 0.049 | 0.166 |
| Walking at different phone inclinations | 11 | 24.136 | 0.018 | 0.062 |
| Single genuine step | 224 | 24.615 | 0.011 | 0.022 |
| Two genuine steps | 226 | 32.031 | 0.018 | 0.079 |
| Walking while shaking | 2 | 23.409 | 0.812 | 3.084 |
| Walking while rotating | 603 | 24.737 | 0.917 | 2.895 |
| Stationary | 1 | 24.146 | 0.008 | 0.049 |
| Small stationary shaking | 1101 | 23.15 | 1.555 | 4.768 |
| Gentle repeated stationary shaking | 0 | 23.43 | 0.166 | 0.514 |
| Large stationary shaking | 0 | 23.392 | 5.045 | 17.829 |
| Natural hand shivering | 535 | 23.782 | 0.596 | 1.103 |
| Stationary X-axis rotation | 0 | 23.595 | 0.142 | 0.626 |
| Stationary Y-axis rotation | 1 | 23.191 | 0.284 | 1.144 |
| Stationary Z-axis rotation | 1214 | 23.115 | 0.06 | 0.249 |
| Stationary phone handling | 0 | 23.62 | 0.036 | 0.6 |

The p95 absolute vertical discrepancy was 0.009 m/s² in slow walking, 0.812 in walking while shaking, 0.917 in walking while rotating and 5.045 in large stationary shaking. The maximum discrepancy in large shaking was 17.829 m/s². Orientation synchronization matters, but cannot itself explain slow-walking rejection or all stationary false counts. The reported batch sensitivity must still be reproduced using the actual app input path.

## Recommended next approach

1. **Sensor event contract.** Add capture-only diagnostics for sensor timestamp, native callback arrival, actual bridge/Step Test batch ID and delivery order, clock domain, sensor type, accuracy, and dropped samples. Preserve existing files and make metadata schema-versioned. Record the same stream driving the experimental detector.
2. **Experimental bounded timestamp aligner.** Compare timestamp watermark buffers of 20/40/60 ms on recorded streams, chosen as candidates from observed lateness. Reorder events before fusion, use common event time and bounded interpolation or gyro propagation; reject stale/missing data explicitly, resample at a documented rate. Test duplicates, ties, delayed/future orientation, batch invariance and resource cost. Do not use future samples without accounting for the waiting time; do not assume the present offline zero-phase filter is causal. No 60 ms guarantee on unseen devices.
3. **Pattern-to-event model.** Keep RF as a candidate scorer. Investigate a causal one-cycle/peak-valley proposal with one emitted event per validated movement; add duration/shape, multi-axis translation and rotation features and adaptive cadence as soft context, not a mandatory multi-step gate. Compare learned full-cycle features and a short-step transient scorer. Train on independent contacts once available, paired stationary vs equivalent walking-with-handling, both hands and multiple devices. Never add arbitrary labels using native events.
4. **Small targeted data collection.** Prioritize stationary shaking/rotation and corresponding mixed walking; slow, fast, normal/sideways overcount cases; isolated single and double steps. Collect 3–5 repeats per case, rather than another entire unlabelled set. Use external video with visible synchronized start/end markers and known timestamps (or a validated foot-contact sensor). Record label uncertainty; don't require participant tapping while walking. Keep final participants/devices completely held out.
5. **Acceptance metrics.** Compare same-trial count error and stationary false steps/minute. Where independent contacts exist, one-to-one event matching, event precision/recall/F1 and true contact-to-delivery latency. Measure phone CPU/memory/battery and sampling quality separately. Avoid tuning on the final held-out participants. No assertion of step accuracy or latency from count-only data.
6. **Integration boundary.** Keep all experimental processing in Step Test / offline research. Preserve Revision 2 production positioning, existing BLE fingerprinting, the 19.2 m corridor, map and lifecycle logic. Do not implement BLE relocalization or crowd compensation as part of this task.

## Files

- diagnostics.py: reproduces candidate scores, archive reference counts, threshold sensitivity and timing checks.
- diagnostics/*.csv and timing_summary.json: detailed observations.
- reproduced/: seven regenerated tables and identical Random Forest export.
- original experimental scripts and dependencies: for reproducibility.
