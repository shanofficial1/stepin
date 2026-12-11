# Test and acceptance plan

## Current Android trial workflow

1. Open **Map Coordinate Inspector**. Preview the inferred common span or use visual taps to mark B1 at the top and B3 at the bottom. Confirm that the B2 reference is halfway. Read the displayed source span and save only once the endpoints match field references. Repeat after restart and verify the saved state. Select each room and confirm only a verified threshold or an observed corridor access. Check that an inaccessible threshold does not produce guidance.
2. Use **Step Test** with an activity label and a manually counted step total. Repeat stationary shaking, shivering, isolated rotations on each axis, tilt and random handling in several grips. Use genuine single, double, slow, normal and quick steps, including sideways and walking with rotations or shaking. Save both the raw JSONL and the synchronized CSV for failures.
3. Select a validated destination on the map, then open **System Test** and tap **Start**. Walk the independently measured B1 → B2 → B3 → B1 route. Repeat stops, missing-beacon conditions, obstructed runs, destination changes and arrival. Observe synchronized BLE-only, PDR-only and fused values. **Stop** saves locally. The **Reset diagnostic counters** action leaves positioning intact. Use export to share the CSV with the map alignment and independent ground-truth labels.
4. Record per-activity one-to-one step precision/recall, false steps per minute, latency, and per-estimator error/drift/recovery/coverage. The [full device scenario matrix and evaluation procedure](CHATGPT_REVIEW_REPORT.md#j-validation-and-phone-testing) gives expected results per subsystem.

The 11 Dec 2026 run passed 195 deterministic tests. No Android device or emulator was present for field checks. The results do not qualify the physical 0.5 m accuracy target.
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

### Measured floor-plan integration

- `test/config/building_site_test.dart` checks production asset loading, measured polygons and opening adjacency, proportional dimensions, nonzero viewBox offsets, reversed coordinate conversion, corridor discrepancy handling, reference storage and versioning, and invalid or unconfigured beacon inputs.
- `test/presentation/building_map_test.dart` renders the actual SVG, checks room outlines while alignment is pending, and verifies marker, threshold, route and beacon positions with test-only reference points. It exercises marker interruption, held display and the coordinate inspector. Existing camera tests cover pan, pinch and bounds. Existing production controller replays exercise paused and retired BLE/IMU sessions and fresh localization.
- On 6 Dec 2026 the full deterministic suite passed 172 tests, analysis found no issues, and the debug APK built successfully. Physical coverage and latency remain pending. [Integration results](PROGRESS.md#measured-map-and-beacon-integration-for-6-dec-2026)

### Android installation and map trial

1. Connect the device and check `flutter devices`. Build with `flutter build apk --debug` and install with `flutter run -d <device-id>`. Use the app with Wi-Fi and mobile data off, Bluetooth on and Android permissions granted from **Developer Tools → BLE Scanner**. WAY uses scan results for physical location, so Android's location permission applies alongside Nearby Devices on Android 12 and newer. [Android Bluetooth permissions](https://developer.android.com/develop/connectivity/bluetooth/bt-permissions)
2. Open the first-floor plan. Pan and pinch around door thresholds, keeping **Search rooms** fixed. Search for all nine room names. In **Map Coordinate Inspector**, tap a known threshold, check its Roomino coordinates and opening ID, and copy coordinates. Stage the B1 and B3 references with taps, check the B2 preview, then save the alignment. Verify the alignment message, reference preservation after restart, and centreline length against an independent tape measurement. Verify each suggested entrance before enabling room guidance.
3. Enable **Beacon positions** in the inspector menu and check the projected 0.0, 9.6 and 19.2 m references. Use **Map and Beacon Configuration** and **BLE Scanner** to confirm all advertised MACs and verify that signal quality and provisional fit status are visible. After obtaining a live fix, walk to both corridor ends and a confirmed room entrance. Compare reported positions with independent marks and record latency, error and coverage.
4. Stand and rotate or shake the phone. Walk isolated steps. Power off one beacon and then all beacons during an active trial, and restore them. Record drift, staleness and recovery. Press Home or turn the display off, move to a known mark, and resume. Check that the old fix appears held until fresh evidence arrives and that no steps accumulated across the gap. Repeat using `flutter run --profile -d <device-id>` for frame and latency measurements.

### Phase 9 destination guidance

- The deterministic suite covers aliases, provisional and disabled listing, multiple entrances, configuration round-trips, wall-intersection rejection, routing both directions, separate transverse distance, arrival dwell and evidence deduplication, cancellation, destination changes, and insufficient or stale position evidence. Widget checks exercise route alignment through pan and pinch, compact guidance, the accepted route origin, and independent marker interpolation and SVG rendering.
- On 6 Dec 2026, analysis reported no issues, all 185 tests passed, and the debug APK built successfully. [Phase 9 results](PROGRESS.md#phase-9-destination-guidance-for-6-dec-2026)
- On Android, confirm the measured B1 and B3 centreline coordinates and at least one surveyed threshold. Select the verified entrance and both corridor endpoints. Walk each direction toward and then away from a target, occasionally rotating the phone without changing course. At the marked access point, wait for fresh radio evidence and verify that arrival is announced once. Repeat a noisy near miss, a walk past the threshold and a hold after BLE loss. In **Navigation Debug**, compare the accepted position, remaining distance, movement direction, confidence, arrival state and route geometry against the measured marks. Pan and zoom during an active route, then change destinations and cancel. Record frame timing and guidance latency in profile mode.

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
