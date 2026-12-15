# WAY — Master requirements
Status: confirmed product scope; unresolved measurements explicitly marked.

## Scope
- Original Flutter/Dart Android app, application ID com.way.indoornav.way, name WAY. One predefined building initially, navigation along a single straight corridor represented on a 2D map; no room-interior tracking. Future junctions, wrong-turn detection and rerouting are extensibility, not mandatory initial scope.
- Fully offline navigation, map, calculation, state restoration and diagnostics. No server/database connection needed. Local configuration bundled with app; local writable storage for state and diagnostic recordings.
- ESP32 advertisement scanning (no GATT connection needed for ranging), any number of configured beacons at arbitrary fixed known x,y,z coordinates. Handle unknown devices without using them for positioning. Preserve stable configured beacon identifiers; verify identifier behavior on real hardware.
- Use one of three selectable distance profiles. Original Experimental is the initial default. Corrected Graph is a fixed experiment using screenshot-derived data. The in-app measurement tool fits and saves each beacon independently using known physical distances. External measurements and fingerprint capture remain available. Navigation consumes a completed profile and performs no calibration fitting. [Distance calibration](DISTANCE_CALIBRATION.md)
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

## Measured first floor

- The app bundles the original [map.json](../assets/maps/map.json) and [map.svg](../assets/maps/map.svg). The Roomino export includes nine room polygons, wall polygons and six openings. The navigation graph and walkable survey are absent. The floor plan is 15.3 m by 24.7 m in its exported coordinate extent.
- **Search rooms** stays fixed in the top safe area. Room selection highlights a confirmed threshold when available. Selecting a room with a pending entrance highlights its measured outline. After alignment, corridor start and end are also selectable destinations. Navigation distance follows the centreline to the projected threshold or selected endpoint.
- The first-open view fits the full plan uniformly. Pan and pinch zoom move the plan and every placed marker together. After alignment the corridor runs from the MSc II side at the top to the Faculty Chamber side at the bottom. Zoom and animation settings live in [map_viewport_settings.dart](../lib/presentation/map/map_viewport_settings.dart).
- The 19.2 m tracking model is active indoors with provisional beacon values. The app shows **Map alignment pending** until both map references are confirmed and pass length and wall checks. A missing reliable fix shows **Current position unavailable** once aligned. A held fused fix is shown with age and guidance pauses while it is held.

### Confirming map references

Open **Developer Tools → Map Coordinate Inspector**. Preview the suggested corridor or tap each physical centreline reference using **Use endpoint**, first B1 at the top and then B3 at the bottom. Check B2 and the centreline in the preview and tap **Save corridor**. Visual alignment shows the map/model span discrepancy and preserves the SVG. For a room, confirm the threshold or its verified corridor access. **Select provisional door** selects the original opening centre as a candidate. The inspector saves confirmations locally and can copy the alignment JSON for a repeatable deployment.

The six proposed links for MSc II, High Performance, Conference Room, Staff Toilet, Signal and Image Processing Lab, and AI Lab agree with their polygons and SVG door leaves. They await confirmation for guidance. Faculty Chamber, MSc I and Gents Toilet still require field-verified access. The side-wall spans of about 18.389 m and 20.143 m provide a shared-span preview. They leave the exact B1/B3 endpoints ambiguous.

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

Confirm both corridor references, intended route coverage, and usable room entrances. Supply lateral offsets or measured planar coordinates, individual installation heights, representative phone height and externally validated per-beacon model parameters. Field acceptance needs independently marked corridor ground truth, timestamped RSSI/IMU trials and repeat trials across devices. The current [beacon configuration](../assets/config/beacon_config.json) supersedes the historical addresses above.
