# WAY submission build

13 December 2026

The updated build adds [Settings → Distance Calibration](DISTANCE_CALIBRATION.md). The original experimental profile is now the default and B3 uses the updated hardware address. The fingerprint archive retains its historical B3 data.

## Phone setup

Install the Android debug build. On the map, use **Enable indoor positioning** when prompted. Allow precise location and, on Android 12 and later, Nearby devices. The map also offers a way to open Android settings when Bluetooth or location services are off. WAY uses the advertisements to infer physical position and scans while the app is active. [Android Bluetooth permissions](https://developer.android.com/develop/connectivity/bluetooth/bt-permissions)

Open **Developer Tools → Map Coordinate Inspector** and verify the two corridor endpoints on site. Check B1 at the High Performance and MSc II partition, B3 at the verified Faculty Chamber end, and B2 at the midpoint against the A11 middle light. Confirm a room's corridor access before routing to it. Use **Search rooms** to choose a confirmed destination. Guidance uses corridor distances and pauses when position confidence is inadequate. Use the route's cancel control to end guidance.

## Implemented positioning pipeline

- **Steps.** The default Relaxed Adaptive Step Detector uses Android linear acceleration when available, otherwise the accelerometer. The rotation vector provides world vertical and horizontal motion. A magnitude fallback handles missing orientation. Each axis has a time-based baseline and short smoothing. The detector picks one shared peak–valley candidate, checks its amplitude and return, and rearms after a 330 ms peak refractory period. A valid isolated movement can count without a cadence or multi-step requirement. Gyroscope activity is available for diagnostics and does not veto a cycle. The default displacement is a configurable 0.50 m. Revision 2 is selectable as fallback. Step Test can compare both alongside the existing revisions, synchronized cycle experiment and native hardware sensors.
- **BLE.** Each configured identity keeps its own accepted rolling window, last valid reading, raw variance and range model. The filter uses a rolling median, Hampel rejection against median absolute deviation, one adaptive EMA, a small deadband and a time-based slew limit. A new band of coherent RSSI readings must last at least 350 ms and contain three readings before the filter accepts the shift. The filtered value then approaches it at the configured rate. After a lost-signal gap, the new session starts with fresh history. Movement supported by multi-beacon evidence shortens the EMA time constant and lowers the RSSI deadband.
- **Direction and fusion.** The corridor estimate proposes a sign. Fresh calibrated range trends from at least two beacons corroborate it against their geometry, including the sign change when passing B2. A single conflicting round cannot reverse a committed direction. Credible stationary range evidence produces zero longitudinal displacement for a detected step. Uncertain steps leave alternatives in the fusion state while the map holds its displayed position. Short radio outages can use recent direction, with growing uncertainty. The fusion estimate owns the map position and remains bounded to the corridor. BLE supplies corrections with configurable walking-speed and innovation limits.
- **Large corrections and reopening.** A candidate large jump stays separate from the displayed fix until fresh estimates meet both the agreement requirement and a 2.4 s evidence span. Weak or inconsistent evidence resets validation. The cooldown suppresses repeated relocations. The latest reliable position is replaced atomically in local app storage, including path ID, UTC timestamp, confidence, direction and per-beacon diagnostic values. Writes are throttled to about three seconds and may flush on inactivity. On reopen, the saved position appears as last known and supplies no live signal data or travel prior. PDR waits for fresh BLE validation. A consistent fix retains the marker and a confirmed relocation animates smoothly.
- **Calibration and diagnostics.** The original three ESP32 identities and RSSI-distance coefficients remain in the site configuration. The **Fingerprint calibration** page uses the shared BLE stream, records raw readings at a supplied corridor distance and exports CSV. Its diagnostic nearest-match reference uses 32 usable profiles from the supplied November fingerprint session, covering 0–15.5 m with at least two matching beacons. Production fusion uses calibrated ranging. **System Test** displays current RSSI, range, weight, accepted steps, movement evidence, BLE/PDR/fused values, saved position, pending correction and relocalization. Existing experiments, comparison modes and exports remain available.
- **Rendering and lifecycle.** The plan has separate repaint boundaries for SVG, markers, routes and entrances. The map subscribes to displayed fixes, and route guidance consumes the same fusion state. Pan and zoom reuse the decoded vector asset. Accepted small corrections avoid restarting the marker tween for small target changes. Foreground scanning and motion share the existing Android pipelines. Pausing stops acquisition and tracking timers.

## Default settings

Use **Developer Tools → Navigation settings**, save and relaunch WAY to apply new values.

| Setting | Default |
|---|---|
| Navigation step detector | Relaxed Adaptive, with Revision 2 fallback |
| Step length | 0.50 m |
| RSSI median window and outlier threshold | 5 readings and 3 robust deviations |
| Stationary EMA and motion EMA | 0.85 s and approximately 0.44 s |
| Slew rate | 5 dB/s, equivalent to 1 dB per 200 ms |
| Stationary position deadband | 0.38 m |
| Minimum direction confidence | 0.52 |
| Maximum walking speed | 2.2 m/s |
| Large innovation threshold | 1.5 m |
| Jump and relocalization validation | 2.4 s of evidence |
| Large correction cooldown | 4 s |
| Beacon stale and lost timeouts | 2.2 s and 5 s |
| Position update interval | 200 ms |
| Normal marker animation | 210 ms |
| Map zoom limits | 0.8×–4× |

## Floor-plan evidence

The original SVG and its 15,300 × 24,700 mm coordinate extent are preserved. The tracking chainage is 19.2 m, with B1 at 0, B2 at 9.6 and B3 at 19.2 m. No independently confirmed SVG endpoints or A11 coordinate were available in the repository, and the phone's private inspector settings were unavailable for inspection. The visible shared-span guide is provisional. The opposing source wall segments are about 18.389 m and 20.143 m. Reading the drawn MSc II/High Performance divider and the far Faculty Chamber edge literally suggests roughly 18.3–18.4 m along the SVG vertical axis. Those landmarks alone do not resolve the approximately 0.8–0.9 m difference against the measured chainage. The app retains the survey's 19.2 m and the original SVG. The inspector can confirm a visual alignment and disclose the span difference.

Six rooms have suggested door openings requiring confirmation. Faculty Chamber, MSc I and Gents Toilet lack a uniquely associated exported opening and require verified corridor access. Guidance can use confirmed access assignments. A route through a wall or an unconfirmed door is withheld.

## Acceptance evidence

`flutter analyze --no-pub` found no issues. `flutter test --no-pub --reporter expanded` passed all 238 tests with the local sensor replay corpora enabled. The deterministic tests cover RSSI shifts, independent beacon history, direction across the midpoint, snapshot validity, fresh relocalization, unstable jump rejection, isolated motions and the map, navigation and diagnostic workflows.

`flutter build apk --debug --no-pub` built the original submission APK. Android's `apksigner verify --verbose` verified its signature. Inspection confirmed the packaged original floor plan, beacon configuration and experimental score asset. The active APK path and checksum are documented with the [later calibration build](DISTANCE_CALIBRATION.md#build-and-checks).

The relaxed detector returned 110 counts across ten moving collector trials with 83 expected. The single and double trials matched the manual counts. It counted 3/10 on slow walking, 16/10 on normal, 13/10 on fast, 8/10 on backward, 17/10 on sideways, 21/10 while shaking and 19/10 while rotating. It produced two counts on the nominal stationary trial and 242 across the nine stationary or handling trials. The separate 26-trial archive returned 93 moving counts against 84 expected and 283 stationary false counts. The [replay harness](../test/app/walking_pattern_dataset_replay_test.dart) uses simulated bridge batches for the collector results and saved callback order for the archive. BLE direction gating keeps isolated detector counts from automatically moving the map. Replay counts provide no event accuracy or position-accuracy result.

No Android device was attached during this build. Run the following checks in the measured corridor before field acceptance.

| Test | What to check |
|---|---|
| Standing still and handling controls | Compare Step Test counts with the System Test marker. Verify stable BLE can keep longitudinal displacement at zero. |
| Single/double, slow/fast and both corridor directions | Log actual counts and check that the authoritative marker progresses in the supported direction. |
| Mixed shaking or rotation and passing B2 | Keep the same direction across the centre beacon. Inspect per-beacon weights and compare the selected detector with Revision 2. |
| One RSSI spike, sustained shift and beacon loss | Check that a spike cannot relocate the marker, coherent changes recover, stale beacons drop out, and uncertain direction holds position. |
| Screen off, force close and reopening | Save a reliable fix, change position while inactive, and verify the stale marker then one trusted relocation. |
| Floor plan, room selection and arrival | Confirm coordinates, route to a verified doorway, walk past it, check remaining distance and arrival, then cancel. Pan and zoom throughout. |

Independent surveyed traversals are required to evaluate the 0.5 m positioning target.
