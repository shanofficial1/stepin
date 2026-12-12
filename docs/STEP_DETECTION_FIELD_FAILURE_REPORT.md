# WAY step detection field failure

11 December 2026 · Android physical trial reported by Shan · Revision 2

## Physical results

Shan tested Revision 2 on an Android phone and reported the counts below. The source recording, exact build identifier, phone model, grip, trial durations and sensor availability were not supplied. The app's production detector failed field acceptance. The results describe this set of phone trials.

| Activity | Genuine steps | Accepted steps | Result |
|---|---:|---:|---|
| Small stationary hand shaking | 0 | 6 | Fail |
| Natural hand shivering | 0 | 1 | Fail |
| Gentle repeated shaking | 0 | 2 | Fail |
| Large stationary shaking | 0 | 5 | Fail |
| Stationary X-axis rotation | 0 | 0 | Pass |
| Stationary Y-axis rotation | 0 | 0 | Pass |
| Stationary Z-axis rotation | 0 | 0 | Pass |
| Single genuine step | 1 | 0 | Fail |
| Two genuine steps | 2 | 0 | Fail |
| Slow walking | 10 | 5 | Fail |
| Normal walking | 10 | 5 | Fail |
| Walking while shaking | 10 | 1 | Fail |
| Walking while rotating | 10 | 1 | Fail |
| Backward walking | 10 | 0 | Fail |
| Sideways walking | 10 | 0 | Fail |

**3 of 15 cases passed.** The stationary trials produced 14 false accepted steps. Walking trials produced 12 counts for 63 actual steps, a **19.05% count ratio** and **80.95% undercount**. The count deficit is 51. Without matching individual timestamps, precision, recall and the number of false accepts during walking are unknown. The X/Y/Z rotation trials each counted zero. Keep those cases in the regression set.

The previous 197 passing tests and the synthetic 32/32 walking replay are software regression evidence. The 0.5 m field positioning target remains unverified. A new debug APK in this work adds diagnostics and preserves the Revision 2 production rules.

## Current algorithm and source findings

**Causal Adaptive Peak–Valley Detection with Gyro-Propagated Orientation and Rotation-Aware Multi-Feature Cycle Validation.** Raw accelerometer is preferred. A causal, timestamp-bounded join provides device orientation and optional angular rate. The detector filters world vertical acceleration, opens a candidate at an excursion, closes it after a positive peak and return, and applies ordered duration, waveform, energy, handling and confidence criteria. Accepted peaks provide step timestamps. [Complete source inventory and equations](CHATGPT_REVIEW_REPORT.md#c-implemented-algorithm-inventory)

| Stage | Confirmed behavior in source | Evidence needed to diagnose the physical trial |
|---|---|---|
| 1. Acquisition | `ForegroundMotionSensors.kt` registers Android accelerometer, linear acceleration, gyro and rotation vector at a requested 20 ms interval. Sensor capability, registration success, actual delivery interval and phone pose are distinct. `MainActivity` gates acquisition on activity and window focus. Display-off retires the session | Compare available/streaming state to raw counts and per-sensor timestamp gaps. Recheck with the display on, app foregrounded and permission dialog closed |
| 2. Batching | Native callbacks are batched after 40 ms or at 64 rows. `MotionBatch.inTimestampOrder` sorts in-batch inversions. It sends rotation, then gyro, before acceleration at equal stamps. At a trial stop a late batch may fall outside the capture | Compare callback arrival and batch publication with the sensor stamp, look for burst delays or missing tail. Retain a rest period before Stop |
| 3. Synchronization | Causal join selects the latest already received rotation/gyro whose stamp is no later than acceleration. There is no cross-batch reorder or future interpolation. `MotionProcessor.accept` drops duplicate/out-of-order stamps per sensor. The shared stream can fan out to isolated test consumers, while each comparison run receives the identical ordered raw stream | Compare the stamp of each missing or stale selected orientation with raw events already published at that point. Compare batch inversions and input drop reasons |
| 4. Orientation checks | Production configures motion only when a selected acceleration source and rotation-vector registration are available. In `StepMotionSession.add`, orientation age above 100 ms makes the sample unusable. An unusable sample or a usable-sample gap beyond 160 ms breaks pending state. The next usable sequence must prime before filtering resumes. The standalone Comparison mode can still record raw motion and native references without usable orientation | Look for invalid quaternion rows, missing/stale orientation, usable gaps, priming or sensor-gap rejections before counting candidate failures |
| 5. Gravity compensation | `MotionProcessor.verticalAcceleration` normalizes the Android device-to-world quaternion, optionally advances it with up to 40 ms of causal gyro support, rotates the vector, and subtracts 9.80665 m/s² once from raw world Z. Android linear acceleration fallback already excludes gravity. The production sanity checks cover invalid and excessive inputs. Synthetic constant-rate rotation rejects on X/Y/Z and combination axes | Compare raw magnitude, Android linear acceleration, world XYZ and orientation age during the stationary pre-roll. Quantify residual gravity after a tilt and use profile D on the same recording. Waist/hand placement can change true phone acceleration |
| 6. Signal smoothing | `StepDetector.add` uses a 25 ms causal smoother and 1.4 s clipped baseline subtraction. A quiet-noise estimate and trusted gait can raise the minimum amplitude criterion within 1.15–3.10 m/s². Short low-amplitude contacts can attenuate below onset. Source and axis selection remain the same for every custom variant | Plot raw/world vertical, filtered vertical and frozen/active amplitude threshold over each independently marked contact. Compute time-above-onset and amplitude attenuation |
| 7. Generation | A cycle opens at the first `|filteredZ| ≥ 0.30 × activeThreshold` after priming. The initial threshold is 1.6 m/s², making initial onset 0.48 m/s². If the signal never crosses the threshold, there is no candidate and no rejection reason | For every missed annotated contact, look for an aligned filtered sample and a candidate ID in its neighborhood. Distinguish input loss, priming and below-onset cases |
| 8. Closure | Once positive peak ≥0.40×threshold, the first sample ≤0.27×peak closes the cycle. A positive-first waveform can close before a useful negative lobe. A slow or interrupted signal can reach the 200 ms quiet or 1.4 s maximum timeout. Trial end can reject an open candidate | Compare onset, peak, valley, and closure timestamps with the annotated contact. Check positive duration, order and closures by kind |
| 9. Validation | Closed cycles are checked for ≥215 ms duration, adequate amplitude, 70–850 ms valley-to-peak rise, ≥60 ms positive lobe, lobe balance ≥0.17, RMS 0.42–7.0 m/s², crest ≤3.3, and vertical energy share ≥0.23. Revision 2 additionally gates rotation-dominant, weak-translation and high-variation cycles | Compare B against C and the single-feature ablations. Inspect all simultaneous misses, since bypassing one gate may still leave another failing. Weaker/lateral motion may overlap some gates, while strong vertical handset shaking can pass them |
| 10. Confidence | `_validate` scores amplitude, lobe balance and vertical share, with a possible cadence bonus and gyroscope penalty. The minimum score is 0.65. Gyro coverage below 55% receives the missing-gyro penalty. Cadence is optional, so isolated movement has a valid acceptance path with less supporting evidence | Compare score and coverage on the first or only cycle, and measure the change when omitting just the confidence gate or the gyro penalty. Physiological step confidence is not calibrated by this score |
| 11. Duplicate prevention | Peak time must be at least 265 ms after the previously accepted peak. Sensor timestamps are independently deduplicated. Neither check is disabled by comparisons | Check prior accepted peak and candidate onset. Close events can be real quick steps or two fragments of one motion. Use independent timestamps to distinguish |
| 12. Counting and delivery | `StepDetector._resolve` clears one candidate and increments accepted or rejected once. Step Test has its own session. `FusionController._onMotion` invokes `_predict` for accepted production outcomes only. Directional ambiguity and PDR initialization occur downstream of counting | Compare revision B decisions with detector totals. The reported backward and sideways Step Test misses cannot be explained by PDR's separate direction model |

### Confirmed constraints and probable failure modes

- A ground-truth gait can produce zero candidates. No analysis based only on rejected windows can quantify that loss. The processed frame export now includes aligned, priming, filtered and invalid samples outside candidate windows.
- The test fixtures impose the negative-before-positive phase that the detector prefers. On a handset, grip, gait, device tilt, start phase and filtering can reverse or split visible lobes. A positive-first pattern can trigger the return rule too soon. Whether this explains Shan's isolated misses is unresolved.
- Large shaking has no maximum peak-to-valley rejection gate at 3.1 m/s². That setting caps the adaptive minimum. A vigorous shake can still have RMS ≤7.0, with an acceptable crest, duration and energy share. Existing weak-motion and rotation checks also allow strong vertical translation to pass. The five large-shake accepts require actual candidate features to distinguish this from state fragmentation or calibration effects.
- Orientation normalization and single gravity subtraction are confirmed in source and analytic tests. Android alignment behavior in the reported trials is unknown. Delayed/lost rotation callbacks can leave acceleration unaligned or inject gravity residuals. Wrist translation can create genuine phone motion while feet stay fixed even with perfect alignment.
- The state and amplitude histories adapt only from qualifying data. Running a different ablation changes accepted history and can affect later candidate thresholds, duplicate suppression or cadence. Treat its trial-wide count difference as the effect of changing the algorithm, then compare individual windows to identify particular gates.
- The standalone trial has no knowledge of BLE, walking direction, target room or fused marker. Real backward/sideways walking can pass or fail the same inertial conditions as forward movement. Zero field counts for those activities require inspecting the signal and decisions.

## Detection funnel and rejection statistics

**Developer Tools → Step Test → Detection funnel** shows raw accelerometer arrivals, selected accelerometer/linear inputs, valid aligned samples, invalid/alignment-stage discards, missing or stale orientation, missing/stale or invalid gyro, maximum observed per-sensor gap, priming, gap resets, filtered samples, candidate generation and resolutions. Candidate counts satisfy `generated = accepted + rejected + pending`. The resolution breakdown separates peak return, maximum duration, quiet timeout, sensor interruption and end-of-trial rejection. Raw drop counters and bounded examples distinguish trial-boundary rows, unavailable streams, future-to-batch stamps and malformed values. Counts indicate software observations after Android delivery. Native drops before callback and measurement quality remain inference questions.

The primary rejection histogram preserves the production rule order. For candidates that reach peak return, the diagnostic evaluates all defined gates, retaining failures for amplitude, minimum duration, valley order/rise time, positive duration, lobe balance, vertical RMS bounds, crest factor, energy share, rotation dominance, weak translation, variation, confidence and duplicate suppression. One candidate can contribute to several feature bins. The selected ablation may bypass its condition while still reporting that condition in the feature histogram. Sensor-gap, timeout and trial-end candidates carry their termination reason. Their unfinished waveforms do not receive a hypothetical confidence score.

There are **no measured Android rejection-reason frequencies yet**. The field table contains accepted counts only. One deterministic diagnostic test closes a positive-first waveform with multiple coincident gate failures and verifies that the primary duration result is identical in production and diagnostic mode.

## Algorithm Comparison mode

| Profile | Implementation and evidence |
|---|---|
| A | **Revision 1 causal adaptive peak–valley detection with gyroscope-assisted cycle validation.** Uses historical thresholds and historical horizontal magnitude projection, with no gyro propagation or Revision 2 handling validation. The original was checked against repository revision `74c6834` |
| B | **Revision 2 causal adaptive peak–valley detection with gyro-propagated orientation and rotation-aware multi-feature cycle validation.** Production-equivalent rules plus diagnostic instrumentation |
| C | **Revision 2 with handling validation disabled.** Leaves gyro propagation, baseline multi-feature guards and gyro-assisted confidence active. Omits rotation dominance, weak translation and excessive waveform variation constraints as a group |
| D | **Revision 2 with gyro propagation disabled.** Still uses the causal quaternion, gyro input and handling gates |
| E | **Android `TYPE_STEP_DETECTOR`.** Live, timestamped `1` events captured while trial collection is enabled on supported devices. Saved events are displayed during replay solely as recorded reference data |
| F | **Android `TYPE_STEP_COUNTER` trial delta.** Last cumulative reading minus a known pre-trial cumulative baseline. A missing baseline, unavailable sensor or a counter decrease leaves the delta unavailable. The cumulative signal cannot supply individual step latency |
| G | **Optional single-feature Revision 2 ablation.** One chosen change at a time, from the dropdown. This runs only on the isolated diagnostic copy |

The custom profiles receive identical eligible raw rows in the recorded delivery order. Each has independent detector state. Native sensors use an opt-in, foreground-only Android listener separate from the shared IMU subscription. Android 10 and newer require **Physical activity** permission for these sensors. A denied permission, missing sensor or registration failure is visible. Starting or replaying a comparison does not route any experimental outcome to production PDR, fusion or the marker. [Android motion-sensor documentation](https://developer.android.com/develop/sensors-and-location/sensors/sensors_motion)

Each custom row includes accepted/candidate/rejected counts, independent manual count error, sensor availability, rejection distributions and measured session-processing microseconds. The timer excludes file I/O and UI. These numbers include diagnostic session feature processing. Native hardware processing cost and native candidate counts are unavailable to the app. When supplied, annotated contacts are joined one-to-one to the nearest eligible custom peak or native detector event within ±200 ms. Report the number matched together with median/p95 contact-to-decision latency for custom runs or contact-to-Android-callback latency for E. Native cumulative readings can arrive up to about 10 seconds later, according to Android documentation. [Android latency and sensor semantics](https://developer.android.com/reference/android/hardware/Sensor)

### Ablation interpretation

| Dropdown option | Change made during the diagnostic run |
|---|---|
| Fixed initial amplitude threshold | Hold the adaptive threshold at the initial value. Compare streaks, opening frequency and contact neighborhoods against B |
| Skip amplitude validation gate | Keep onset and peak-return thresholds, bypass only the closed-cycle peak-to-valley amplitude validation. The frame trace shows how many contacts failed to open at all |
| Skip minimum cycle duration gate | Test minimum duration independently, retaining the upper timeout to cap candidate state |
| Skip valley-to-peak order/rise-time gate | Isolate the valley-first ordering and rise window. Positive duration and lobe balance remain checked |
| Skip lobe balance gate | Preserve lobe timing and both RMS checks |
| Skip vertical energy share gate | Test the hard off-axis gate. Vertical share remains a feature of the confidence formula and handling checks |
| Remove gyro confidence penalty | Remove both present-gyro and missing-gyro score penalties. Leave motion alignment and conditional rotation-dominance rule active |
| Skip rotation dominance, weak translation, or waveform variation | Bypass only the selected Revision 2 handling rule |
| Skip minimum confidence gate | Compute and log the score, allow otherwise passing cycles despite a low score. Adaptation retains the original trusted-score check |
| Disable gyro propagation | Uses causal orientation without the short extrapolation, like profile D |
| Double orientation and gyro age limits | Probe 200 ms pairing versus 100 ms. Retain chronology, the 160 ms input-gap guard and the short gyro projection window |

Keep invalid-input, chronology and duplicate checks in every run. Evaluate an ablation on matched stationary and walking trials before inferring a useful change. Longer age windows may improve coverage while worsening gravity attribution. Soft scoring can be evaluated offline from the recorded features after preserving the input and duplicate gates and ensuring each annotated contact's candidate path is observable.

## Physical collection and replay

1. Install the updated debug APK on the same phone. Open the map menu → **Developer Tools → Step Test**. Enable **Algorithm Comparison**. Tap **Allow Android step sensors** and grant **Physical activity** if Android prompts. If unavailable or denied, A–D and the optional custom ablation still work.
2. Select one activity. Keep the location, hand and phone orientation fixed for matched comparisons and note their values separately. Enter the actual manually counted steps. For prescribed trials, enter the planned count early and correct it before stopping if the trial differs. Select **None** for the first set of captures.
3. Tap **Start**. Remain still during the visible **3-second countdown**. The native counter can obtain its initial cumulative baseline during this period. Wait for **Recording**, then keep a short quiet pre-roll before the movement. Use that cue to align an independent video or observer's timestamps.
4. Perform one activity per recording. For stationary tests keep feet still. Take one isolated step or two and stop in the corresponding trials. For walking, count actual footfalls independently. Repeat the 15 listed conditions and collect additional stationary and fast-walking controls. With the same grip, repeat left/right or forward/backward conditions before changing phone angles. Use enough short repeats that every capture fits the 60 s and 15,000 IMU-row limits.
5. Stand still for a tail after the movement. Allow **at least 10 seconds** when evaluating the native cumulative counter. Enter the manually verified count before **Stop**. If contact times are available, enter comma-separated footfall offsets in milliseconds from **Recording**. Leave that field empty if there is no independent timing. With unknown timing, the UI displays count error and leaves contact latency unavailable.
6. Under **Saved recordings**, use the **download icon** to export the original JSONL and the **table icon** to export the comparison CSV. Choose a local folder in Android's file picker. Record the activity, grip/orientation, actual count, device/build and any interruptions alongside the files. Export from every failed condition and all three successful axis-rotation controls. Also send sampled successful walking trials if available. 
7. To replay, enable **Algorithm Comparison**, choose the ablation and press the **play icon** beside the recording. Then open **Detection funnel** and each result card. Change one ablation and replay the same file. Optional corrections to footfall offsets apply to that specific saved recording. Enter these after opening the recording. The CSV uses the selected ablation and retains E/F readings captured during the original live trial, if present.

**Files:** JSONL timing schema 2 includes each sensor's measurement stamp, native callback-entry elapsed stamp, batch publication stamp, and raw components. Accelerometer, Android linear acceleration if present, gyro and rotation vector are included. The footer stores actual count/optional footfalls, phone model/API/version, live funnel, bounded drop examples, detector revisions/settings, closures and candidate features per run, B's processed frame series, and original Android native events. Processed frames carry world XYZ, orientation age, matched gyro age, filtered vertical, active threshold and candidate ID even through intervals with no candidate. Earlier schema 1 JSONL data remain readable, with missing fields unavailable.

**CSV:** Sort by `timestamp_nanos` when investigating event time and keep row order when reproducing inter-batch delivery effects. Join `imu_raw` and `imu_processed` by timestamp and selected sensor. Consult `algorithm_summary`, `step_decision`, `native_step_reference` and optional `ground_truth_footfall` rows. Distinguish `sensor_arrival_nanos` from `batch_publish_nanos`. Use the candidate onset/peak/valley/decision columns plus `applicableFailures` to reconstruct which events were observed. A blank cell is unavailable or inapplicable. Custom replay operates on the recorded eligible rows. The original live funnel records rejected ingress separately.

**Replay direct from exported Android files** on Windows:

```powershell
$env:WAY_ANDROID_REPLAY_DIR = 'N:\path\to\labelled-android-recordings'
flutter test test/app/recorded_android_step_replay_test.dart --reporter expanded
```

The optional test reads labelled JSONL as-is with `MotionTrialStore.readExportFile`, compares same-revision B decisions when the live footer is available, reports A–F counts and checks accounting. It deliberately imposes no tuned field-accuracy assertions. The supplied workspace has no such corpus yet.

## Why synthetic 32/32 did not transfer

The original synthetic fixture generates a clean negative-then-positive sinusoid at 50 Hz with a tiny deterministic 0.035 m/s² perturbation, mostly fixed 2.8 m/s² vertical magnitude, smooth horizontal energy, and a small gyro rate. Synthetic contact times follow the pulse phase. Its main metric feeds already-aligned features directly to `StepDetector`, bypassing native registration, callback scheduling, batching, quaternion validity and sensor pairing. It includes slow/fast timing, a single step and a double step. Most slow periods retain the same large clean amplitude. The light-step, tremor and rotation tests are separate constructed cases. Backward and sideways gait use the same vertical waveform with different horizontal magnitude. Synthetic rotation and shake are controlled pulses, constant angular rates or a deliberately identical waveform. They do not represent wrist impacts and real mixed-grip cadence changes sufficiently.

The synthetic data cover exact quaternion alignment and specific timing/drop patterns, and remain appropriate for mathematical and lifecycle regression tests. A handset's actual phase, sample noise, step placement, sensor vendor filters, delays and balance can differ. Keep synthetic and recorded-Android corpora separate. Independently record failure cases plus successful movements, retain hold-out users/phones, and avoid adjacent-sample train/test leakage.

## Alternative algorithms and decision criteria

| Approach | Potential advantage and primary limitation | Approximate cost and data needed |
|---|---|---|
| Adaptive peak–valley with softer feature confidence | Keeps causal and explainable isolated-step decisions. Replacing some hard gates with a jointly scored decision may improve recall. A vertical shake can still mimic gait. Test score separation at fixed stationary FP rate before changing production | O(1) per sample with rolling features. Requires labelled positive and negative recordings for score calibration and held-out validation |
| Pearson walking-template correlation | Normalizes amplitude offset and scale, helping compare light steps. A single candidate can be scored. Phase, speed, pose variation and shake with similar shape can defeat correlation | O(M) per M-sample template comparison. Needs separate walking templates, handling examples, time normalization and device tests |
| Banded dynamic time warping | Fits different step durations and isolated windows. The flexibility can also fit some cyclic shakes. Relies on good segmentation and template diversity | O(Mw) time with band width w and O(M) or O(w) working space. Needs labelled walking and stationary comparison windows |
| Short-window spectrum | May distinguish sustained higher-frequency shiver from gait. A short window limits frequency resolution and can lose isolated/transient evidence | FFT O(M log M) work and O(M) window memory. Compare only with measured sampling intervals and label time-domain failure cases |
| Android native detector/counter | Useful device-provided comparator with no app-supplied training set. Algorithms and device availability differ. Cumulative delay and unsupported/granted-permission cases limit use | Internal device cost is opaque. Measure callbacks, battery and recall on matched handset trials. Only E provides timestamped contacts |
| Small decision tree | Interpretable interactions among RMS, shape and angular measures. Fitted splits can overfit one phone, pose or subject | O(depth) runtime, bounded state. Needs independently labelled candidates and representative no-candidate losses across phones |
| Small random forest | May improve generalization of valuable interactions. Additional CPU/model size and harder failure explanations | O(trees × depth). Needs a larger independently labelled corpus, held-out sessions, and an on-device latency/power baseline |

No new classifier replaces the production detector. Temporal consistency can serve as optional evidence. Keep isolated single and double steps in every acceptance set and avoid mandatory multi-step confirmation. A first offline comparison can score labelled B windows, look at the stationary false steps per minute vs matched recall curve, and test whether soft penalties improve both. Add an alternate candidate generator only if the funnel shows that losses occur before validation. A candidate-only classifier cannot recover contacts that never enter its input.

## Changes and verification

| Layer | Changes |
|---|---|
| Engine instrumentation | `lib/engine/motion/{step_detector,step_detector_config,step_motion_session,motion_processor}.dart` adds optional detailed gate evaluation, input/closure classification, Rev 1 compatibility, timing fields and a diagnostic-only ablation input |
| Test capture and replay | `lib/app/{step_test_controller,step_trial_analysis,step_comparison_export}.dart` handles shared input, countdown, summaries, bounded capture, playback and CSV generation. `lib/presentation/developer/step_test_page.dart` exposes the controls, funnel and comparison cards |
| File format and platform | `lib/infrastructure/motion/{motion_trial_store,android_motion_source,native_step_source,positioning_trace}.dart`, Android `ForegroundMotionSensors.kt`, `NativeStepReferences.kt`, `MainActivity.kt` and the manifest carry timing, compatibility, native references and permission handling |
| Tests | `test/app/{step_test_controller_test,step_trial_analysis_test,recorded_android_step_replay_test}.dart`, `test/infrastructure/motion/motion_trial_store_test.dart` and `test/presentation/step_test_page_test.dart` cover acquisition, comparison isolation, counters, explanation parity, CSV and replay. Existing PDR/fusion/navigation tests still cover production isolation and accepted-only delivery |

| Check | Result on this workstation |
|---|---|
| Baseline `flutter test --no-pub` | Exit 0, all 197 pre-investigation tests passed |
| `dart format` | Exit 0 on the changed Dart sources and tests |
| `flutter analyze` | Exit 0, no issues |
| `flutter test` | Exit 0, 205 passed, one labelled-device replay skipped because no recording directory was supplied |
| `flutter build apk --debug` | Exit 0, final Gradle assembly 8.6 s. Output `build/app/outputs/flutter-apk/app-debug.apk` |
| APK manifest and device inventory | `aapt` confirmed `com.way.indoornav.way`, min SDK 24, target SDK 36 and the declaration of `ACTIVITY_RECOGNITION`. `flutter devices`, `flutter emulators` and `adb devices -l` found no Android target |

Flutter 3.47.5 and Dart 3.13.4 on Windows. The final synthetic replay still matched 32 of 32 reference steps in its constructed cases. Real Android permission behavior, cumulative baselines, raw replay causality, step rates and hardware performance require the labelled phone captures and device checks described above.

## Next physical evidence

- Prioritize **stationary large/small shaking, genuine single and two steps, sideways/backward, walking with rotation**, and the **successful X/Y/Z rotation controls**. Collect two or more repeats per condition on the same handset first. Record a known count and optional independent footfall times. Send both JSONL and comparison CSV for each.
- For each missed contact, classify it as no usable acceleration, filtered below onset, candidate pending/timeout/interrupt, candidate rejected, or accepted but mismatched in time. Compare aligned sample availability, threshold, candidate phase and coincident failure reasons across A–D and at most one change per ablation.
- For each stationary acceptance, inspect vertical RMS/crest, duration, amplitude and gyro coupling, then review the same interval in A–D. Derive the stationary FP rate from elapsed rest and activity periods with independent labels.
- Benchmark a proposed change on held-out trials with matched step recall, false steps per stationary minute, isolated-step recall, latency and verified rotation rejection. Advance a candidate to production only after comparing against the current revision on independently labelled device data.
