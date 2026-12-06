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
