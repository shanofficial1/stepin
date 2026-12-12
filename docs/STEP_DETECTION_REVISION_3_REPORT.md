# WAY experimental step detector Revision 3

11 December 2026 · Offline Android sensor replay

**Technical name:** Adaptive peak–valley detection with multi-axis translation scoring and wrist-motion regression.

The nine supplied Android captures contain **22,004 raw sensor readings**. Before changing the detector, the existing replay reproduced the archived Revision 2 decisions on all nine captures. The new corpus test also verifies the archived Revision 1 decisions and repeats the experimental replay on the same inputs. In this development corpus Revision 3 reduced the stationary false-step total from **67 to 5**. It counted the isolated step and overcounted both five-step walking captures by one. These recordings guided development. Independent physical accuracy is unmeasured. Production navigation continues to use Revision 2.

## Data and reproduction

The input files are the original schema-2 JSONL exports in Shan's Downloads folder. Each capture includes its manually verified count, elapsed-realtime sensor stamps, accelerometer, Android linear acceleration, gyroscope and rotation vector. None includes labelled footfall times. The files stay outside the app bundle and outside Git. [Corpus test](../test/app/revision3_field_corpus_test.dart)

```powershell
$env:WAY_REVISION3_CORPUS = "$env:USERPROFILE/Downloads"
flutter test test/app/revision3_field_corpus_test.dart --reporter expanded
```

The test names all nine files, verifies the manually counted totals and raw sample counts, checks the sequence of Revision 1 and 2 decision timestamps, outcomes and primary reasons against the recorded footer, and prints per-revision JSON metrics. Set `WAY_REVISION3_DETAIL=1` to also print classified Revision 3 candidate evidence. For an independently gathered replay set use `WAY_ANDROID_REPLAY_DIR` with the existing `recorded_android_step_replay_test.dart`. The corpus test names activities only as evaluation metadata. The classifier takes numeric sensor samples and candidate features.

| Original file | Readings | SHA-256 prefix |
|---|---:|---|
| `stationary.jsonl` | 2964 | `579475AEBA4D` |
| `smallshaking.jsonl` | 2363 | `B8716E83DC2B` |
| `Naturalhandshivering.jsonl` | 1971 | `8EE8C67CAFCB` |
| `Gentlerepeatedshaking.jsonl` | 2680 | `C16750A52CFB` |
| `largeshaking.jsonl` | 1023 | `CCD1458BD999` |
| `X-axisrotation.jsonl` | 6616 | `DA0EEC5BCBF5` |
| `singlestep.jsonl` | 876 | `42ECD03EDC41` |
| `backwardwalking.jsonl` | 1808 | `628ED9DF97B7` |
| `sidewaywalking.jsonl` | 1703 | `AA1A504FC545` |

## What the recordings established

| Fault | Source decision and recorded evidence |
|---|---|
| Small shaking | 22 of 26 Revision 2 accepted candidates got the periodicity bonus. Median accepted-peak interval was 298.3 ms and median confidence 0.822. The heuristic path in `StepDetector._validate` adds 0.07 for stable cadence after a previously accepted interval. It has no feature for stable fast motion being driven by the wrist. Directly subtracting the bonus from the archived scores leaves all 26 at or above the acceptance threshold of 0.65. The bonus contributes but removing it alone is insufficient. |
| X-axis rotation | All 40 Revision 2 accepts had `rotationDetected=true` and vertical RMS at or above **1.45 m/s²**. The old handling gate requires RMS below 1.45 before it can reject for rotation dominance. This accounts for why that gate could not reject these 40 cycles. The median accepted angular sweep was 1.227 rad. Android's native detector and counter also returned 28 and 54 on this zero-step capture. |
| Single step | The only peak-return candidate had amplitude 2.156 m/s², vertical RMS 0.896 m/s², horizontal RMS 1.432 m/s², vertical share 0.281, validation confidence 0.616 and duration 338 ms. The combination of RMS below 0.90 and share below 0.72 triggers the weak-translation gate. Its archived score also fails 0.65. Revision 3 accepts this candidate at 2.277 s from capture start and decides 99 ms after its peak. |
| Backward and sideways walking | Each capture has four primary off-axis rejections and two primary waveform rejections. Backward walking has three primary rotation-dominance rejections. In the full gate diagnostics, each walking capture has eight weak-translation failures, with six backward and five sideways rotation-dominance failures. These counts include co-occurring failures. Without footfall times, the failed checks establish candidate behavior rather than which exact human steps were missed. |

### Signal checks

The following are whole-capture RMS values. The raw accelerometer was gravity-compensated using its latest causal rotation vector (age <100 ms) and compared with the latest causal Android linear acceleration (age <40 ms). The difference is the RMS norm of the device-frame vector difference. This comparison uses unpropagated orientation so the channel differences are visible independently of the selected gyro correction. It includes pre-roll and quiet tails. Motion figures are m/s². Gyro RMS is in rad/s. The production/replay candidate filter uses its existing short gyro propagation and filtered vertical channel.

| Capture | World vertical | World horizontal | Raw minus gravity, norm | Android linear, norm | Vector disagreement | Gyro RMS |
|---|---:|---:|---:|---:|---:|---:|
| Stationary | .179 | .026 | .181 | .238 | .139 | .008 |
| Small shaking | 1.567 | 1.381 | 2.089 | 2.030 | .329 | .803 |
| Natural hand shivering | 1.128 | 1.191 | 1.641 | 1.629 | .385 | 1.379 |
| Gentle repeated shaking | 6.678 | 7.679 | 10.176 | 9.719 | 1.285 | 4.878 |
| Large shaking | 19.811 | 25.614 | 32.381 | 31.622 | 1.465 | 5.872 |
| X-axis rotation | 3.218 | 2.433 | 4.034 | 3.777 | 1.119 | 3.175 |
| Single step | .532 | .801 | .962 | .943 | .205 | .211 |
| Backward walking | .954 | 1.172 | 1.511 | 1.480 | .310 | .463 |
| Sideways walking | .937 | 1.685 | 1.928 | 1.871 | .402 | .451 |

Simple acceleration magnitude and gyro magnitude overlap between several walking and handling cases. Android linear acceleration contains similar movement and is derived by the device. Switching to it would still leave real handset acceleration from rotation. The Android linear sensor remains an existing fallback when the accelerometer is unavailable. Gyro RMS and angular sweep indicate rotation intensity. Neither alone establishes the source of the linear acceleration.

The roughly 3.35 Hz small-shake peak rate motivates testing fast repetition in the vertical waveform. Similarity at a long lag can reflect a multiple of a short period. Revision 3 uses short-lag similarity only alongside same-cycle wrist-motion evidence. It does not use a broad FFT or train a decision tree from these script-level activity labels. A trained tree would need time-labelled candidates from separate people, grips and phones, including hard mixed cases. The current decision rules are inspectable and always use a single pending cycle. [Lag autocorrelation background](https://itl.nist.gov/div898/handbook/eda/section3/eda35c.htm)

## Algorithm and thresholds

The existing adaptive vertical peak–valley generator, orientation-age and sensor-gap policy, and input and duplicate guards are shared. Experimental validation runs only when selected in diagnostics. Gyro matching uses causal timestamps and an extra 40 ms freshness limit for the fit. The derivative `α = (ωₖ−ωₖ₋₁)/(tₖ−tₖ₋₁)` uses successive matched gyro observations spaced 5–60 ms apart. Samples with no valid derivative remain out of the fit. No lookahead or sequence confirmation is required.

Let `R` be the device-to-world attitude and `g = [0,0,9.80665]` m/s². The candidate generator uses vertical `z = (R·a_raw − g)_z` and tracks the horizontal magnitude `h = √(worldX²+worldY²)`. The device-frame linear signal for regression is `a = a_raw − Rᵀ·g`, or the already gravity-compensated Android linear vector when used as fallback. For a fixed lever arm `r` in handset coordinates:

```text
Bₖr = αₖ × r + ωₖ × (ωₖ × r)
G   = Σ wₖ (Bₖ − B̄)ᵀ(Bₖ − B̄)
d   = Σ wₖ (Bₖ − B̄)ᵀ(aₖ − ā)
E   = Σ wₖ ‖aₖ − ā‖²
r̂   = (G + 0.06·tr(G)·I)⁻¹d
fit = clamp((2dᵀr̂ − r̂ᵀGr̂) / E, 0, 1)
```

Weights are sample intervals in seconds. Bars are time-weighted means. The 3×3 system is solved by Cholesky factorization from accumulated sufficient statistics. The fit describes in-window variance explained by the model, with an intercept removed by centering. It is a motion cue and has no independent proof of a fixed wrist pivot. Rotation heading is irrelevant. A rotated coordinate frame changes the components but does not change the model form, vertical reference or horizontal magnitude. [Rigid-body point acceleration](https://mechref.engr.illinois.edu/dyn/rkg.html)

| Stage | Implemented values |
|---|---|
| Shared input and filter | Orientation and gyro ages ≤100 ms. Input gaps over 160 ms reset the active cycle. Vertical smoothing uses a 25 ms time constant. Baseline uses 1.4 s with ±0.7 m/s² limit. |
| Shared adaptive threshold | `T = clamp(max(gait, 1.15 + 2.4·noise), 1.15, 3.10)` in m/s². Gait is 1.60 m/s² before a trusted amplitude is available and 0.46 times that amplitude afterward. Noise uses a 1.5 s time constant during quiet input. The onset, peak and return fractions of the frozen threshold are 0.30, 0.40 and 0.27. |
| Shared waveform checks | Candidate duration ≥215 ms and within the existing 1.4 s lifetime. Valley-to-peak rise 70–850 ms, positive lobe ≥60 ms, lobe balance ≥0.17, vertical RMS 0.42–7 m/s², crest ≤3.3× RMS, amplitude ≥ the frozen adaptive threshold, peak refractory ≥265 ms. Variation ≤2.7. |
| Valid wrist fit | ≥6 paired samples, ≥55% time coverage and centered target energy greater than 0.04 m²/s⁴ times covered duration. Require a finite solution and a lever arm ≤0.30 m for handling classification. |
| Wrist-rotation rejection | Fit ≥0.64 **and** gyro RMS ≥1.2 rad/s **and** integrated angular sweep ≥0.32 rad. Independent translation can lower fit below the gate even when the phone rotates. |
| Short-oscillation rejection | Credible lever estimate and duration ≤350 ms, with either fit ≥0.64 or fit ≥0.50 plus fast correlation ≥0.85. Lag search uses a bounded 850 ms window, nearest causal pairs within 14 ms and ≥8 pairs. Fast lags are 260, 290, 320 and 350 ms. Slow lags of 400, 470, 550 and 620 ms are exported for inspection and do not veto the fast result. |
| Step support | Keep the waveform and reject measured handling above. Replace the fixed minimum vertical-share and weak-translation gates with support from vertical share **or** horizontal RMS backed by a bipolar shape. Score threshold 0.65. Cadence contributes no acceptance credit. |

Define `ramp(x,l,u) = clamp((x−l)/(u−l),0,1)`, `A` amplitude, `T` active amplitude threshold, `b` lobe balance, `q` vertical-energy share, `h` horizontal RMS and `V` variation. The score uses:

```text
strength   = ramp(A/T, 1, 1.9)
shape      = ramp(b, .12, .45)
axis       = max(ramp(q, .10, .65), ramp(h, .4, 1.4) × ramp(b, .12, .30))
compact    = 1 − ramp(V, 2, 2.7)
residual   = 1 − fit if the fit and lever estimate are credible, otherwise 0
confidence = clamp(.48 + .14·strength + .16·shape + .12·axis + .05·compact + .05·residual, 0, 1)
```

These are explicit engineering thresholds reviewed against the development recordings. There is no trained model or calibration of the score as a probability. The same fit threshold and broad motion checks apply to every activity. In development, relaxing waveform constraints as well as the handling gates inflated backward and sideways counts to 10 and 8. The final experiment retains the existing lobe and variation bounds. The overlap between a real step, a simultaneous wrist shake and a translational phone shake still limits what these sensors distinguish.

```mermaid
flowchart TD
    A[Timestamped accelerometer, gyro and rotation vector] --> B[Causal alignment and gravity compensation]
    B --> C[Adaptive vertical peak-valley candidate]
    B --> D[Short vertical history and wrist fit accumulators]
    C --> E{Duration, shape, energy and duplicate checks}
    E -->|Fails| F[Reject and record reason]
    E -->|Passes| G[Score multi-axis translation and wrist consistency]
    D --> G
    G --> H{Wrist-driven handling or low score}
    H -->|Yes| F
    H -->|No| I[Count experimental step]
    I --> J[Diagnostic counters and local export]
    F --> J
```

## Replay comparison

Errors are signed `detected − expected`. In zero-step trials these detections are false steps. The walking captures have only recording-level counts, so per-footfall precision and recall are unavailable.

| Capture | Expected | R1 detected / error | R2 detected / error | R3 detected / error |
|---|---:|---:|---:|---:|
| Stationary | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Small shaking | 0 | 32 / +32 | 26 / +26 | 0 / 0 |
| Natural hand shivering | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Gentle repeated shaking | 0 | 0 / 0 | 1 / +1 | 0 / 0 |
| Large shaking | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| X-axis rotation | 0 | 46 / +46 | 40 / +40 | 5 / +5 |
| Single step | 1 | 0 / −1 | 0 / −1 | 1 / 0 |
| Backward walking | 5 | 6 / +1 | 3 / −2 | 6 / +1 |
| Sideways walking | 5 | 2 / −3 | 2 / −3 | 6 / +1 |
| **Stationary total** | **0** | **78 / +78** | **67 / +67** | **5 / +5** |
| **Walking total** | **11** | **8 / −3** | **5 / −6** | **13 / +2** |

### Primary rejection counts

Each abbreviation names the emitted primary reason. **I** incomplete cycle, **W** waveform order/shape, **D** duration, **O** off-axis, **A** weak amplitude, **U** duplicate impact, **E** acceleration energy/crest, **C** insufficient confidence, **R** rotation-dominant, **T** weak translation, **V** irregular waveform, **S** wrist-driven oscillation.

| Capture | R1 | R2 | R3 |
|---|---|---|---|
| Stationary | — | — | — |
| Small shaking | W2 U3 I2 | W2 R7 D1 U1 I2 | W2 R3 S31 D1 I2 |
| Natural hand shivering | D15 W6 A1 C1 I5 | D15 W6 A1 R1 I5 | D15 W6 A1 V1 I5 |
| Gentle repeated shaking | W5 E7 D32 C11 O1 I1 | W4 E8 D32 C8 U1 R1 O1 I1 | W4 E8 D33 R11 I1 |
| Large shaking | E3 W3 D5 O1 I2 | W3 E3 D5 O1 I2 | W3 E3 D5 V1 I2 |
| X-axis rotation | D17 U12 W8 A1 C5 I2 | D16 U12 R8 W8 A1 V1 C2 I2 | D29 R52 W2 V2 U2 I1 |
| Single step | C1 I2 | T1 I2 | I2 |
| Backward walking | I4 W2 D3 O3 A1 U1 | I4 W2 D4 R3 O4 | I4 W2 D2 S2 V2 U2 |
| Sideways walking | O4 W2 I4 D3 C1 U1 A1 | O4 W2 I4 D3 C1 U1 A1 | V1 I4 D3 U2 W1 A2 |

### Processing time and candidate decision latency

This workstation run used a repeat pass on each file. Processing is cumulative **µs per capture** measured inside each diagnostic motion session, excluding loading, file I/O and UI. Latency is **median/p95 in ms from the detector's candidate peak timestamp to its decision timestamp** over all resolved candidates. Rejections and ended cycles can extend this measure. The optional corpus log also reports acceptance-only latency. Latency against physical foot contact cannot be computed from these files.

| Capture | R1 CPU / median, p95 | R2 CPU / median, p95 | R3 CPU / median, p95 |
|---|---:|---:|---:|
| Stationary | 445 / — | 384 / — | 361 / — |
| Small shaking | 865 / 60, 99 | 502 / 60, 99 | 1161 / 60, 99 |
| Natural hand shivering | 1454 / 40, 418 | 658 / 40, 418 | 952 / 40, 418 |
| Gentle repeated shaking | 2273 / 60, 159 | 1516 / 60, 139 | 1602 / 60, 139 |
| Large shaking | 494 / 60, 99 | 353 / 60, 99 | 292 / 60, 99 |
| X-axis rotation | 1888 / 60, 219 | 1327 / 60, 219 | 2303 / 60, 219 |
| Single step | 298 / 99, 418 | 185 / 99, 418 | 332 / 99, 418 |
| Backward walking | 5636 / 80, 219 | 4153 / 80, 219 | 2259 / 80, 219 |
| Sideways walking | 578 / 60, 418 | 384 / 60, 418 | 682 / 60, 418 |

R3 acceptance-only median/p95 were **99/99 ms** for the isolated step, **60/159 ms** for backward walking, **60/239 ms** for sideways walking and **60/119 ms** for the five false accepts during X-axis rotation. The fixed typed-array payload per R3 classifier is 1288 bytes, plus Dart object/scalar overhead and the existing bounded orientation and gyro histories. Per-sample work is constant, with time-weighted sums updated only when a usable candidate is open. Candidate validation uses a constant-size solve and, when indicated, at most eight two-pointer scans of a 64-sample history. Live System Test preview retains counters and the latest decision. Full trial capture/export is bounded by the existing diagnostic limits. On-device CPU, heap, power and UI frame timing require hardware profiling.

## App integration and field acceptance

- Open **Developer Tools → Step Test**. Enable **Algorithm Comparison** and **Include experimental Revision 3**. Select an activity, tap **Start**, wait for the countdown, then perform one labelled trial. Enter the manual count and any separately measured footfall offsets. Stop the trial, then use **Export** and **Export comparison CSV** beside the saved recording. The same list offers **Replay**. Card H and the comparison CSV show Revision 3 results, including wrist-fit evidence.
- **System Test** → enable **Preview experimental Revision 3** to compare a separate diagnostic detector on the same IMU stream. Start a recording to reset the preview for its capture. The CSV labels experimental decisions and settings separately. Toggling the preview does not alter the production detector, PDR, fusion, position marker, navigation, BLE, map or beacon configuration.
- Platform acceptance still needs independent, contact-timestamped recordings for stationary controls, X/Y/Z and mixed rotation, single/double steps, all walking speeds, backward/sideways gait and simultaneous shaking or rotation. Cover several handsets, holds and people, including cases with missing/stale gyro. Report matched precision/recall, false steps per stationary minute, missed steps, overcounts and timing. Freeze the evaluated settings before the hold-out run. Keep Revision 2 in production until field checks support a change.
- Wrist fit can explain coincident true walking acceleration and can miss handling where the wrist lever changes, phone translation dominates, or orientation/gyro pairing is poor. A fast candidate can overlap vigorous true walking. The classifier still requires a vertical candidate, so an almost purely lateral step may not open one. Those limitations matter more than matching the nine development counts.

## Source and verification

- Engine: `lib/engine/motion/{revision3_step_classifier,step_detector,step_motion_session}.dart`.
- Diagnostic and export integration: `lib/app/{step_trial_analysis,step_test_controller,step_comparison_export,fusion_controller}.dart`, `lib/infrastructure/motion/positioning_trace.dart`, and `lib/presentation/developer/{step_test_page,sensor_fusion_page}.dart`.
- Tests: `test/app/{revision3_field_corpus_test,fusion_controller_test}.dart` and `test/engine/motion/revision3_step_classifier_test.dart`.
- Verification: full `flutter analyze` exit 0 with no issues, `flutter test` exit 0 with 212 passed including both actual-device replay tests, and `flutter build apk --debug` exit 0. Flutter 3.47.5 / Dart 3.13.4. The debug APK is `build/app/outputs/flutter-apk/app-debug.apk`. No Android device or emulator was connected for independent qualification.
