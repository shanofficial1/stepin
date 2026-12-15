# WAY technical review

The production fusion update applies resolved step displacement from calibrated heading or fresh BLE direction and exposes independent detector, PDR and BLE filter settings. [Cause of the held marker, implementation and tests](STEP_POSITION_INTEGRATION.md)

BLE ranges above the usable limit are now excluded before distance smoothing or positioning. Both B1 fixed profiles reproduce a 200–240 m extrapolation at weak RSSI. WAY also supports an independent **Manual Calibration** profile and two-point entry. [Root cause, calibration workflow and verification](DISTANCE_CALIBRATION.md#investigation-of-200240-m-estimates)

The current build separates the three-second startup marker window from BLE acquisition and adds map visibility, calibrated phone heading and a production Positioning Monitor. The fingerprint tool's capture, reference format, matching score and repeatable field procedure are documented with the new controls. [Fingerprint and positioning diagnostics](FINGERPRINT_AND_POSITIONING_MONITOR.md)

## Selectable distance calibration

The map's **Settings → Distance Calibration** now selects one of three profiles for all live distance and positioning modules. Original Experimental is the initial default. Corrected Graph preserves the screenshot-derived metrics separately from the uncertainty used by fusion. The in-app measurement tool saves individual fits in app-private storage. [Parameters, switching behavior and measurement procedure](DISTANCE_CALIBRATION.md)

## 13 December submission build

The submission build adds the relaxed navigation detector with Revision 2 fallback, bounded per-beacon RSSI conditioning, multi-beacon direction checks and a durable last-position snapshot with fresh BLE relocalization. The original technical review below records earlier detector and positioning phases. [Current algorithms, settings and field checklist](SUBMISSION_BUILD.md)

11 December 2026 · Flutter Android · `com.way.indoornav.way`

## Field acceptance update

Shan's subsequent Revision 2 phone test passed **3 of 15** activities. Stationary shaking trials produced **14 false accepted steps**, while genuine walking produced **12 counts for 63 actual steps**, a **19.05% count ratio**. X/Y/Z stationary rotation each counted zero. Single steps, two-step trials, backward and sideways walking counted zero. Revision 2 failed field acceptance. The 197-test and 32/32 synthetic results below are historical software checks.

The subsequent investigation adds a detection funnel, complete applicable failure statistics for closed candidates, comparison of four custom profiles and available Android native references, and reproducible capture/replay. It preserves production step rules. The [field failure report](STEP_DETECTION_FIELD_FAILURE_REPORT.md) contains the complete physical results, source-stage analysis, phone procedure and evidence still needed.

The nine later Android captures reproduced all archived Revision 2 decisions in replay. On those development captures, experimental Revision 3 reduced stationary false accepts from 67 to 5 and detected the isolated step. It counted six in each five-step backward and sideways trial. Revision 3 is available in Step Test and System Test diagnostics. Field acceptance still requires independent trials. [Revision 3 design and results](STEP_DETECTION_REVISION_3_REPORT.md)

## A. Current project status

WAY estimates position along a single 19.2 m corridor and draws it on an offline first-floor plan. The application includes configuration parsing, foreground BLE, per-beacon RSSI processing, direct RSSI localization, orientation-aware motion, step counting, PDR, scalar fusion, a distinct map rendering layer, room search and corridor guidance. This review extends phase 9's original map and destination handling and phase 10's local diagnostics. Phase 11 device profiling and field acceptance are open. Active position is retained in memory across a foreground pause as a visibly held fix. Process-death position snapshots and restoration are still pending.

| Layer | Main source | Status |
|---|---|---|
| Bootstrap and configuration | `lib/main.dart`, `lib/app/way_app.dart`, `lib/config/{bundled_site_config,site_config_parser,floor_plan_export,site_config}.dart` | Implemented for the first-floor bundle and the legacy generic site format |
| Android acquisition | `android/app/src/main/kotlin/com/way/indoornav/way/{MainActivity,ForegroundBleScanner,ForegroundMotionSensors}.kt`, `lib/infrastructure/{ble,motion}/` | Implemented. Device-specific timing, availability and permission behavior require field checks |
| Localization and PDR | `lib/app/{ble_scan_controller,corridor_position_controller,fusion_controller}.dart`, `lib/engine/{rssi,localization,motion,pdr,fusion}/` | Implemented. Handset and deployment accuracy pending |
| Map and navigation | `lib/presentation/map/`, `lib/app/navigation_controller.dart`, `lib/engine/navigation/` | Implemented for a straight segment. Paths and room entrances require confirmation |
| Diagnostics and persistence | `lib/presentation/developer/`, `lib/infrastructure/motion/`, `lib/infrastructure/floor_plan_reference_store.dart`, Android `MotionTrialFiles.kt` | Implemented local capture, CSV export and map reference persistence. Android picker needs a physical smoke test |

Deployment uses `assets/maps/map.json`, the original `assets/maps/map.svg`, and `assets/config/beacon_config.json` (deployment version 1). Step settings live in `lib/engine/motion/step_detector_config.dart`. Other algorithm settings are defined alongside their services. Tests under `test/fixtures/` generate synthetic data. No real recordings, installation offsets or validated per-beacon fits were available in the workspace for this review.

## B. Map and beacon configuration

The external deployment notation is (cross-corridor X, longitudinal Y), with B1, B2 and B3 at (0, 0), (0, 9.6) and (0, 19.2) m. WAY's established internal `SitePoint` notation uses `(x: s, y: lateral)` on this floor. The parser maps the JSON scalar `positionMeters` to that internal longitudinal axis and retains support for arbitrary planar position objects and any number of beacons.

| Beacon | Longitudinal reference | MAC | Provisional A at 1 m, n, RMSE, R² |
|---|---:|---|---|
| B1 | 0.0 m | `30:76:F5:60:21:9A` | −59 dBm, 2.1, 3.2 dB, 0.96 |
| B2 | 9.6 m | `8C:94:DF:61:40:92` | −62 dBm, 2.4, 4.1 dB, 0.93 |
| B3 | 19.2 m | `68:09:47:77:10:DE` | −57 dBm, 1.9, 2.8 dB, 0.97 |

Beacon heights and mounting offsets are unknown. Zero lateral offset is the model projection for a longitudinal reference. The scanner labels these fits provisional and exposes unavailable measured ranges. Each model retains its individual parameters. Calibration fitting for beacons stays in the external experimental workflow.

**Geometry.** The SVG viewBox is `0 0 15300 24700` in millimetres. Roomino's origin is (−6500, 102700) mm, so `SVG = Roomino − origin`. For a viewport with a nonzero viewBox, local drawing coordinates then subtract the viewBox minimum. The export contains nine room polygons, 19 source walls, three filled wall polygons, six source openings, 12 leaf polygons and an empty navigation graph. The renderer loads the original SVG with a uniform scale and a rotation. Neither asset was edited.

**Corridor inference and discrepancy.** `parseBuildingSite` calls `_inferCorridor` once. It selects a unique narrow pair of long, nearly vertical source walls, interpolates both X coordinates at the shared Y limits, averages them and checks the resulting line against filled walls. The engineering eligibility bands are vertical run ≥75% of the model length, slope `|dx/dy|≤0.05`, and side-wall separation 450–3500 mm at both common limits. This found walls `wall_fny69hw1cj` and `wall_cry561ctmh` with spans 18.389 m and 20.143 m. The common centreline runs from approximately (6152.61, 5924.50) to (6185.30, 24313.90) SVG mm and is 18.389 m long, about 0.811 m shorter than 19.2 m. It supplies a preview. The geometry gives no unique beacon endpoint pair. For example, the MSc II opening lies above the common span. Verify both beacon references on site before saving the suggested span.

**Placement.** For verified SVG endpoints A and B, `P(s)=A+(s/19.2)(B−A)`. B2 is at `P(9.6)`. Room accesses use the inverse longitudinal projection, `s=19.2·((P−A)·(B−A))/||B−A||²`. Transverse mapping uses 1000 SVG mm/m and the existing signed normal. Visual placement accepts a positive, top-to-bottom, wall-clear span within 10% of the configured corridor length and reports differences above 1 mm. This 10% is an engineering guard for taps, with independent field verification required. Strict surveyed alignment retains the 1 mm agreement check. Interpolation adjusts the placement of overlay objects, while the original plan, its aspect ratio and the 19.2 m engine stay fixed. Out-of-range, reversed and wall-crossing visual spans are rejected.

**Configure on the phone**

1. Open the map menu → **Developer Tools → Map Coordinate Inspector**. Pan and pinch to inspect the original plan. Review **Preview suggested corridor**, or select **B1 corridor reference**, tap the top centreline reference at B1 and press **Use endpoint**.
2. Select **B3 corridor reference** if it is not selected, then tap the bottom centreline reference at B3 and press **Use endpoint**. The preview shows the centreline and all enabled beacon references. Check that B2 is halfway and compare the displayed map span with the physical marks. Scroll the lower panel if a control is below the fold.
3. Press **Save corridor** to apply the preview. Modify either endpoint with the same controls. To return to an unaligned map, press **Reset corridor → Save reset**. **Discard preview** returns to the last saved configuration. Use the overlay menu to show beacon positions after saving.
4. Select a room in the same inspector. Field-check the real doorway, then tap its threshold or use **Select provisional door** to choose an export opening. Press **Confirm threshold**. If the source has no reliable doorway geometry and you have verified the room's access in person, tap the corresponding spot near the corridor centre and press **Confirm corridor access**. **Clear reference** removes the selected reference. A doorway blocked by a rendered wall stays unavailable for routing. A verified access point stops guidance at the corridor and does not supply a door marker or left/right door hint.
5. Close and reopen the app to verify persistence. The menu's **Copy alignment JSON** exports the saved placement for review or deployment. Android stores it locally through the `map_references` channel, keyed by site ID and deployment version. Invalid data fall back to the bundled configuration.

**Room geometry.** `_readOpenings` places each opening using its wall offset and half-width. An eligible door has both jambs within 61 mm of a leaf vertex. Room ownership is inferred only when one polygon contains a point sampled 180 mm to either side along the opening normal and the room has a unique candidate. The SVG and JSON polygon agreement is checked in `test/config/building_site_test.dart`. The listed assignments match the export geometry and still require confirmation in the app. Wall intersection uses line-edge cuts and even-odd midpoint containment. A connector to the physical threshold is used only if explicitly marked verified in configuration and wall-clear. The inspector's default route ends at the longitudinal access.

| Room | Export opening | SVG threshold centre (mm) |
|---|---|---:|
| MSc II | `door_p46k0c1qag` | 5821.46, 5190.28 |
| High Performance | `door_f1syu9ipka` | 5825.51, 6634.96 |
| Conference Room | `door_csrncx3766` | 5843.24, 12956.44 |
| Staff Toilet | `door_zeefllttfu` | 5860.38, 19068.08 |
| Signal and Image Processing Lab | `door_3bj2ed994a` | 6492.43, 20222.88 |
| AI Lab | `door_pz2ip0vl8e` | 6486.94, 12907.97 |
| Faculty Chamber, MSc I, Gents Toilet | No uniquely associated export opening | Verify the physical corridor access before confirming |

The room outline is searchable geometry. A room centroid is neither stored as a routing target nor substituted for an entrance. A threshold is an SVG point on the room boundary, a corridor access is a point on the centreline, and the destination distance is that access's longitudinal coordinate in metres. An inaccessible or unverified room remains searchable for its outline.

## C. Implemented algorithm inventory

Use the paths below relative to `lib/` unless a Kotlin source is named. The first column identifies the standard method or labels a custom composition. `N` is the RSSI history size, `B` is the number of active beacons, `G` is the number of corridor grid points, `W` is the number of walls, and `E` is the number of polygon edges. Details of step and fusion settings follow in sections D–G.

| Technical method and status | Implementation and execution | Inputs → outputs, settings and equations | Cost and trade-off |
|---|---|---|---|
| Standard per-beacon Bluetooth LE advertisement filtering. Implemented, device checks pending | Kotlin `ForegroundBleScanner` scan callback, `infrastructure/ble/android_ble_scanner.dart` `AndroidBleScanner.events`, `app/ble_scan_controller.dart` `BleScanController._receive` | Configured IDs/MACs, RSSI and Android elapsed timestamp → qualified RSSI packets keyed by beacon ID. Scan session, age and order guard the state | O(1) Dart lookup. Passive reception at application level requires no GATT connection. Rotating/mismatched addresses prevent association |
| Standard causal Hampel-style median/MAD rejection with custom sustained-shift reset. Implemented | `engine/rssi/rssi_filter.dart` `RssiFilter.add`, `_considerShift`, each valid packet | `m=median(r), MAD=median(|r−m|), reject if |r−m|>3·max(2 dB,1.4826·MAD)` from prior accepted samples, begin at ≥3, window 5. Three close same-side deviants replace the baseline with their median. At ≥5 s without accepted data the next measurement starts a new baseline | O(N log N), bounded. Suppresses spikes, with temporary delay for real shifts |
| Standard time-aware exponential moving average and exponentially weighted raw variance. Implemented | `RssiFilter.add`, `valueAt`; `BleScanController.readingFor` | `a=1−exp(−dt/τ), y←y+a(r−y)`, τ=500 ms for RSSI. Raw variance uses τ=5 s and `v←(1−a)(v+a(r−μ)²)`. Filtered sample expires at 5 s | O(1) beyond Hampel. Handles irregular times, adds lag. Raw variance can rise on both mobility and interference |
| Standard log-distance path-loss model and inversion. Implemented, deployment parameters provisional | `engine/rssi/log_distance_ranging.dart` `LogDistanceRanging.fromCalibration`, `predictRssiDbm`, `estimate` | `r=A−10n log10(d)`, `d̂=10^((A−r)/(10n))`. Individually versioned A, n, noise and validated interval. Provisional forward model floors distance at 1 m and labels every inverse output provisional | O(1). Simple and monotonic, sensitive to body loss and hardware bias |
| Standard Huber loss with custom global corridor grid minimization and ambiguity detection. Implemented, physical accuracy pending | `engine/localization/corridor_localizer.dart` `CorridorLocalizer.estimateWeighted`, `_huber`. `app/corridor_position_controller.dart` `CorridorPositionController._evaluate` coalesces changes for 100 ms | Evaluate `d_i(s)=√((s−s_i)²+lateral_i²+height_i²)` and normalized RSSI residual `e_i`. Minimize `Σw_i ρ(e_i)`, `ρ=e²/2` if `|e|≤1.5` else `1.5(|e|−.75)`. Spacing 0.1 m, ≤4096 segments, noise floor 2 dB, fallback phone height 1.25 m, similar cost margin 1, alternative separation 1 m, compatible span ≤3 m, weighted mean loss ≤4. Outside fit bounds use a one-sided residual and exclude that anchor as an in-range contributor | O(BG) time, O(BG) cached model memory. Locates globally and identifies competing minima. Grid spacing is resolution. Height/offset error, flat RSSI slopes and model bias remain |
| Custom residual/age/variance reliability weighting and local slope-information uncertainty. Implemented, field checks pending | `engine/fusion/ble_reliability.dart` `BleReliabilityEstimator.evaluate`, `_Anchor.informationAt` when fusion evaluates a round | Attenuation threshold `max(5 dB,2.4σ)` must pass against the global fit and available predictor. Asymmetric health EMA τ=0.55/1.8 s. Weight combines health, `1/(1+v/(2σ²))`, age factor `1−0.55 age/2.2s`, 0.6 outlier multiplier; clip 0.12–1. `I=Σ w_i((dr_i/ds)/σ_i)²`; `R=max(0.09,1/I,span²/12)(1+0.22 residual²)` m², multiply by 1.18 for fallback height, decline R>9 m². Quality uses mean weight and R, with one-contributor factor 0.78 | O(B), optional second O(BG) fit. Downweights inconsistent anchors and recovers. Common attenuation, geometry ambiguity and incorrect calibration can still mislead |
| Custom independent-round BLE jump gate. Implemented for BLE-only accepted fix | `engine/localization/corridor_fix_gate.dart` `CorridorFixGate.update` | Accept reliable fix within 3 m. Larger jump requires three non-overlapping rounds within 1 m of the proposed jump. Missing/weak rounds clear pending evidence and hold the previous fix with age | O(B) for timestamp span. Avoids one-round jump and permits recovery. Fusion uses its own independent gate |
| Standard causal timestamp join, unit-quaternion rotation, short constant-rate gyro propagation and single gravity subtraction. Implemented, physical age/error pending | `infrastructure/motion/motion_source.dart` `MotionBatch.inTimestampOrder`, `engine/motion/step_motion_session.dart` `StepMotionSession.add`, `engine/motion/motion_processor.dart` `MotionProcessor.accept`, `verticalAcceleration` | Motion sensor timestamps and samples → device raw vector, world linear vector, vertical component. `q' = q⊗(û sin(ωΔt/2), cos(ωΔt/2))` with short qualified gyro coverage, `a_w=R(q')a_d−(0,0,g)` on raw accelerometer, `g=9.80665 m/s²`. The linear sensor path omits subtraction. Horizontal magnitude `√(a_x²+a_y²)` | Typical constant-time newest sample lookup, bounded 64-entry worst case, sort only inverted batches. Device tilt handled explicitly. Missing rotation or excessive age leaves motion unavailable. Wrist motion is real acceleration at the sensor |
| Custom causal adaptive peak–valley finite-state detector with gyro-assisted multimodal cycle validation. Implemented, field acceptance open | `engine/motion/step_detector.dart` `StepDetector.add`, `_validate`, `_resolve`, `_Cycle.add` on aligned acceleration | Causal first-order smoothing and bounded baseline, adaptive amplitude, ordered valley-to-peak cycle, duration/lobe/energy and confidence gates. Revision 2 adds angular sweep, max orientation excursion, centered gyro–horizontal correlation and variation. Input is one timed frame, output at most one decision | O(1) time/memory per frame and per decision. Supports a single step and reasons. Different motions can produce the same phone IMU signal |
| Published Weinberg fourth-root step-length model with custom bounded online coefficient adaptation. Implemented, provisional | `engine/pdr/step_length_estimator.dart` `StepLengthEstimator.estimate`, `adaptFromReliableDisplacement`; `engine/pdr/pdr_service.dart` `PdrService._train` | `L=clip(k·(peak−valley)^(1/4),0.24,1.20)` m. k initially 0.41. After ≥4 disjoint high-confidence steps and reliable signed BLE displacement D, target `D/Σ A_i^(1/4)`, accepted ratio to current k is 0.70–1.40. Apply bounded [0.20,0.85] target with gain 0.15 | O(1) per step. Adapts per session. Learned k and errors depend on the handset and validity of BLE reference |
| Custom three-hypothesis corridor direction test and bounded signed PDR integration. Implemented, field acceptance open | `engine/pdr/movement_direction_estimator.dart` `MovementDirectionEstimator.estimate`; `PdrService.addStep`, `addBle`, `_resolve`, `uncertaintyAt` | Bracket accepted steps with independent radio rounds, score `|s_post−clip(s_pre+jΣL)|/σ`, `j∈{−1,0,+1}`. σ begins 0.26 m, enlarged with low horizontal evidence, gyro activity and low confidence. Best score ≤2.0, runner-up margin ≥0.75, 0.20 m still band, ≥2 steps for a **stationary direction** verdict. This does not gate step detection. Pending/unknown motion contributes uncertainty without a signed update | Three scores O(1), bracket/aggregation bounded by 32 fixes and 24 pending steps. Independent of phone yaw. Fails gracefully without usable radio or a sufficient displacement lever arm |
| Standard scalar Kalman correction with custom adaptive variance, branching, normalized innovation gate and recovery. Implemented, physical accuracy pending | `engine/fusion/sensor_fusion_service.dart` `SensorFusionService.predict`, `observe`, `tick`, `_confirmRecovery`; `app/fusion_controller.dart` `FusionController._flushRadio`, `_predict` | Timestamped accepted step plus prior direction, and a fresh BLE measurement with variance → posterior, confidence, display fix. Equations and gates in G. Stationary deadband 0.38 m, NIS gate 3.84, three coherent recovery rounds | O(1), ≤3 alternatives. Avoids selecting an unsupported direction, has limited ability to recover sign with poor BLE |
| Standard linear interpolation, affine coordinate transforms, line/polygon intersection and orthogonal projection. Implemented, room and endpoint confirmation pending | `config/floor_plan_export.dart` `parseBuildingSite`, `applyFloorPlanReferences`, `_crossesWall`, `_inferCorridor`; `config/site_config.dart` `MapConfig.pixelAt`, `siteAt`; `presentation/map/floor_plan_projection.dart` `FloorPlanProjection.sceneAtSvg`, `svgAtScene`, `sceneAtDistance` | B1/B3 and SVG geometry → original-map positions, room access, view coordinates as in B. Reject or hold invalid geometry. `CorridorCamera` applies a common uniform scale and pan, zoom 0.8×–4× | Point transform O(1), candidate wall pairs O(W²) once, wall line O(E + K log K + KE) for K crossing cuts. Geometry retains precise original coordinates. Diagram accuracy depends on confirmed endpoints |
| Standard ease-out cubic display interpolation and separate vector layers. Implemented, profile pending | `presentation/map/corridor_map.dart` `_CorridorMapState._onAcceptedPosition`, `_moveMarker`, `_FloorPlanPainter`, `_PositionPainter`, `_RoutePainter` | Accepted position targets → rendered position `s_0+(s_1−s_0)(1−(1−u)^3)`, 180 ms. New target restarts from the current marker. Held, unavailable, expanded reanchor >3 m when idle, and reduced-motion cases snap/hide as appropriate | O(1) marker update, no per-frame estimation or SVG decoding. Animation introduces visual delay |
| Custom one-segment navigation with nearest verified access, hysteresis-like movement voting and radio arrival dwell. Implemented, field checks pending | `engine/navigation/destination_service.dart` `DestinationService.search`, `NavigationDestination.nearestAccess`; `route_calculation_service.dart` `CorridorRouteCalculationService.calculate`; `navigation_service.dart` `NavigationService.update`, `_trackMovement`, `_validateArrival` | Case-insensitive name/alias substring search. Route = current corridor point → chosen access, optional verified connector. Distance `|s_target−s|+connector`, recompute route after 0.05 m or direction change. Live guidance requires confidence ≥0.35 and uncertainty ≤1.8 m. Approach ≤2 m. Arrival ≤0.5 m, confidence ≥0.58, uncertainty ≤0.65 m, three unique radio rounds spanning ≥1.2 s, last round age ≤2.5 s | Search proportional to catalogue text, access choice O(number of entrances), route O(1). No graph routing, room-interior tracking, or feedback from the destination to positioning |

The detector uses **peak detection, ordered peak–valley detection, an adaptive amplitude threshold, fixed plausibility thresholds, a causal finite-state machine (idle/pending/resolved), and custom rule-based classification**. Completion uses a fraction-of-peak return. Standalone zero-crossing detection, Android `TYPE_STEP_DETECTOR` and `TYPE_STEP_COUNTER`, template waveform matching, DTW, STFT, and ML classification are unimplemented. Revision 2 uses a weighted Pearson feature between two sensor signals. It is not a template or a trained decision model. The runtime BLE estimator uses the RSSI-domain grid above. Ratio localization, distance-domain WLS, fingerprinting, native steps as a baseline and probabilistic graph matching remain comparison candidates.

The application adapts Weinberg's published fourth-root length estimate and Kalman's linear correction to the corridor. The bounded adaptation, timestamp gates, branching and recovery are WAY-specific. [Weinberg application note](https://www.analog.com/media/en/technical-documentation/application-notes/513772624AN602.pdf) · [Kalman's original paper](https://www.cs.cmu.edu/~motionplanning/papers/sbp_papers/k/Kalman1960.pdf)

## D. Step detection before this review

### Exact name

Revision 1 was a **causal adaptive peak–valley finite-state detector with gyroscope-assisted multi-feature cycle validation and optional cadence confidence**. A candidate is a bounded interval opened by an excursion, with a fixed threshold snapshot and running features. It is pending until a closure, timeout, interruption or stop. Detection opens the interval. Validation decides whether to emit a step.

### Signal and accumulation

1. Kotlin requests accelerometer, linear acceleration, gyroscope and rotation vector at 20 ms intervals and batches on a 40 ms timer or 64 samples. Sampling rates depend on the handset. Android gates listeners by activity and interactive display. The batch sorts only when timestamps invert. On ties, orientation and gyro are delivered before acceleration.
2. `MotionState.accelerationSource` prefers the accelerometer. The rotation-vector quaternion [x,y,z,w] is normalized, or w is reconstructed for the three-component representation. The latest already-received orientation with timestamp ≤ acceleration timestamp is selected. The same causal rule chooses gyro, with a separate age limit. Another sensor's future timestamp is ineligible. A late arrival after an earlier batch cannot retroactively repair that batch.
3. For a normalized quaternion the third rotation row is `[2(xz−yw), 2(yz+xw), 1−2(x²+y²)]`. Revision 1 subtracts `g` once from its raw accelerometer dot product. Android linear acceleration fallback is already gravity compensated. Horizontal magnitude was `√max(0,||a||²−(R a)_z²)`. Raw magnitude is diagnostic. It is not the signal counted as steps.
4. `α=dt/(τ+dt)`. The smoothed vertical signal uses τ=25 ms. A baseline EMA of the smoothed value clipped to ±0.7 m/s² uses τ=1.4 s. Candidate signal `z=EMA(a_z)−baseline`. In idle, excursions ≤0.38 m/s² update the absolute quiet-noise EMA (τ=1.5 s). `T=clamp(max(gait,1.15+2.4·quietNoise),1.15,3.10)` m/s². Gait = 1.6 m/s² initially or 0.46 times trusted amplitude.
5. `|z|≥0.30T` opens one candidate and records the last excursion. Running features include signed extrema, times of both extrema, time above positive onset, `E_v=Σ z²dt`, `E_h=Σ h²dt`, and `G=Σ||ω||²dt/Σ observed dt`. Cycle duration is measured from onset. Closure occurs once peak ≥0.40T and signal falls to ≤27% of that peak. An unresolved quiet interval longer than 200 ms is incomplete. Cycles exceeding 1.4 s, loss of alignment, acceleration input gaps over 160 ms, and stopping terminate an open cycle.
6. Validation uses peak order, amplitude, shape, time, energy, cadence and gyro. Let `A=peak−valley`, `b=min(peak,−valley)/A`, `r_v=√(E_v/T_c)`, `q=E_v/(E_v+E_h)`. For score, `f(x;l,h)=clamp((x−l)/(h−l),0,1)`. `C=clamp(.55+.09 f(A;T,2T)+.11 f(b;.17,.5)+.15 f(q;.23,1)+.07 periodic−penalty,0,1)`. With ≥55% gyro time coverage, `penalty=.22 f(√G;1.15,3.8)(1−q)`. Without it the penalty is .08. Gyro score uses rad/s. Cadence bonus requires a previous accepted interval and agreement within 32% of the cadence EMA.

| Gate in evaluation order | Revision 1 and retained defaults |
|---|---|
| Input validity | Orientation and gyro age ≤100 ms, gap ≤160 ms, aligned finite vertical/horizontal within ±100 m/s² (horizontal ≥0), gyro norm squared ≤1600 (rad/s)² |
| Duplicate impact | New peak at least 265 ms after the previous accepted peak. Duplicate/out-of-order input timestamps are separately dropped |
| Cycle duration | 215–1400 ms |
| Peak-to-valley amplitude | At least frozen adaptive T. Minimum 1.15, initial 1.60, maximum adaptive threshold 3.10 m/s² |
| Waveform | Valley precedes peak by 70–850 ms, positive time ≥60 ms, lobe balance ≥0.17 |
| Plausibility | Vertical RMS 0.42–7.0 m/s², largest absolute extreme ≤3.3 times vertical RMS, vertical energy share ≥0.23 |
| Confidence | Accept at ≥0.65, update trusted amplitude only with gyro and confidence ≥0.78. Update factor 0.22. Cadence prior maximum interval 1850 ms, retention 4 s. Motion display hold 1.4 s |

After closure, `_resolve` clears the candidate before incrementing one counter. Accepted peak time identifies the step. Decision time controls when it can be passed forward. PDR receives accepted decisions once. It also checks timestamps and `StepLengthEstimator.estimate` requires an accepted outcome, so rejection cannot generate displacement. Decision latency for export is decision minus peak. End of recording, candidate timeout or acquisition gap can reject an open candidate after its last sample. This latency differs from onset-to-decision and video-labelled foot-contact-to-decision.

```mermaid
flowchart TD
  IMU[Android batched samples] --> Align[Causal orientation and gyro join]
  Align --> Good{Usable acceleration}
  Good -->|No| Gap[Reject pending candidate and retire signal state]
  Good -->|Yes| Signal[World vertical smoothing and adaptive threshold]
  Signal --> Onset{Threshold excursion or open cycle}
  Onset -->|No| Signal
  Onset -->|Yes| Cycle[Accumulate extrema timing and energies]
  Cycle --> Close{Return or timeout}
  Close -->|Pending| Cycle
  Close -->|Timeout| Reject[Resolve rejection once]
  Close -->|Return| Gates{Ordered waveform energy and confidence gates}
  Gates -->|Fail| Reject
  Gates -->|Pass| Step[Increment accepted count once]
  Step --> PDR[Deliver accepted decision to PDR]
```

```text
on aligned acceleration(t):
    ignore duplicate or backward t
    if invalid or gap: interrupt existing cycle and reset signal state
    update smooth vertical, baseline and eligible idle-noise statistics
    if absolute excursion >= onset fraction * active threshold:
        record last excursion and open one cycle if idle
    if idle: return
    update extrema, timing, vertical/horizontal energy and gyro energy
    if above max duration: resolve rejection
    else if positive peak sufficient and signal returned:
        reject first failing guard in the table
        if all pass: adapt allowed gait values, resolve acceptance, deliver once
    else if quiet timeout: resolve incomplete rejection
```

## E. False-step investigation before the Revision 2 phone trial

| Field observation supplied by Shan | Source and synthetic evidence | Remaining question |
|---|---|---|
| Small stationary shaking, shivering and repeated gentle shaking counted | Revision 1 permits peak-to-valley cycles inside its broad timing/amplitude limits when shape and energy pass. Its confidence can be high for vertically dominant motion. A synthetic gentle mixed-axis case passes the prior rules and is rejected by revision 2. A faster synthetic tremor also rejects. Those two cases represent different motion signatures | Which rates, amplitudes, lobe shapes and phone holds occur in the reported recordings? A slow vertical hand shake can match a genuine step's measurements |
| Stationary X/Y rotation counted | Source confirms a valid device-to-world quaternion projection and one gravity subtraction. Same-time rigid rotation with zero translation cancels gravity in deterministic replay. A 100 ms causal age gate admitted orientation lag under wrist motion. At true mismatch angle δ, pure-gravity projection can produce `g(cos δ−1)` vertical error and up to `g sin δ` false horizontal magnitude. A ±20 ms constant-rate analytic test verifies the short correction when the gyro is causal | Were measured orientation ages and gyro coverage large enough to cause the observed false positives? Device filters, actual timestamp offsets and sample ordering need the raw trace |
| Wrist rotation and change of grip induce real sensor movement | Even with perfect orientation, a phone offset r from the wrist has `α×r+ω×(ω×r)` linear acceleration. Rotation can therefore produce legitimate world-vertical phone acceleration without a step. Revision 1's gyro penalty is proportional to `1−verticalShare`, making it weakest for a vertical-looking gesture. Synthetic wrist-like mixed motion reproduces acceptance under the old gates | How much did the wrist translate, and were the observed candidates primarily rotation-coupled or ordinary handset translation? |
| Large stationary shaking rejected | There is an explicit upper **vertical RMS** gate at 7 m/s² and a crest factor limit at 3.3. The 3.1 m/s² parameter caps the adaptive **minimum acceptance threshold**. There is no 3.1 m/s² maximum allowed peak-to-valley amplitude. Synthetic excessive vertical shake hits the energy gate. Large physical shaking could also trigger duration, off-axis, confidence or invalid-input checks | The device's actual rejection reason remains unknown until its candidate trace is exported |

No physical IMU recording was present to assign a cause to a specific failed field test. The later field trial reported large-shake false accepts as well as substantial walking undercount. Capture paired raw JSONL and comparison CSV with the [updated Step Test procedure](STEP_DETECTION_FIELD_FAILURE_REPORT.md#physical-collection-and-replay). The replay that gives a step and a shake identical sensor readings deliberately yields the same decision.

## F. Updated step detector

**Exact descriptive name.** Causal adaptive peak–valley detection with gyro-propagated orientation and rotation-aware multi-feature cycle validation. It retains the revision-1 state machine, all revision-1 amplitude limits, duplicate guard and optional cadence bonus. The revision-2 feature flag can disable only the new rejection gates for a controlled comparison. For a revision-1 alignment comparison set `gyroProjectionAgeNanos=0` as well.

| Added parameter | Initial value and purpose |
|---|---|
| `gyroProjectionAgeNanos` | 40 ms maximum propagation from the selected rotation frame. Require gyro at/after the orientation sample and ≤ acceleration time. Use constant body-frame rate, with a 40 rad/s physical input guard |
| `minimumRotationSweepRadians`, `minimumRotationRms` | 0.16 rad integrated sweep and 0.45 rad/s angular RMS with ≥55% gyro coverage, or ≥0.16 rad maximum quaternion excursion |
| `rotationAmbiguousVerticalShare`, `maximumRotationDominantRms`, `rotationCouplingThreshold` | Reject rotation with vertical RMS <1.45 m/s² and either vertical share <0.68 or weighted gyro–horizontal correlation ≥0.60 with adequate gyro |
| `weakTranslationRms`, `weakTranslationShare` | Reject weak mixed-axis evidence below both 0.90 m/s² RMS and 0.72 vertical energy share |
| `maximumWaveformVariation` | Reject variation >2.7 peak-to-valley spans |

These are engineering settings. Physical experiments have not validated them. `W=Σ|ω|·dt` is integrated angular speed, a scalar sweep. `Δθ=max 2 acos(|q₀·q_t|)` is maximum pose excursion from candidate onset. Correlation `ρ` is the time-weighted Pearson coefficient between angular speed and horizontal linear-acceleration magnitude for paired samples. It uses centered sums and reports unavailable for zero variance. `V=Σ|z_t−z_(t−1)|/A` measures cycle variation. None of these require storing a waveform. The updated rules retain high-rotation candidates supported by strong vertical evidence, preserving a path for genuine walking while rotating or shaking. Weak or unusually shaped real steps remain a possible false-negative class.

```mermaid
flowchart LR
  A[Ordered IMU samples] --> B[World vector with short gyro propagation]
  B --> C[Adaptive peak valley candidate]
  C --> D[Base duration shape and energy guards]
  D --> E[Rotation and translation guards]
  E --> F[Waveform variation and confidence]
  D -->|Fail| R[Logged rejection]
  E -->|Fail| R
  F -->|Fail| R
  F -->|Pass| S[Accepted StepDecision to PDR]
```

```text
for each selected acceleration sample:
    find causal orientation and gyro observations
    propagate orientation for a short qualified gyro interval
    rotate acceleration, subtract gravity once when using raw accelerometer
    run the existing adaptive candidate state machine
    while pending accumulate angular sweep, peak pose excursion, covariance and variation
    on normal closure:
        apply base guards through vertical share
        reject if rotation-dominant with weak or mixed translation
        reject if weak vertical RMS and low vertical share
        reject if excessive normalized variation
        reject if existing confidence is insufficient
        otherwise update gait adaptation and emit one accepted decision
```

| Candidate approach | False positives, walking and isolated steps | Cost, training and handset portability |
|---|---|---|
| Current causal guards | Addresses the reproduced synthetic mixed-axis and wrist cases, retains the existing walking fixture. Overlap remains for near-identical motions | O(1) rolling state and no extra confirmation window or model. Sensors already acquired. Needs per-device verification before selecting thresholds |
| Aligned Pearson template | Can distinguish waveform shapes with a repeatable gait profile. A single step can be scored, while speed/orientation variability can reduce recall | O(M) time/window memory per template, labelled representative steps and timing alignment. Low incremental CPU when gated to uncertain candidates. Device profiles may differ |
| DTW | Tolerates time scaling and supports individual candidate windows. Similar-looking gestures may still match | O(M²) time unbanded, O(M) rolling memory. A short band saves work. Needs labelled templates and adaptation. More CPU and energy under frequent handling |
| Short spectrum / STFT | Can identify tremor bands or rhythmic interference. A reliable cadence window can delay or miss isolated steps | FFT O(M log M) per window, O(M) memory, with window buffering and per-device sampling checks. Needs labelled windows and representative sample timing |
| Small trees or forests | Could learn interactions missed by thresholds. Generalization and isolated-step recall depend on labels and data coverage | Tree O(depth), forest O(trees × depth). Requires labelled held-out users and phones, model/version management and matched power profiling |

M is the candidate/window sample count. Benchmarks on real handsets are still required to compare latency, CPU, memory and battery. A compute-light fixed-rule comparison is available now. Frequency-domain and learned classifiers remain research options.

## G. Application and integration

```mermaid
flowchart LR
  Config[Versioned map and beacon config] --> RSSI
  Config --> Map
  ESP[ESP32 advertisements] --> AndroidBLE[Foreground Android BLE scanner]
  AndroidBLE --> RSSI[Per-beacon Hampel and EMA]
  RSSI --> Grid[Huber corridor grid]
  Grid --> Radio[Weighting and BLE variance]
  Grid --> PDR[Weinberg lengths and signed PDR hypotheses]
  Phone[Android accelerometer gyro and rotation vector] --> Align[Causal quaternion processing]
  Align --> Steps[Adaptive peak valley validation]
  Steps -->|Accepted only| PDR
  Radio --> Fusion[Scalar Kalman and independent-round gates]
  PDR --> Fusion
  Fusion --> Fix[Accepted or held fix]
  Fix --> Nav[Search verified access and navigation guidance]
  Nav --> Map[Static SVG and animated marker]
  Fix --> Map
  AndroidBLE --> Trace[Opt-in synchronized local traces]
  Align --> Trace
  Steps --> Trace
  Fusion --> Trace
  Nav --> Trace
```

1. **Start and acquisition.** `WayApp._ConfiguredHomeState.initState` loads one localization stack. Native acquisition gates on activity and screen interactivity and retires older scan/IMU generations. `ForegroundBleScanner` uses low-latency scan mode and MAC filters. On API ≤30 the manifest declares legacy Bluetooth permissions and the application requires fine location. On API ≥31 WAY also requests Nearby Devices via `BLUETOOTH_SCAN`. WAY uses results for physical positioning and does not assert `neverForLocation`. The released app requires no Internet service. The debug/profile manifests include Flutter tooling permissions. [Android Bluetooth permissions](https://developer.android.com/develop/connectivity/bluetooth/bt-permissions)
2. **BLE branch.** The scanner reports RSSI per known ID. `BleScanController._receive` rejects invalid/out-of-order packets and invokes the filter. `CorridorPositionController` estimates on coalesced filter changes or expiry. Its raw result exposes status, alternatives, fit residuals, span and contributors. Its BLE-only accepted fix uses the separate jump gate. Fusion consumes a quality-weighted measurement via `BleReliabilityEstimator`. A stale or unmodeled beacon supplies no new range or correction. Temporary body obstruction is handled by residual/variance/age weighting with health recovery, with no explicit NLOS or body-position classifier.
3. **Motion branch.** Native IMU timestamps use the elapsed-realtime time base, as do BLE scan results. Dart converts BLE microseconds back to nanoseconds. `FusionController._onMotion` checks generations, forwards batched samples and consumes only accepted step decisions. The alignment, step stages and fallback behavior are in D–F. World orientation informs vertical and horizontal acceleration and the phone tilt diagnostic. It does not provide the user's heading. [Android SensorEvent](https://developer.android.com/reference/android/hardware/SensorEvent)
4. **PDR branch.** `FusionController._readPdrReference` supplies reliable BLE position/timestamps to `PdrService`. PDR needs ≥2 contributors, ≤2.7 normalized worst residual, timestamp span ≤0.7 s, accepted fresh evidence within 2.5 s, and relevant before/after evidence within 1 s of the step group. PDR counts qualifying accepted steps, records total walking distance, and integrates only when the forward/backward/still hypothesis can be resolved. With no origin, count and step length can be available before position. A standalone PDR-only position is the integrated output at its first BLE origin, with subsequent radio direction/bracketing assistance. It is not a radio-free inertial baseline. Using `D_pending` for waiting metres, PDR uncertainty is `min(pathLength,√(P+P_radioGap)+D_unresolved+D_pending)`. P starts at 0.6² m², adds `(0.25·D_group)²` on resolved batches, and accumulates 0.10 m²/s after stale radio. Pending motion expires after 4.5 s on subsequent evidence or is retired when availability is lost. Step adaptation requires high-confidence accepted steps, qualified directional evidence, and avoids endpoints and high-rotation intervals.
5. **Fusion prediction.** `FusionController._predict` reads previous direction evidence from before candidate onset, validates the accepted step through PDR, and supplies its length and confidence. For a credible direction `s⁻=clip(s+jL)`. Unknown direction yields ≤3 alternatives `s−L,s,s+L` clipped to corridor limits and holds the displayed fix. `σ_L=.08+.18L+.28(1−C)`, `P⁻=P+Q`, `Q=max(.01,σ_L²)+L²(1−pdrQuality)·f`, f=0.40 unknown or 0.30 known. Reliability combines step confidence, directional confidence, available gyro and the length variance. A direction sign requires step confidence ≥0.55, direction confidence ≥0.45 and fresh prior provenance ≤3 s. A weak prediction or uncertainty above 2.4 m holds the display. Time noise adds 0.025 m²/s, plus 0.14 m²/s after radio freshness expires.
6. **Fusion correction and timing.** `_flushRadio` can wait until the motion detector has resolved through the radio timestamp. `observe` rejects previous-epoch, stale or overlapping rounds, rounds <0.5 s apart, and radio already used for the step's direction or intersecting its step span. The measurement must be finite and quality ≥0.22. `R'=R(1+2exp(−Δt/.65s))` after the first independent round. Innovation `ν=z−s⁻`, `S=P⁻+R'`, `NIS=ν²/S`, `K=P⁻/S`, `s⁺=clip(s⁻+Kν)`, `P⁺=(1−K)P⁻` before variance bounds. The nearest branch is corrected only when its runner-up is separated by ≥0.18 m in residual and normalized score gap ≥0.18. Otherwise branches remain unresolved or repeated fresh radio reanchors.
7. **Stabilization, loss and recovery.** A stationary or unconfirmed-motion state with no active alternatives holds the position inside the 0.38 m innovation deadband and can refresh radio trust. Otherwise innovation outliers (NIS >3.84), large stationary changes and outages wait for three independent quality ≥0.38 rounds within 0.60 m of the recovery centre/residual. A credible step can predict after initialization while radio is unavailable, with growing uncertainty. Radio outages >4.2 s with no fresh step or uncertainty >2.4 m can take the display into held status. Confidence is `1/(1+uncertainty)`, multiplied by 0.4 when held. An epoch restart discards step continuity and needs a new BLE origin. There is no positioning from a route hint.
8. **Map marker and navigation.** `FusionController._publish` produces accepted display target, held age and a richer `NavigationFix`. `MapHome` uses the fusion display target directly, or the navigation session's last guidance-qualified fused target for an active accessible destination. The route, remaining distance and arrival use accepted timestamps. The renderer maps metres through the original SVG transform and animates a separate notifier. Neither intermediate animation frames nor selected destination coordinates feed the estimator. `NavigationService` treats consistent accepted motion as moving direction evidence, requires at least two qualifying changes covering 0.8 m and 0.5 s for away guidance, and clears stale/held routes. Arrival thresholds are in C.

**Integration verification.** Rejected decisions never touch accepted counts in PDR, k adaptation, motion branches or the marker. Accepted count includes steps whose longitudinal travel is unknown or zero. `PdrService.addStep` additionally guards timestamp and length validity. A false acceptance can nevertheless add walking distance, increase PDR/fusion uncertainty, change motion classification or start competing direction hypotheses. If a trusted direction is already available it can predict a false displacement, animate it and change remaining distance until corrected. Calibration filters reduce, but cannot categorically exclude, contaminated batches. Stable BLE can support little longitudinal displacement or reanchor and hold, but cannot establish that a brief genuine step did not happen. The detector has no BLE input and no multi-step minimum.

## H. Developer Tools and exports

**Walking Pattern Dataset Collector** records raw Android motion, posture and native step references in its own JSONL format. Saved trials can be corrected and exported individually or as a ZIP. Its Android listener feeds only the research recorder. [Collector instructions and schema](WALKING_DATASET_COLLECTOR.md)

All pages open from the map's **Developer Tools** menu. Controls described below apply to that page's state.

| Page and source | Services, controls and values | Physical check and export |
|---|---|---|
| **BLE Scanner**, `ble_scanner_page.dart` | Shares `BleScanController`. Raw dBm, age/freshness, outlier flag, filtered dBm and provisional range. Permission/settings/Retry actions appear only when relevant. The scanner follows foreground lifecycle. The page has no Start/Stop/Reset buttons | Verify all MACs/IDs when beacons are powered, then power them down in turn. No fresh reading or new range should be invented. Export `ble_packet` rows from System Test |
| **Corridor Position**, `corridor_position_page.dart` | Shares `CorridorPositionController` and the Huber/grid and BLE jump gate. Estimated is the grid minimum, alternative is a competing minimum, accepted is the gated fix with optional held age. Contributors and assumed/known phone height explain support. No Start/Stop/Reset | Compare to tape marks while walking and while disabling anchors. A held fix after loss, or exposed ambiguity near competing minima, is valid behavior. Export System Test CSV for raw fit evidence |
| **Motion Test**, `motion_test_page.dart` | Separate trial/diagnostic processor with the shared native IMU stream. Shows sensor availability, raw vectors or magnitudes, aligned vertical signal, pose/age, sample counts. Label trial, **Start recording**, **Stop recording**, then **Save step count**. No production reset | Hold steady, then tilt at known angles. The aligned rest value should be near zero. Export saved raw JSONL via the download icon. Step Test can replay it |
| **Step Test**, `step_test_page.dart` | Runs a separate `StepMotionSession`/detector instance for a controlled isolated trial or saved replay. **Start** opens a new count/capture, **Stop** finalizes the trial and pending decision, **Reset** clears the local result. Total includes accepted, rejected and pending. Enter the activity and manual count before Stop | Stationary expected zero accepted. Verify single/double steps manually. Use replay, download raw JSONL with original decision metadata, or use the table icon for synchronized CSV replay with the current algorithm revision |
| **PDR Test**, `pdr_test_page.dart` | Separate `PdrTestController`, step detector and `PdrService` on the shared BLE and IMU sources. **Start** starts a new PDR origin/trial, **Stop** saves, **Reset** clears that trial's state. Displays direction, reason, confidence, tilt, coefficient, length, walking distance, PDR location and uncertainty | Start at a tape mark with good radio, walk each direction and take sideways or stationary moves. Unknown direction should not create an arbitrary signed move. Export saved PDR CSV |
| **System Test** (formerly Sensor Fusion Debug), `sensor_fusion_page.dart` | Reads the production `FusionController`, PDR, step detector, scanner and navigation controller. **Start** attaches a bounded trace, **Stop** detaches/saves it. **Reset diagnostic counters** establishes a display baseline and leaves production filters and position intact. Shows the radio, step, PDR, fusion, map and route values described above, with optional map preview. A deliberate acquisition pause/resume starts a fresh positioning epoch | Choose the destination in the map first if testing guidance. Label activity and manual count before stopping. Download one schema-2 CSV per recorded run. Check that contrasts between BLE-only, PDR-only and fused positions are explained by decision rows and timestamps |
| **Map and Beacon Configuration**, `map_configuration_page.dart` | Read-only deployed model and reference status, MACs, coordinates, fit parameters and signal quality. No Start/Stop/Reset | Compare identifiers and original-plan dimensions to the installation. Share copied alignment JSON and deployment version when filing map issues |
| **Map Coordinate Inspector**, `map_coordinate_inspector.dart` | Original SVG, geometry IDs, Roomino/SVG inspection, tap and save/reset controls in B. No tracking Start/Stop. No second map configuration tool | Verify the three references and each entrance physically. Copy saved alignment JSON or individual coordinates from the menu |
| **Navigation Debug**, `navigation_debug_page.dart` | Shares `NavigationController` and production fix. Shows destination, availability, route geometry, direction, remaining distance, arrival status and uncertainty. Toggle geometry. No independent position Start/Stop/Reset | Compare the target, route side and arrival against an independently measured entrance. Export System Test CSV and alignment JSON for synchronized review |

One native BLE scan and one native IMU event channel serve normal positioning and developer pages. The shared motion adapter fans out to the production listener and, when requested, a standalone diagnostic consumer. Motion, Step and PDR controlled trials have independent Dart state. Running a standalone live trial adds its diagnostic calculations and a UI refresh timer; there is no second hardware registration or duplicate production fusion. Use **System Test** for a live observation of the one production pipeline. The conversation report and on-device captures are local.

**CSV join and provenance.** `session_start_nanos` identifies a capture on the Android elapsed clock. `timestamp_nanos` is the event stamp, not the file or screen refresh time. `imu_raw` stores each sensor kind with vector components. `imu_processed` carries matching gyro sample time, orientation age/status, full world vector, filtered z, compensation status and candidate ID. Join a `step_decision` by candidate ID and use its start, peak and decision times. The decision reports cycle features, active amplitude/onset/peak thresholds, gyro/pose evidence, exact reason and latency. For raw acceleration at its peak, join on the recorded peak timestamp and sensor kind. `ble_packet`, `ble_quality`, `ble_estimate`, `pdr_predict`, `pdr_radio_bracket`, `fusion_observe`, `snapshot` and `map` rows describe the rest of the pipeline. Sort by stamp during analysis when arrival order differs from sensor order. Blank means unavailable or inapplicable. Equipment identifiers, activity and ground-truth count belong in session metadata. Include a separately labelled ground-truth event file for per-step matching.

## I. Implementation changes

- Map inference, visual alignment and entrance semantics changed in `lib/config/{floor_plan_export,site_config}.dart`, `lib/presentation/developer/{map_coordinate_inspector,map_configuration_page}.dart`, `lib/presentation/map/{floor_plan_projection,corridor_map}.dart` and `lib/engine/navigation/destination_service.dart`. Preview is separate from persisted references. Existing SVG tap inspection, zoom/pan, wall guards, and arbitrary beacon geometry remain available.
- `lib/engine/motion/{motion_processor,step_motion_session,step_detector,step_detector_config}.dart` now captures cycle features and short quaternion propagation. `lib/engine/pdr/pdr_service.dart` and `lib/app/fusion_controller.dart` use explicit candidate onset when available. PDR exposes signed displacement from its origin separately from walking distance.
- `lib/app/{ble_scan_controller,step_test_controller,fusion_controller}.dart`, `lib/presentation/developer/{step_test_page,sensor_fusion_page,developer_tools}.dart`, the new `lib/infrastructure/motion/positioning_trace.dart`, the existing CSV store and Android `MotionTrialFiles.kt` implement opt-in recording and export. Capture adds no hardware listener. At 2 Hz the System Test displays production state independently of sensor rate. CSV writes use asynchronous 128-row chunks and a serialized save queue after collection.
- Tests extend actual geometry/projection, access-only persistence semantics, preview confirmation, coherent sensor-axis replay, weak handling ablations, slow/isolated walking, opt-in trace and accepted-only production delivery. The original asset files and provisional calibration numbers are preserved.

## J. Validation and phone testing

### Automated evidence

| Check | Workstation result |
|---|---|
| `dart format` | Succeeded on the updated Dart sources and regression tests |
| `flutter analyze` | Exit 0, no issues |
| `flutter test` | Exit 0, all 197 tests passed |
| `flutter build apk --debug` | Exit 0, Gradle assembleDebug 15.6 s on the final incremental build, `build/app/outputs/flutter-apk/app-debug.apk` |
| `flutter devices`, `flutter emulators`, `adb devices -l` | No physical Android target or emulator. Install, picker smoke test and profiling pending |

Flutter 3.47.5, Dart 3.13.4, Windows. Android `aapt dump badging` confirmed package `com.way.indoornav.way`, launcher label WAY, min SDK 24 and target SDK 36. Shan's reported pre-change handling results are in E. This session collected no new physical results.

The targeted map, motion and production integration run passed 47 tests. A later six-test run covered manual tap placement and reset, map rendering and bounded CSV export. The shared step fixture found **32 of 32 reference steps, with 0 FP and 0 FN**, median synthetic contact-to-decision 150 ms and p95 270 ms. Separate tests exercise a light isolated step, mild-shake and wrist-rotation ablations, tremor, excessive vertical energy and X/Y/Z/combined axis gyro propagation with one-sample lag. The identity control still accepts one indistinguishable synthetic shake. The missing orientation control intentionally misses one step. These results establish regression behavior on chosen signals.

The deterministic fusion fixture compares BLE-only, PDR-only and fused signals on one constructed trajectory. It reported walking MAE 0.549 m, 0.585 m and 0.186 m respectively, stationary BLE/fused drift 0.340 m/0.000 m, and synthetic recovery in 1.3 s. The fixture includes simulated faults and known direction evidence. Scalar update p95 on the final debug workstation run was 1234 µs. Physical corridor accuracy and device performance remain unmeasured.

### Phone procedure

1. Install the debug APK and check Bluetooth/permissions in **BLE Scanner**. Keep Wi-Fi/mobile data off for the offline run. Confirm the map references and entrance in the inspector first. Independently mark B1, 9.6 m and B3 with a tape, plus intermediate points and the corridor access for the chosen room. Record handset/Android version, grip, orientation, trial category, beacon power/placement and crowd/obstruction.
2. Use **Step Test** for isolated detection trials and **System Test** for simultaneous position comparisons. Enter a separate activity label for each condition. Ground-truth a start cue and each footfall with timestamped independent video or observer annotations. Enter the genuine step count in the app before Stop. Use short runs within capture capacity and repeat across days, hands, grips and phones.
3. For stationarity, repeat each movement upright, at approximately 45°, and horizontal. Measure 60 s per condition or 30 repetitions for single gestures. Stand at a fixed surveyed mark. Run a baseline of still holding, small shaking, natural shivering, repeated gentle shaking, medium shaking, large shaking, slow/fast X, slow/fast Y, Z, combined axes, slow/rapid tilting, raise/lower, wrist handling and upright-to-horizontal grip changes. Expected accepted count is zero. Rejected and pending candidates are valid evidence.
4. For genuine gait, repeat single steps and two-step trials 30 times per condition, including stops. Walk slowly, normally and quickly, forward, backward and sideways. Repeat while gently shaking and while rotating the phone. Record at least 100 independently counted steps per sustained gait, where practical. Log abrupt stop and resume after standing. A side step can count without measurable longitudinal change.
5. Start at B1, walk to B2 and stop, then to B3 and stop, then return toward B1. Repeat stationary rotation and shaking at the pauses. Repeat the walk while rotating and shaking. Disable one beacon, then two, then all for staged intervals of 5/10/20 s. Restore them, then test brief body shielding and matched crowded/uncrowded sessions. Run route selection, walking toward and away, a noisy near miss, and arrival near a verified access with fresh BLE.
6. Test Home, display off and process restart separately. Move offline during one paused interval. On resume, measure the time to a new reliable fix and verify that tracking did not integrate steps across the gap. Use a hardware profiling build to evaluate motion latency, frame times and battery.

| Condition | Step Test | BLE position | PDR and fusion | Marker and guidance |
|---|---|---|---|---|
| Still, shakes, tremor, all rotations, grips and handling while feet remain stationary | Zero accepted. Investigate threshold, duration, vertical share, gyro coverage and reason for any acceptance | Can fluctuate with pose and obstruction. Compare to the fixed mark | Zero step displacement. RSSI changes may briefly reduce quality/raise uncertainty. Hold small stationary innovation, avoid immediate unsupported reanchor | Remains near the fixed mark under reliable radio. Held or uncertain when evidence expires. No false moving-away/arrival cue |
| Single step, two steps, slow/fast forward/backward, sideways, stop/resume, walking with phone motion | Match manual footfalls, count independent of cadence and direction | May be too noisy to resolve a short or lateral movement | Positive walking length for genuine steps. Unknown/still sign can hold longitudinal position. Sustained signed gait should resolve with reliable radio | Moves only with accepted position evidence, holds when direction unavailable or uncertainty too large |
| B1 → B2 → B3 → B1 | Compare direction-independent count against video | Approaches marks given sufficient support. Show ambiguity when warranted | Check sign, step length, PDR sigma, selected hypothesis and corrected fused error | Markers map to reference and intermediate SVG locations. Live remaining distance decreases toward target |
| Beacon loss, obstruction and recovery | IMU step detection can continue while foreground | Degraded contributor count, variance or missing fit. No zero-distance substitution | Increasing uncertainty, credible initialized prediction only with direction support. Fresh independent evidence before recovery | Show held/unknown if required. Suspend guidance and arrival until reliable again |
| Destination selection, route, near miss and arrival | Normal step behavior | Fresh rounds provide position evidence | Map selection has no estimator feedback. Compare NIS/gain and confidence across the selection | Use only verified access. Remaining distance tracks the accepted fix. Arrival follows repeated in-radius fresh radio, with uncertainty and dwell gates |

For a failure, share the Step Test original JSONL and synchronized CSV for stationary or walking trials, System Test CSV for end-to-end failures, alignment JSON and the selected destination for map/routing, plus independent event/time labels and handset metadata. Add the PDR Test CSV if the direction bracket or coefficient appears at fault. File export is explicit through Android's picker.

### Repeatable evaluation

- Pair detected peak events and independent footfall events one-to-one in a predeclared symmetric tolerance. Start with ±150 ms and report a sensitivity check at ±100 ms and ±200 ms. Match nearest eligible events chronologically with a single use per event, or use a reproducible minimum timing-error matching of maximum cardinality. Report TP, FP and FN per activity, phone and grip. Precision = TP/(TP+FP), recall = TP/(TP+FN), F1 = 2·precision·recall/(precision+recall). Zero denominators are N/A. Count error = accepted − manual count, and report absolute/relative count error when defined. For stationary tests report FP per observed minute. For isolated trials report TP / isolated ground-truth steps as well as the fraction of trials with exactly the expected count. Report median/p95 decision time minus ground-truth contact and independently report the detector's own peak-to-decision latency.
- Join BLE-only, PDR-only and fused positions to independently measured longitudinal ground truth at common evaluation times. Predeclare maximum age and report coverage/unavailable cases separately. Report per-sample absolute error `|ŝ−s|`, MAE, RMSE, median, p95 and fraction ≤0.5 m. For stationary runs report peak-to-peak drift and displacement from start. Record motion-to-update latency against independent landmarks and recovery latency from beacon restoration until a reliable qualifying fix. Use the same interval and ground-truth trajectory for all three outputs. Disclose that the PDR output uses first BLE initialization and later BLE direction/bracketing. The 0.5 m target has no current field qualification.
- Hold out full users, devices and sessions when selecting defaults. Avoid splitting adjacent rows from a single trial across training and test sets. Repeat identical inputs for algorithm comparisons. For power and frame measurements use a physical profile build, matched runs and a common screen brightness/sensor rate. Track p95 time, memory after 30 minutes and frame misses, with and without recording.

## K. Research and remaining work

1. Record the corrected stationary failure cases and paired genuine movements. Establish orientation sensor lag, rotation compensation error, cadence variability, false positive rates and the impact of light vertical walking before tuning more rules. Compare on the same raw input with `enableHandlingValidation` and gyro projection switched independently.
2. Survey the B1/B3 physical references and walkable coverage, especially near MSc II, Faculty Chamber, MSc I and Gents Toilet. Verify mounted heights, offsets and per-beacon model fits for each handset. The span preview is a geometric candidate.
3. Compare phone rotation plus genuine walking and cadence-like stationary phone handling across many subjects with held-out phones. Investigate Pearson waveform matching or short-window spectral evidence only if reproducible replay failures justify their cost. Keep genuine one- and two-step acceptance explicit.
4. Profile native batch age, Dart processing, frame timing, storage and energy on real hardware. Test permission denial, Android pre-12, missing sensors, screen off and recovery. Process-death position restoration remains a future phase.
5. For an independent ChatGPT review, attach this report, `lib/engine/motion/{step_detector,step_detector_config,step_motion_session,motion_processor}.dart`, `lib/app/fusion_controller.dart`, `lib/engine/{pdr/pdr_service,fusion/sensor_fusion_service}.dart`, and the relevant JSONL/CSV traces. For geometry ambiguities, include the two original map assets and copied alignment JSON. Open the existing conversation and attach the files with **+ → Add photos & files**. This Codex session has no supported tool to append files directly to that existing chat. [OpenAI file upload guide](https://help.openai.com/en/articles/8555545-uploading-files-and-audio-to-chatgpt)
