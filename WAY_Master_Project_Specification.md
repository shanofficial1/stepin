# WAY — Flutter development starter documentation
Prepared for Shan Abdul | 5 December 2026 | specification v1.0

This is a repository-ready documentation package, not a Flutter source project or APK. It establishes the implementation contract for a fresh Android app. No existing project has been modified.

## Start on Windows (VS Code + Codex)
1. Install/verify Flutter SDK, Android SDK, Git and VS Code with Flutter/Dart and official OpenAI Codex extensions. Sign in to Codex with the ChatGPT account. Documentation: https://developers.openai.com/cookbook/examples/gpt-5/codex_prompting_guide
2. In PowerShell, in a parent directory where no `way` folder exists:
   ~~~powershell
   flutter doctor -v
   flutter create --platforms=android --org com.way.indoornav way
   cd way
   git init
   ~~~
3. Extract this archive and copy the AGENTS.md file and docs folder to the new `way` project root, beside pubspec.yaml. Keep this README as `WAY_STARTER_README.md` or merge it with the generated README rather than overwriting useful Flutter instructions.
4. Open the `way` folder in VS Code. In the Codex panel open a new local coding session (not an unrelated cloud repository). If a folder permission prompt appears, authorize only the WAY workspace. Use the initial prompt in docs/CODEX_WORKFLOW.md. Do not paste credentials.
5. Confirm the Android application ID is com.way.indoornav.way and display name is WAY. Let Codex run the foundation phase, tests and baseline build; commit a checkpoint after reviewing changes.
6. Supply the actual floor plan, measured beacon heights and physical coordinates, calibration results, and optional historical CSV recordings when requested. Do not use invented defaults for real navigation.

## Document map
- AGENTS.md — permanent agent coding policy
- docs/REQUIREMENTS.md — scope, data and functional constraints
- docs/RESEARCH.md — algorithm decisions, equations, research evidence
- docs/ARCHITECTURE.md — data flow, contracts, file structure and lifecycle
- docs/OPTIMIZATION.md — performance engineering and profiling
- docs/TESTING.md — test matrix, field validation, acceptance criteria
- docs/PROGRESS.md — actionable development backlog and checkpoints
- docs/CODEX_WORKFLOW.md — phases and prompts for reliable coding sessions

All algorithm choices are initial implementation candidates, not experimental claims. Current accuracy target is 0.5 m along the corridor; measured 2D physical error and tracking coverage must also be reported. No application code or device test has been performed yet.


---

# WAY repository instructions

## Mission
Build WAY, an original Flutter Android offline indoor navigation app (application ID `com.way.indoornav.way`). Prioritize correct positioning, false-step rejection, low latency, bounded memory and smooth independent map rendering. Start with a straight corridor represented in a 2D map; keep the design extensible to a path graph. No cloud backend, API keys, Astra DB, network positioning or background tracking.

## Read before implementing
- `docs/REQUIREMENTS.md`: authoritative confirmed scope and unresolved inputs.
- `docs/RESEARCH.md`: equations, candidate decisions, limits and references.
- `docs/ARCHITECTURE.md`: module contracts, DFD and lifecycle.
- `docs/OPTIMIZATION.md`: performance targets and measurement rules.
- `docs/TESTING.md`: acceptance tests, field protocol and metrics.
- `docs/PROGRESS.md`: current phase, evidence, blockers and next task.
- `docs/CODEX_WORKFLOW.md`: session prompts and development sequence.

## Non-negotiable rules
1. Start from a fresh Flutter project, but preserve any measured geometry, assets and real calibration data explicitly supplied by Shan. Never invent or silently replace these values. Keep example data clearly separated from production data.
2. Beacon calibration is performed in a separate experimental app/workflow. WAY consumes versioned configuration containing fitted parameters and uncertainty. Do not add runtime beacon calibration. Developer diagnostic tools may record raw observations; parameter changes are explicit configuration revisions.
3. Separate platform adapters, pure Dart positioning logic, persistence and presentation. All position calculations use metres, radians, m/s² and monotonic sensor timestamps; map pixels are only a rendering concern.
4. Build incremental testable slices. No wholesale rewrite, unnecessary framework/dependency, speculative ML model, or algorithm claims without evidence. Expose interchangeable estimator strategies and tuning parameters.
5. Never count every acceleration peak. Treat step count and signed corridor displacement separately. Phone orientation is not walking direction. Do not use planned route as proof of direction.
6. Stale, missing or unreliable BLE is not zero range. Reject invalid inputs and avoid persistent false locks. Maintain uncertainty, confidence and tracking status. Never claim that 0.5 m accuracy is achieved without real ground truth.
7. Stop app-owned BLE scanning and IMU subscriptions when app inactive or display off. Persist reliable state during active use; do not depend on a final callback on process death. Reopen with fresh localization, not continued step integration across the gap.
8. Do not use neverForLocation for BLE scanning used to infer physical position. Verify actual Android SDK/API permission requirements and plugin behavior.
9. UI must not rebuild on every sensor sample. No synchronous blocking I/O in high-rate paths. Use bounded histories and measure before introducing isolates/native code.
10. Keep diagnostics local, opt-in, bounded and exportable; no hidden data collection or upload.

## Working protocol
- At session start inspect repository, Git status, Flutter/Dart versions, installed Android targets and existing tests. Do not overwrite uncommitted user changes.
- Follow the next uncompleted phase in PROGRESS.md; if user gives a narrower task, honor it. In the initial session produce a short plan, then implement only the requested phase. Do not require approval for routine reversible implementation decisions; ask before destructive or scope-changing actions.
- Use `dart format`, `flutter analyze`, `flutter test` after each relevant phase. Build `flutter build apk --debug` when Android toolchain available; profile on real hardware when available. Report exact command outcomes, skipped checks, test limitations.
- Add tests for normal cases, invalid data, missing sensors/beacons, lifecycle races and edge cases. No fake passing tests or suppressed analyzer errors.
- Update PROGRESS.md with files changed, chosen decisions, measured results, open questions and next action. Never mark physical testing complete from simulation.
- Prefer concise explanations that teach Shan why a feature exists, plus a summary of files changed and how to test it. Avoid unnecessary research reports during coding; cite the research notes for algorithm provenance.


---

# WAY — Master requirements
Status: confirmed product scope; unresolved measurements explicitly marked.

## Scope
- Original Flutter/Dart Android app, application ID com.way.indoornav.way, name WAY. One predefined building initially, navigation along a single straight corridor represented on a 2D map; no room-interior tracking. Future junctions, wrong-turn detection and rerouting are extensibility, not mandatory initial scope.
- Fully offline navigation, map, calculation, state restoration and diagnostics. No server/database connection needed. Local configuration bundled with app; local writable storage for state and diagnostic recordings.
- ESP32 advertisement scanning (no GATT connection needed for ranging), any number of configured beacons at arbitrary fixed known x,y,z coordinates. Handle unknown devices without using them for positioning. Preserve stable configured beacon identifiers; verify identifier behavior on real hardware.
- Calibration in external tool: record actual physical distance (not ambiguous horizontal position), RSSI samples and metadata, compare models offline, manually embed validated per-beacon parameters in configuration. Repeat externally when necessary. No calibration fitting during app navigation.
- Support different Android phones and varying sensor availability, handheld portrait from upright through 45° tilt toward horizontal; do not assume phone heading equals walking heading.

## Functional requirements
| ID | Requirement |
|---|---|
| FR01 | Load and validate versioned local map, path, destination and beacon configuration. |
| FR02 | Foreground BLE scanning, whitelist known beacons, record timestamp/RSSI, handle permissions, Bluetooth unavailable and scan errors gracefully. |
| FR03 | Per-beacon causal outlier rejection, adaptive smoothing, freshness and reliability with recovery after sustained changes. |
| FR04 | Estimate distance using independently validated per-beacon models; support height-aware localization and direct RSSI positioning; retain ratio baseline only where valid. |
| FR05 | Read timestamped IMU, account for pose and gravity without double subtraction; capability-based fallback if orientation sensor missing. |
| FR06 | Detect genuine steps; reject stationary shaking, tilting, rotations, tapping, picking up phone, sitting/standing handling. Support normal/slow/fast, sideways, backward, turns, single/double steps, walking while shaking as best-effort. |
| FR07 | Estimate adaptive step length and signed along-path movement independently of phone orientation; represent ambiguous direction and stationary movement. True step may have zero along-path displacement (e.g. perpendicular step or marching in place). |
| FR08 | Fuse BLE and PDR with uncertainty; reject position jumps without permanently locking invalid state. Hold stationary position unless reliable correction. |
| FR09 | When one beacon fails, continue with valid measurements and uncertainty; when all fail during active use, PDR fallback only after initialization and with growing uncertainty. If direction/position becomes unobservable report degraded state. |
| FR10 | Show 2D map, current position, uncertainty/status, destination selection, route/distance and navigation guidance. Use path geometry, never infer travel through walls. Route is a hint, not evidence of user's movement. |
| FR11 | Separate measured, estimated and displayed position. Animate only the display layer; avoid idle marker jitter and overshoot. |
| FR12 | Save valid reliable position, path, config version, timestamp, heading/direction if known, variance and step-length state locally during active use. Stop app-owned BLE and IMU tracking on screen off/background. |
| FR13 | On app reopen/process restart, show saved position explicitly stale, obtain fresh BLE evidence; compare old/new uncertainty. Keep/refine if consistent; correct smoothly when reliable new position differs. No assumed motion while inactive; no fresh evidence means stale/unknown. |
| FR14 | Developer tools: scanner; raw/filtered RSSI, distances, confidence/residuals/age, IMU and step candidates/accepted/rejected reasons, direction and fusion/gate status, position/latency, opt-in bounded logs and export. Native step detector baseline where available. |
| FR15 | Device capability checks, appropriate Android foreground permissions, no background location/service, no network dependency. |

## Non-functional requirements
- Target along-corridor localization error within 0.5 m; evaluate median, p95, proportion <= 0.5 m and valid coverage. Target only; RSSI physics and phone/body offsets make guarantees impossible. Report physical 2D error separately from centreline projection.
- Minimize false displacement while standing, missed genuine steps and direction errors. Balance accuracy and latency. 60 FPS target on supported devices, profile in release-like builds.
- Robust offline behavior, bounded memory, minimal dependencies, modular/testable Dart, no constant polling when inactive. Accessible navigation and meaningful uncertainty.
- Actual measurements decide tuning and algorithm winner; do not use synthetic data as evidence of field performance.

## Known historical deployment notes (verify before using in production)
| Item | Prior conversation values |
|---|---|
| Corridor | 19.2 m, straight; earlier prototypes used different layouts. Verify current measured map. |
| Beacon along-path positions | 0, 9.6, 19.2 m for B1/B2/B3; actual lateral offsets and heights not supplied. |
| Destinations | MSC ~0 m; HIGH PERFORMANCE ~1.5 m; CONFERENCE ~7.75 m; SIGNAL PROCESSING ~14.3 m; FACULTY CHAMBER ~19.2 m. Verify room entrances and map orientation. |
| Historical ESP32 MACs | 30:76:F5:60:21:9A; 8C:94:DF:61:40:92; B0:CB:D8:E9:02:6A. Do not assume mapping to B1/B2/B3; verify. |
| Calibration example | A=-85.14 dBm, n=1.521, RSSI-fit RMSE=1.52 dB, R²=0.8906. Example from prior discussion; not verified for any specific beacon or phone. |
| Initial calibration distances | 1,2,3,4,5,6,7,8,10 m; optional near points 0.2/0.25 and 0.5 m, intermediate 1.5/2.5/9 m subject to physical geometry. |
| Sampling plan | 500 observations per distance per beacon across labeled sessions; independent validation recordings additional. |
| Prototype history | Prior BLE-only and fingerprinting prototypes; optional comparison baseline, not final fused app. |

## Inputs required before genuine field deployment
Actual current floor-plan asset and scale/orientation, measured x/y/z per beacon and matching IDs, phone height range, per-beacon model coefficients + validation data, test device list, real timestamped RSSI/IMU recordings with ground truth. Until provided, use labeled synthetic fixtures for unit/replay tests, not production positioning. User may add these later without blocking foundation development.


---

# Research-to-implementation decision guide
Status: literature-supported candidates and mathematical adaptations, not validated WAY results. Implement simple baselines, replay identical data, select on held-out accuracy, latency and resource use. No need to read every paper before coding.

## R1 — External beacon calibration
Fit RSSI_i(d)=A_i-10 n_i log10(d/1m)+epsilon; A_i in dBm, n_i>0. Inverse d=10^((A_i-r)/(10 n_i)) metres. Fit independently per beacon and phone/session; compare A fixed to measured 1m median vs fitted intercept. Compare log-distance, empirical power d=a(|r|/|A|)^b+c, low-degree polynomial using centered RSSI, monotone interpolation/isotonic regression. Do not extrapolate with confidence beyond calibration domain; record floor/range, residual spread per distance and receiver variation. Cross-validation by session/distance/phone, not random adjacent packets. Select model by held-out ranging MAE/RMSE then localization metrics. A high R² alone is insufficient. Save all coefficients, method, range and validation report in external config. Keep calibration app separate.

Distance sensitivity: derivative magnitude |dd/dr|=ln(10)d/(10n). Approximate range variance from RSSI variance via this derivative near small errors; wide/non-Gaussian distributions require empirical intervals. Inverting Gaussian dBm noise produces lognormal ranges; do not assume unbiased metre error. With n=1.521, a -1.52 dB error makes an estimated 5 m range ~6.29 m, illustrating the 0.5 m challenge. This is theoretical.

## R2 — Live RSSI filters
Per beacon, track last valid sample timestamp, rolling robust location/noise, sample count. Use causal Hampel (median m, MAD median |r-m|, robust scale max(noiseFloor,1.4826*MAD)); flag when |r-m|>k*scale. Start experiments with k=3 and window 3–7 recent samples, plus age limit. Replaced/flagged values are not independent fresh evidence. Store original values for diagnostics.
Adaptive timestamp EMA: alpha=1-exp(-dt/tau); filtered += alpha*(r-filtered). Candidate tau ~0.8–1.5s stationary, 0.2–0.5s walking, 0.5–1s uncertain. Tune against step response and stationary jitter. Detect persistent coherent changes and reinitialize/downweight rather than rejecting forever. Missing/expired samples excluded, not replaced with zero. Do not overfilter with multiple cascades; evaluate raw robust likelihood vs EMA.
 
## R3 — Localization, baseline and leading challenger
Let corridor p(s)=p0+s*u, 0<=s<=L; beacon b_i=(x_i,y_i,z_i), phone height h. Expected physical range D_i(s)=sqrt(||p(s)-b_i.xy||²+(h-z_i)²). Use the actual geometry directly, not a horizontal-range square root of a noisy measurement. h is supplied/estimated with uncertainty, not assumed identical to beacon heights.

For two anchors exactly at corridor endpoints and user between them, with horizontal range errors, ratio baseline s=L*d1/(d1+d2) cancels common multiplicative scale; reject near-zero denominator; clamp to [0,L]. Additive error baseline s=(w1*d1+w2*(L-d2))/(w1+w2) clamped. These formulas are derived special-case estimators, not general 2D bilateration and not universally correct for off-axis/mounted beacons. Ratio is diagnostics/baseline, not primary general strategy.

Robust distance-domain: minimize sum_i rho((d_i-D_i(s))/sigma_di) over corridor. Robust direct RSSI-domain: minimize sum_i rho((r_i-f_i(D_i(s))-b_phone)/sigma_ri). f_i forward calibrated RSSI model; if only inverse fit exists, use compatible monotonic forward model or distance baseline, not arbitrary inversion. Huber rho(e)=0.5e² if |e|<=delta, delta*(|e|-0.5delta) otherwise. Weights/scale include sample age, calibration uncertainty and obstruction; no double weighting. Initial direct RSSI-domain is leading challenger because dBm errors are often closer to additive than range errors. Optimize via bounded grid search (initial 0.1 m spacing, refine around minima) or precomputed expected RSSI per grid point per config. Keep competing minima and flat-likelihood ambiguity; no claim of grid spacing = accuracy. Benchmark against range fit, ratio where justified, and existing path fingerprint baseline if data available. Select final winner on independent sessions. Use global search for initialization/recovery and local search only when justified by confidence.

Differential RSSI: r_i-r_j cancels a common dBm offset when truly common. It cannot cancel direction-dependent obstruction; differences share errors. Prefer fitting nuisance receiver bias with a bounded/prior-constrained estimate and enough informative anchors, or use differential residuals with covariance; never count absolute and differential readings as independent.

## R4 — Body shadowing and crowds
Model r_i=f_i(D_i)+b_phone-B_i+epsilon with B_i>=0 additional attenuation hypothesis. Use prediction residual, persistent negative residual, age, packet rate, robust variance, geometry and phone-handling context. Downweight likely obstructed anchors; do not apply arbitrary fixed dB correction or classify every weak signal as crowd. Detect sustained bias and allow recovery. Phone rotation can simultaneously perturb IMU and radio; do not assume their errors are independent. Collect LOS/NLOS, crowded/uncrowded, tilted/rotated and multiple-device data. Three-advertising-channel research may not be reproducible with standard Android scan results; no channel index assumption.

## R5 — Step detection and false steps (critical)
Native Android TYPE_STEP_DETECTOR / TYPE_STEP_COUNTER are comparison baselines (optional sensor, permission required). Native detector expected latency <2s, counter up to 10s per Android docs; not guaranteed instant or perfect. Never require both detectors to agree, or double count streams. Use a custom event detector as main candidate.
- Normalize time, units and coordinate frames. With rotation quaternion q transform raw accelerometer a_w=R(q)*a_device, subtract stationary gravity vector in that convention; if using linear-acceleration sensor already gravity-compensated, transform only. Validate upright/flat stationary mean approx zero; handle unavailable rotation vector via acceleration magnitude/gravity estimate with degraded confidence.
- Use a light causal band/low-pass filter; keep time-based bounded window. Candidate from complete adaptive peak-valley cycle (not isolated peak). Amplitude A=peak-valley; adaptive thresholds from validated recent walking, with floors and bounds; refractory interval and timing plausibility. Initial evaluation roughly 0.28–2 s intervals; tune slower gait.
- Separate pedestrian state (stationary, candidate, walking, stopping/turning, unknown) and phone state (stable, tilt, rotation, handling/shake, unknown). A genuine step can occur while handling; high gyro is a feature, not unconditional rejection. Candidate score uses vertical/horizontal acceleration, magnitude, peak-valley shape, gyro energy, orientation change, cadence and waveform consistency. Do not permanently adapt thresholds/templates on uncertain samples.
- For continuous walking, use autocorrelation or normalized segment correlation of resampled cycles; for uncertain events compare constrained DTW to multiple trusted templates (normalized cumulative cost) and rolling frequency/STFT features. Walking-like rhythmic shaking can match these: use combined evidence, not a guarantee. Use rolling window e.g. 2–4s with short hop only for context, not a mandatory waiting period. DTW recurrence D(i,j)=cost(x_i,y_j)+min(D(i-1,j),D(i,j-1),D(i-1,j-1)); use bands and max bounds. Frequency evidence candidate 0.5–3.5Hz; not universal.
- Isolated 1/2 steps: complete-cycle validation + template/rotation/handling evidence; no minimum three-step rule. Accept high-confidence once valid; defer ambiguous event briefly, preserve event timestamps, deduplicate and resolve or expire. A genuine step count does not imply translation: stepping in place and sideways relative to corridor may have near-zero signed displacement.
- Start with interpretable feature rules and threshold tuning. Optional small decision tree/random forest trained on real labeled multi-phone data, split by subject/device/session, only if baseline fails. No untrained ML used in production; benchmark against native baseline.
- BLE is supporting context for actual displacement and direction, not proof of a genuine step. Never require BLE update for each step; do not double-use BLE evidence in independent fusion updates.

## R6 — Step length and walking direction
Weinberg candidate S=K*(a_max-a_min)^(1/4) with nonnegative peak-valley amplitude in consistent units, bounded physiological/experimental range. K is coefficient in compatible units; start with clearly provisional value or empirical prior, calibrate when enough high-quality reference displacement available. Adapt from net signed BLE displacement over multiple validated steps only when movement direction consistent and radio reliable; not from noisy single range. Freeze adaptation during turns, handling, uncertainty, obstruction and recovery. Compare fixed and cadence-based baselines.

For corridor, sign is not compass: evaluate hypotheses s+l_parallel, s-l_parallel, s (and allow intermediate/uncertain movement). l_parallel depends on geometry, not all step lengths necessarily along path. Compare fresh multi-anchor expected RSSI/range at candidates, previous direction and motion evidence; retain alternatives or defer if cost separation weak. PCA of horizontal acceleration finds dominant axis but has 180° sign ambiguity; corridor axis already known, PCA optional. Gyro/magnetometer orientation can aid turn/context but cannot unambiguously infer travel direction when phone rotates or user walks backward. Beacons along opposite ends often exhibit opposite range trends for movement between them, but general geometry requires predicted ranges. Do not force a direction during no radio and ambiguous IMU; increase uncertainty and show degraded status. Native sensor availability and timing differ by device.

## R7 — Fusion, jumps and recovery
For unambiguous signed step u*S, scalar state s (metres), P (m²). Predict s_minus=s+delta_s; P_minus=P+Q (include step length/sign uncertainty, elapsed time). With fresh independent BLE position z and variance R: innovation nu=z-s_minus; V=P_minus+R; K=P_minus/V; s=s_minus+K*nu; P=(1-K)*P_minus, constrain to corridor with honest uncertainty. Use finite floors, no zero/NaN variances. BLE estimator uncertainty from held-out errors, curvature/multiple modes and freshness; not merely RSSI variance.
NIS=nu²/V; ideal scalar Gaussian 95% gate 3.84 (tune for real residuals). Downweight or reject inconsistent isolated observations, log reason. Multiple sustained fresh geometrically consistent observations can trigger global recovery; no permanent deadlock. Stationary hold, but allow actual evidence-based correction; distinguish filter's estimate vs display. Do not independently apply direction evidence from same BLE measurements and then reuse it as independent high-confidence correction: use one joint hypothesis likelihood or conservative covariance.
Scalar Kalman starting baseline only for unimodal position; if sign or localization multimodal, compare discrete corridor grid posterior with step transition hypotheses; bounded 1D grid often simpler than EKF/UKF/particle filter here. EKF for raw nonlinear observations if useful, PF for later path graph branch ambiguity. Complementary filter as baseline. Report loss of observability instead of infinite drift. No PDR startup without initial reliable position.

## R8 — Restoration and smooth UI
Persist reliably estimated state on active operation, version and timestamp. Screen off/background: stop app-owned acquisition, no step catch-up. On resume use global fresh radio localization, age prior; compare difference with combined uncertainties (assuming independent errors only where justified). Old stale state not a constraint if elapsed/movement unknown. If new fix consistent, refine; if different and reliable, update estimate and animate known display transition (small correction); for large/unknown relocation fade/reanchor so it doesn't imply traveled route. If no reliable fix, show stale with age or unavailable. Never feed animation into estimator. Compare short interruptible tween vs time-based/One Euro filter for rendering only.

## Evidence and references (selected primary publications and official sources)
- Lee, Choi & Lee (2015). Step Detection Robust against the Dynamics of Smartphones. Sensors 15(10), 27230–27250. https://doi.org/10.3390/s151027230 — adaptive magnitude and timing; not proof for all WAY shakes.
- Huang et al. (2024). Context-assisted personalized pedestrian dead reckoning localization with a smartphone. https://doi.org/10.1080/10095020.2024.2338225 — DTW/STFT false-step elimination and personalized length; external position reference differs from WAY.
- Milano et al. (2024). BLE-Based Indoor Localization: Analysis of Some Solutions for Performance Improvement. https://doi.org/10.3390/s24020376 — compares conditioning/ranging/localization, complex environment; performance depends on combination and channel availability.
- Rajagopal et al. (2016). Beacon Placement for Range-Based Indoor Localization. https://www.niranjini.com/Niranjini_files/rajagopal2016beacon.pdf — map/coverage can resolve two-range ambiguity; acoustic-oriented assumptions; not derivation of ratio formula.
- Agarwal et al. (2021). DeepBLE: Generalizing RSSI-based Localization Across Different Devices. https://arxiv.org/abs/2103.00252 — device variation, adaptation. Deep network not selected for first implementation.
- Deng, Fu & Wang (2018). An IMU-Aided Body-Shadowing Error Compensation Method for Indoor Bluetooth Positioning. https://doi.org/10.3390/s18010304 — body shadowing motivates reliability/attenuation modeling.
- Android motion sensors: https://developer.android.com/develop/sensors-and-location/sensors/sensors_motion
- Android Bluetooth permissions: https://developer.android.com/develop/connectivity/bluetooth/bt-permissions
- Android sensor overview/lifecycle: https://developer.android.com/develop/sensors-and-location/sensors/sensors_overview
- Flutter DevTools: https://docs.flutter.dev/tools/devtools/performance
- Flutter performance best practices: https://docs.flutter.dev/perf/best-practices
The first six publications' identity/relevance were checked against available search results on 5 Dec 2026; not every full equation/results section was independently reassessed. Verify precise claims before academic submission. Formulas above include standard mathematics and original WAY-specific engineering adaptations; do not attribute those adaptations as exact published methods.

## Decision register
| Component | Implement first | Challenger/condition |
|---|---|---|
| RSSI calibration | per-beacon fitted log-distance | held-out polynomial, power, monotone; external |
| Signal filter | Hampel + timestamp EMA | raw robust estimator, median baseline |
| Localization | robust RSSI-domain / bounded grid | distance-domain WLS, ratio, fingerprint |
| Step detector | adaptive peak-valley + inexpensive motion features | DTW/STFT only if helpful; optional ML |
| Direction | signed hypotheses along path | optional world-frame/PCA evidence |
| Step length | bounded Weinberg candidate | fixed/cadence models; high-confidence adaptation |
| Fusion | scalar Kalman when unimodal | discrete 1D posterior when ambiguous |
| Crowds | reliability/downweight & recovery | receiver bias/differential, validated NLOS |
| Rendering | independent short interpolation | adaptive One Euro if lag/jitter improved |
| Recovery | versioned snapshot + fresh global localization | no background tracking |


---

# Architecture and DFD
## Design
Single corridor = scalar coordinate s in [0,L]. Map position p(s)=p0+s*u, with u a normalized path vector. Maintain signed displacement, confidence, and map coordinates independently from pixels. Use an interface for future graph segments; do not implement unnecessary multi-floor/general SLAM.

```mermaid
flowchart TD
  B[ESP32 BLE beacons] --> A[Acquisition]
  I[Phone sensors] --> A
  A --> S[Signal processing]
  S --> P[Position estimation]
  C[(Local configuration)] --> P
  P --> H[(Last reliable state)]
  H --> P
  C --> N[Navigation]
  P --> N
  U[User] -->|Destination| N
  N --> V[Map visualization]
  C --> V
  V -->|Position and guidance| U
```

Level 0 context: User sends selected destination; receives position and navigation guidance. ESP32 sends BLE advertisements. If phone hardware is considered outside the app software boundary, include smartphone sensor measurements as a third entity at Level 0 for formal balancing; otherwise document phone sensors as an internal hardware adapter in all diagrams. Preserve the user's existing academic DFD notation preferences (equal circular processes, equal rectangular entities, open-sided stores with divider, no visible numbering). The flow above is a technical architecture illustration, not a Gane–Sarson symbol set. Configuration is read-only at runtime; separate external calibration is deliberately not a process.

## Module boundaries (proposed folders, adapt to actual generated structure)
```text
lib/
  main.dart
  app/                  app shell, permissions and lifecycle coordinator
  config/               schema, loader, validation, immutable site config
  domain/               immutable measurements, state, path, destination
  infrastructure/
    ble/                Android scanning adapter
    imu/                sensor adapter, optional native bridge
    storage/            atomic snapshot and bounded log storage
  engine/
    rssi/               per-beacon quality and filter
    localization/       range/rssi/fingerprint strategies, geometry
    motion/             orientation, candidate and step validation
    pdr/                length and signed direction hypotheses
    fusion/             Kalman/robust correction, recovery modes
    navigation/         path route and arrival
  presentation/
    map/                static map painter, marker and route overlay
    navigation/         destination and guidance
    developer/          step test, scanner, diagnostics, export
assets/config/          measured config, separate test fixtures elsewhere
test/                   pure unit and widget tests
integration_test/       device/lifecycle integration
docs/                   master specification
```

## Data contracts (not code)
| Record | Essential fields |
|---|---|
| BeaconConfig | stable id, x/y/z metres, model type, coefficients, valid range, noise estimate, calibration version/phone metadata |
| BuildingConfig | schema/site version, path endpoints/metres, map asset/transform, destinations, beacons, optional phone height estimate |
| BleObservation | id, raw dBm, monotonic timestamp, session id |
| BeaconEstimate | filtered dBm, physical range estimate optional, variance, sample age/count, obstruction flag, quality and rejection reason |
| ImuObservation | timestamp, accelerometer m/s², gyroscope rad/s, rotation quaternion or gravity vector, capability/time alignment |
| StepCandidate/StepEvent | stable event id, onset/end/decision time, peak/valley and cadence, motion confidence, reason, estimated length/variance |
| LocalizationResult | position s, optional alternative mode(s), measurement variance, likelihood/residual, contributing beacon IDs/age |
| TrackingState | s, variance, signed direction/hypotheses, timestamp, status, last reliable update, session/config version |
| RenderState | display position and status only; not a feedback input |
| PositionSnapshot | schema/config version, reliable s, variance, optional direction/length state, saved wall time for staleness, no raw historical monotonic timestamps reused on restart |

## Execution
BLE and IMU adapters deliver independent monotonic events. Normalize units and clock origins; align orientation samples by timestamp, not arbitrary last callback. Engine serializes state mutations; define tie ordering, reject duplicates/out-of-order stale events and cap buffers. BLE updates run on new usable data or bounded coalescing interval; IMU events drive candidate steps; do not count a step twice or reuse a packet as fresh evidence. Static map asset and marker paint separate. No feedback from displayed position.

Tracking modes: INITIALIZING (no live claim), TRACKING, DEGRADED (partial observations), RECOVERING (persistent inconsistency), PAUSED/STALE, UNAVAILABLE. If no unique BLE solution, preserve uncertainty or modes; never pretend confidence. Motion state and radio health are independent.

Lifecycle diagram:
```mermaid
stateDiagram-v2
  [*] --> Initializing
  Initializing --> Tracking: reliable fresh localization
  Initializing --> Degraded: ambiguous or missing observations
  Tracking --> Degraded: loss of evidence
  Degraded --> Tracking: evidence restored
  Tracking --> Recovering: sustained disagreement
  Recovering --> Tracking: consistent new fix
  Tracking --> Paused: inactive or display off
  Degraded --> Paused: inactive or display off
  Recovering --> Paused: inactive or display off
  Initializing --> Paused: inactive or display off
  Paused --> Initializing: active, display on
```
A single lifecycle coordinator idempotently starts/stops adapters and increments session generation; discard delayed callbacks from older generations. Check display state explicitly if Flutter lifecycle alone is insufficient on target device. Do not infer that Android hardware stops system-wide; stop app-owned subscriptions/work. Persist last reliable state periodically/debounced and on best-effort pause. On resume clear raw filter history and in-flight steps, increase prior uncertainty, acquire fresh packets, compare global candidate with stale state. Never require prior gate to accept a valid large relocation after inactive period.

## Configuration validation
Unique IDs, finite coordinates, positive path length and model parameters, known units, valid bounds, nonnegative noise, correct map transform and destination access. Do not silently clamp impossible calibration inputs into fake certainty. Legacy snapshots with incompatible config version invalidated or explicitly migrated. Keep example fixtures out of runtime builds or clearly mark demo mode.

## Local diagnostics
Use bounded data recorder activated by developer; record raw and filtered streams, timestamps, acceptance/rejection, ground-truth annotation and config/version. Exports CSV/JSON through Android share/save flow on user action. Feature disabled by default; no automatic upload. Keep logs outside estimation hot path using coalesced writes.


---

# Performance engineering
Correctness first, then measure, then optimize. A high refresh rate does not imply accurate or timely position updates. Performance targets below are provisional engineering budgets, not measured results.

## Budgets and measurements
| Item | Initial target or check |
|---|---|
| UI | 60 FPS on 60 Hz devices (16.67ms per frame); track p95 build/raster time, missed frames and jank; use refresh-aware budgets on other devices |
| Step processing | 50 Hz IMU initially, tune 25–100 Hz based on accuracy/energy; record sensor arrival, candidate closure, decision and display timestamps |
| Step response | aim p95 <=300 ms from completed ground-truth step to accepted event for clear walking; do not include uncertain cases without reporting deferral/miss separately |
| BLE | continuous foreground scan only when needed, adapt per timestamp; measure packet arrival/age, coalescing and fix delay |
| Estimator CPU | aim p95 <5ms per ordinary update on target hardware; benchmark global recovery separately |
| Animation | target 150–250ms interruptible correction, measure perceived lag; avoid double smoothing |
| Memory | bounded sample buffers, bounded diagnostic queue/log quota; no growth on 30-minute session |
| Idle/background | no app-owned sensor/scan/animation timers while inactive; verify on real device |
| Battery | compare 30min matched runs baseline vs candidate; log device, screen brightness, scan mode, sensor rate and thermal conditions. No fabricated battery target. |

## Hot-path practices
- Immutable configuration cached once; precompute corridor geometry and expected radio values when helpful. Grid score O(beacons*grid points), use bounded candidate search/early coalescing when valid; avoid sorting all beacons per packet.
- Bounded ring buffers per beacon/IMU; small windows can use straightforward median sort on copied bounded samples; profile before complex streaming median. Use typed arrays/reuse scratch buffers only when allocation measurements justify. O(1) rolling updates for EMA and statistics if stable.
- Time-based timestamps; event-driven updates, not frame-rate localization. Bound pending queues; coalesce BLE safely but never silently drop step events; log gaps and invalidations.
- Conditional expensive DTW/STFT; run only on uncertain candidates and bounded windows. Avoid per-sample FFT/ML inference. Use Dart isolates or Kotlin only when benchmark demonstrates benefit after marshaling costs; don't spin up isolates per event.
- Single owner of estimator state; deterministic replay. Avoid redundant subscriptions, async race-induced duplicates, repeated scan start/stop; cancel and release on lifecycle.
- UI: static map and dynamic marker/route separate repaint boundaries; use Listenable/ValueNotifier or equivalent local state and CustomPainter repaint rather than rebuilding app root. Reuse path geometry. Avoid decoding image or synchronous file I/O per frame. Avoid saveLayer, excessive clipping/shadows; profile.
- Save snapshot on debounced reliable updates, not per IMU sample; atomic replacement, version check. Opt-in logging asynchronous/batched with capped queue, sampling and dropped-log counters.
- Keep plugin count small, pin compatible versions in application lockfile, check permissions and actual device support. No Firebase/network/background plugins for core function.

## Profiling protocol
1. Establish baseline device(s), OS, Flutter/Dart and app commit/config versions.
2. flutter analyze; flutter test; flutter build apk --debug (where Android SDK available).
3. flutter run --profile on physical Android, use DevTools Performance, CPU Profiler and Memory views, add timeline spans for scanner, filter, step validator, localizer, fusion and frame.
4. Compare same replay file and route with same config on each candidate. Record median/p95/p99 timing, allocation and CPU, missed frames, energy and accuracy. Report hardware and sampling frequency.
5. Optimize measured bottleneck, rerun same benchmark and verify accuracy/latency regressions. Prefer simple changes; no claims based on debug mode.
Official guidance: https://docs.flutter.dev/tools/devtools/performance and https://docs.flutter.dev/perf/best-practices.


---

# Test and acceptance plan
## Automated tests (required per module)
| Area | Representative cases |
|---|---|
| Configuration | invalid/nonfinite coefficients, duplicate IDs, zero path length, missing heights, map scale and snapshot version mismatch |
| RSSI | constant, isolated spike, zero MAD, genuine sustained change, irregular intervals, stale packets, dropout/recovery, invalid IDs |
| Distance | known model examples, inverse monotonicity, calibration bounds, height-aware expected range, zero/near range guarded |
| Localization | on-axis two-anchor ratio/LS, arbitrary off-axis/height, unequal reliability, symmetrical ambiguity, single/zero beacon, all anchors blocked, endpoints |
| Orientation | synthetic gravity upright/45°/horizontal, rotated device frames, no double gravity removal, absent rotation sensor, timestamps |
| Steps | annotated synthetic/replay normal, slow/fast, handling/shake/rotation, isolated step, two steps then stop, walking while shaking, duplicate timestamps and stream gaps |
| Direction | forward/back, phone turns without travel turn, marching in place, lateral step, ambiguous sign, BLE dropout |
| Fusion | stationary drift, credible step, missing BLE, one bad anchor, growing P, innovation gate, sustained recovery, nonfinite input, correlated evidence not double counted |
| Lifecycle | pause/resume repeatedly, display off, permission denial, Bluetooth off, callbacks after stop, restart without snapshot, corrupt/old snapshot, long gap & moved, no fresh BLE |
| Rendering | static map stability, marker interruption, no out-of-bounds, large reanchor, stale indicator and accessibility |
| Diagnostics | export only on request, caps on memory/log storage, dropped events, recording off by default |
Pure domain tests run without physical sensors. Inject fake clock and adapter, deterministic replay. Widget/integration tests complement physical tests. Do not mark hardware acceptance from mocks.

## Field protocol
Use independently measured corridor marks and synchronized video/manual ground-truth annotations (respect privacy), tape measure and timestamp landmarks. Collect raw sensor events and BLE separately with a shared monotonic clock or documented alignment. Record phone model, OS, orientations, approximate phone height, beacon identifiers/positions/power, crowd status, session and config version. Reserve independent calibration/validation/test sessions; leave phones/users out for generalization tests; no adjacent-row random leakage. Preserve raw immutable recordings and reproducible evaluation script later.

| Scenario | Suggested initial trial |
|---|---|
| stationary at each marked point incl. near/between beacons | 60s per pose/condition |
| phone shake slow/fast/rhythmic, tilt/rotate, tap/scroll, pick up | 60s or 30 repeats per action |
| slow/normal/fast forward and backward/sideways walking | 100 ground-truth steps per gait or repeated safe routes |
| 1 and 2 steps then stop | 30 trials per condition |
| walking while shaking and turning phone straight | repeated annotated routes |
| stepping in place or lateral to centreline | repeated short trials; count steps separately from path displacement |
| crowded/uncrowded and partial human obstruction | same marked route, repeat sessions |
| one beacon missing; all missing for 5/10/20s during active use | staged trials with logs |
| screen off/no movement, off/moved, app killed, phone reboot | known old/new marks, fresh time-to-fix |
| different Android phones | repeat baseline and critical scenarios; record sensor support |

## Metrics
- Event matching: correlate detected steps to ground truth one-to-one within predeclared timestamp tolerance; TP/FP/FN; precision=TP/(TP+FP), recall=TP/(TP+FN), F1, false steps per stationary minute, isolated-step recall, latency distribution. Undefined denominators report N/A. Count error alone can hide cancellation.
- Position: e_s=|s_hat-s_ground|; 2D physical Euclidean error separately; MAE/RMSE/median/p95 and fraction <=0.5m; valid coverage/unavailable time, first fix and restart recovery times, direction accuracy and stationarity jitter/drift. Report conditions separately; no omission of failed localization. Accuracy target suggested operational interpretation: aim >=95% valid estimates within 0.5m, with coverage reported; user has not confirmed a mandatory percentile threshold.
- Performance: frame timing, CPU p95, memory trend, battery matched runs, step/fix/display latency; report missing events and unresolved hypotheses.
- Acceptance rule: tests green and no lifecycle leaks; field results transparently reported. Do not label target achieved without real data meeting stated criterion. Prioritize eliminating false navigation displacement, not only apparent step-count accuracy.

## Ablations
Same dataset: native detector vs adaptive candidate vs motion features vs DTW/STFT; raw vs median/Hampel vs adaptive EMA; log-distance vs alternate models; distance vs RSSI vs fingerprint; BLE-only vs PDR-only vs fused; common offset compensation vs none; rendering interpolation vs adaptive filter. Select simplest non-inferior approach on held-out metrics and device performance.


---

# Development progress
Created 5 Dec 2026. Phase 0 documentation complete; no Flutter app source, APK, hardware tests or measured performance exists in this package.

| Phase | Work | Status |
|---|---|---|
| 0 | Confirm requirements and prepare docs | Done |
| 1 | Fresh Flutter Android shell, dependency choices, Git, config schema + fixture, unit tests | Next |
| 2 | BLE adapter, Android permissions/lifecycle, scanner diagnostics | Pending |
| 3 | RSSI quality/filter and calibration model readers + replay tests | Pending |
| 4 | Direct RSSI/range localizers, geometry, baseline ratio | Pending |
| 5 | IMU orientation/gravity and step-test diagnostics | Pending |
| 6 | Step detection & false-step validation + length/direction | Pending |
| 7 | Fusion, uncertainty, gating/recovery and dropout | Pending |
| 8 | Map, destinations, navigation, independent marker rendering | Pending |
| 9 | Snapshot and relocalization + inactive lifecycle verification | Pending |
| 10 | Diagnostic recording/export and integration tests | Pending |
| 11 | Real-device profiling, calibration & field experiments, tuning | Pending |

## Open inputs
- Confirm actual floor-plan and coordinate scale, current beacon IDs/xyz heights, calibration coefficients/validated noise by beacon and phone.
- Real IMU/BLE ground truth. Hardware cannot be simulated as evidence.
- Android SDK/Flutter versions and available physical devices; inspect local environment before choosing plugin versions.
- Exact tolerance/coverage and device performance acceptance criteria after field results.
 
## Session record template
Date / commit / phase:
Work completed:
Files modified:
Tests and commands (actual outcomes):
Evidence and measured metrics (or not measured):
Decisions and reasons:
Known limitations/blockers:
Next task:


---

# Codex development workflow
Use the local VS Code Codex extension or local workspace-capable Codex client. The app itself is offline; development-time dependency installation and Codex may need internet. Do not assume chat history is transferred, read repository docs. The docs do not require an external database.

## Initial prompt (copy into Codex)
> Build a completely new WAY Flutter Android app using this repository's AGENTS.md and all docs. Read them first. Inspect the local Flutter/Android environment and Git status. This is a fresh project, not a rewrite of an old prototype. Begin Phase 1 in docs/PROGRESS.md: verify package ID com.way.indoornav.way and app name WAY, establish simple modular architecture, config schema and validation with separate synthetic fixtures, establish tests and basic shell. Keep all core positioning offline and no background scanning. Do not invent measured beacon data or implement all algorithms in one session. Give a concise plan, implement the phase, run dart format, flutter analyze, flutter test and an Android debug build if available. Update PROGRESS.md with actual results and next task. Explain each choice briefly; flag environment and real-world validation limits.

## Next-session prompt
> Read AGENTS.md, all relevant docs and the current PROGRESS.md. Inspect Git status. Continue the next uncompleted phase only. Keep changes small and testable. Add tests for normal and failure cases, run available checks, update PROGRESS.md. Explain actual changes and any unresolved requirements. Do not mark device tests complete without performing them.

## Step-detector prompt (phase 5/6)
> Implement the orientation/gravity adapter and genuine-step engine in stages. Pure Dart processing with timestamped events and replay/tests. Adaptive peak-valley candidate detector; independent phone/pedestrian motion states; gesture rejection, isolated-step mode, bounded correlation and motion features. Compare native Android detector as optional baseline, no duplicate count. Add step-test diagnostics: raw/processed axes, candidate/accepted/rejected counters/reasons, rotation and timestamps. DTW/STFT conditional only after baseline measured; no untrained ML. Validate synthetic fixtures and request real sensor data for tuning. Do not claim zero false positives or 0.5m accuracy.

## Localization prompt (phase 3/4)
> Read RESEARCH R1–R4. Build per-beacon filter with timestamp-aware EMA and Hampel recovery, config model evaluation and uncertainty. Implement robust direct RSSI localization along the corridor with known arbitrary beacon xyz and optional bounded receiver offset; range-domain and two-beacon collinear ratio as explicit comparison baselines. Keep ambiguity, missing-beacon and stale data handling. Test geometry, invalid data, outliers and dropout; benchmark on deterministic fixtures. Do not invent actual calibration values.

## Fusion prompt (phase 7)
> Combine validated signed step displacement with fresh geometric radio estimates. Implement uncertainty-aware scalar Kalman when unimodal, alternative direction hypotheses when ambiguous, innovation gating and sustained-evidence recovery. Avoid using the same BLE evidence twice as independent information. Separate genuine step count from along-path movement. Test stationary handling, wrong prior, dropout, ambiguous direction and recovery. No fixed guarantee from synthetic data.

## Performance/review prompt
> Profile this module against docs/OPTIMIZATION.md using real device profile mode when available; otherwise run deterministic replay benchmarks and label them accordingly. Find measured hot paths, optimize only those, preserve behavior, compare before/after with same data. Inspect rebuild scope, bounded buffers, timestamps, lifecycle cancellation, logging, no network/background work. Run tests, report metrics and limitations. Update PROGRESS.md.

## Practical working routine
- Use one focused task/session per phase. Review diffs before Git commit; preserve current working changes.
- If hardware testing needed, run `flutter devices`, `flutter run` for debugging and `flutter run --profile` for profiling on a selected device. Build APK with `flutter build apk --release` only after tests and appropriate signing setup; development debug APK is not a production release.
- For real calibrations, provide CSVs/config (no secret credentials) and ground truth. Keep large recordings outside Git unless intentionally versioned; commit schemas, fixtures and experiment summaries.
- For a new conversation, repository docs + PROGRESS.md are the handoff. Request specific changes, not entire app regeneration.
