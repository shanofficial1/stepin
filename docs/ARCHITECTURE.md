# Architecture and DFD

Normal startup expires the last-known display after three seconds while radio acquisition continues. Simple Two-Beacon Tracking keeps its saved or established marker visible through a radio outage. Map visibility and phone heading alignment use separate presentation settings, and Positioning Monitor observes the same production inputs and decisions as navigation. [Fingerprint capture and positioning monitor](FINGERPRINT_AND_POSITIONING_MONITOR.md)

The current production app obtains its ranging coefficients from the selected [distance calibration profile](DISTANCE_CALIBRATION.md). The profile provider supplies the scanner, corridor estimator and BLE reliability estimator with one model set. A profile change keeps the calibrated geometry and live RSSI stream while restarting position validation. Model fitting runs only in the explicit measurement tool. The older deployment calibration schema remains readable for legacy configurations.

Initial BLE localization and floor-plan placement are separate. BLE initialization confirms a unique, bounded position on the physical corridor and can run with motion sensing unavailable. The floor-plan projection uses a valid saved inspector transform or the valid bundled deployment transform. If neither is available, the map screen displays a reliable fix on a separate corridor-distance line. The map shows the reason when BLE cannot establish a reliable position. [Startup tests](TESTING.md#startup-position-and-map-alignment)

## Map alignment and live diagnostics integration

- Building startup derives an optional candidate from the overlap of a unique pair of long narrow source walls. The [Map Coordinate Inspector](../lib/presentation/developer/map_coordinate_inspector.dart) shows the original SVG, lets the user stage B1/B3 from taps or a geometric preview, and saves only on confirmation. A configurable deployment still supplies the tracking length and individual beacon fits. Confirmed visual alignment maps 19.2 m to the chosen span by interpolation and shows a discrepancy when applicable. The SVG retains one uniform camera scale and rotation.
- The floor-plan parser reconstructs openings from wall offsets and checks source leaf jambs and adjacent room polygons. Door suggestions stay provisional. Imported or user-confirmed entrances project onto the corridor and undergo wall checks. A confirmed corridor-access-only point has a destination distance and no door side or threshold marker. Geometry is keyed to the deployed site/version for local storage.
- `StepMotionSession` uses causal quaternion orientation and timestamped acceleration. The submission detector favors Android linear acceleration when present and tracks one shared vertical or horizontal pulse. Revision 2 remains selectable. PDR and fusion receive accepted decisions with monotonic onset, peak and decision times. Experimental observers start from Developer Tools.
- Each BLE identity has its own bounded RSSI conditioner and calibrated distance estimate. The production direction estimator checks whether fresh range changes agree with corridor geometry. The authoritative fused display consumes accepted steps and qualified radio fixes. The same output drives the map and route guidance. [Navigation settings and field checks](SUBMISSION_BUILD.md)
- **System Test** observes the real controllers. Start/Stop attach/detach a bounded observer for BLE packets, IMU, candidate decisions, PDR, fusion and the map. Both native streams share the Android monotonic clock. Reset diagnostic counters adjusts display offsets. The optional preview uses existing map rendering. Separate Motion/Step/PDR trials share native input but have independent diagnostic state for controlled testing or replay.

See [the detailed source inventory and diagrams](CHATGPT_REVIEW_REPORT.md#c-implemented-algorithm-inventory).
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
The native BLE and IMU adapters check activity and display state, stop app-owned work and retire older generations. The controller periodically replaces a single app-private, atomic position snapshot. A reopened app displays it as stale while a resumed foreground epoch clears in-flight steps and establishes a fresh origin from a sustained, reliable BLE sequence. The stored RSSI serves as diagnostic context.

## Configuration validation
Unique IDs, finite coordinates, positive path length and model parameters, known units, valid bounds, nonnegative noise, correct map transform and destination access. Do not silently clamp impossible calibration inputs into fake certainty. Legacy snapshots with incompatible config version invalidated or explicitly migrated. Keep example fixtures out of runtime builds or clearly mark demo mode.

### Measured map and deployment configuration

At startup, `bundled_site_config.dart` reads `assets/maps/map.json` and `assets/config/beacon_config.json` and verifies the root viewBox and aspect ratio of `assets/maps/map.svg`. `floor_plan_export.dart` converts the Roomino export to the existing `SiteConfig` and `StraightCorridor`. The SVG draws the authored floor plan, including room labels and door leaves. The original assets are read-only. The app contains the vector within the fitted viewport using one uniform scale. Corrupt JSON or inconsistent SVG dimensions surface a configuration error. With the SVG absent or undecodable, the measured site retains the room list and shows **Floor plan unavailable**.

`rooms[].polygonMm`, `wallPolygonsMm` and `doorLeafPolygonsMm` are already in SVG millimetres. `sourceWalls[].a/b` and `sourceOpenings[].offset` are original Roomino data. For Roomino coordinate `R`, the matching SVG coordinate is `V = R - O`, with `O = (-6500, 102700)` mm. The viewBox is `(0, 0, 15300, 24700)` mm, with positive y down. Each exported opening refers to a source wall. Its threshold centre is `A + unit(B-A) × offset - O`. Its jambs use `offset ± width/2`. The inspector hit-tests these segments and the source wall segments. Geometry stays in SVG coordinates until the view transform. Room polygons drive selection highlights. Door suggestions stay provisional until confirmed.

The engine uses a 19.2 m local corridor with positive x toward B3 and positive y left of a traveller heading from B1 to B3. Let `V0` and `V1` be the two confirmed SVG references, `U = unit(V1 - V0)`, and `N = (U.y, -U.x)`. A metre coordinate `(x, y)` maps to `V = V0 + x(V1 - V0)/19.2 + 1000 × yN`. Subtract the viewBox minimum to obtain the origin-normalized picture coordinates. The scene retains the SVG's uniform scale and rotates the same `U` onto screen down. The camera maps scene coordinate `q` to `screen = fitCentre + (q - cameraCentre) × fitScale × zoom`. Its inverse supports coordinate inspection after pan and zoom. The full plan uses `fitScale = min(fitWidth/sceneWidth, fitHeight/sceneHeight)`. When alignment is pending, the scene uses the original SVG orientation.

Reference points must lie in the viewBox and the segment must avoid the interior of measured walls. Survey-mode alignment retains a 1 mm agreement check. The explicit visual placement mode permits a top-to-bottom span within 10% of the model and reports the measured discrepancy. For entrance `D`, target distance is `19.2 × dot(D - V0, U) / length(V1 - V0)` when the projection lies on the corridor and the path to the reference is wall-clear. The route follows the centreline to that distance. The marker highlights the actual threshold when it is known. Endpoint target distances are exactly 0 and 19.2 m. This export has no navigation graph or surveyed walkable polygons. Routing stays within one `PathSegment`.

The inspector stores confirmed references in an atomic Android file under app-private, non-backed-up storage. A saved record is keyed to site ID and deployment revision. Editing it rebuilds the map transform only. The antenna models, relative path, BLE/IMU subscriptions and filter state have independent lifetimes. Copy the inspector's alignment JSON into `path.alignment` in the beacon configuration for a bundled revision. `coordinateSpace` supports `svgMillimeters` and `roominoMillimeters`. The `startMm` and `endMm` fields are `[x,y]`. Increment `version` when map coordinates, deployment or calibration change, and copy forward confirmed references as appropriate.

#### Phase 9 destination guidance

`DestinationService` caches the room catalogue by ID and indexes the measured names and configured aliases for case-insensitive partial search. Optional root `destinationMetadata` entries are keyed by the map's room ID and support `aliases` (an array of strings) and `enabled` (a boolean). The catalogue distinguishes alignment pending, entrance unverified, inaccessible access, disabled, and available. A room can remain searchable in every state. The selected room's measured polygon and verified threshold guide rendering.

Under `path.alignment`, `roomEntrances` maps room IDs to a confirmed point `[x,y]`, a confirmed source opening ID, or a list of confirmed entrance objects. An object supplies `doorId` to use the surveyed opening centre or `pointMm` for an explicit threshold. Both may be supplied to associate a measured threshold with its source door. Set `transverseVerified: true` only for an independently surveyed, usable connection from the projected access point to the threshold. Each projection must be on the aligned segment and clear measured walls. The inspector saves its primary confirmation while retaining any additional configured entrances. If a room has no explicit entrance, its configured `provisionalRoomOpenings` entry can provide corridor access when it matches the original map opening and uniquely adjacent room, and the projected connection passes the same wall check. This fallback provides no transverse route.

`RouteCalculationService` returns a site-metre polyline, longitudinal distance, optional transverse distance and direction. The straight-corridor strategy computes `abs(destinationMetres - acceptedMetres)` and derives direction from the sign of that difference. A surveyed transverse segment adds its own metre length and polyline leg. The first reliable fix selects the closest usable entrance by walking distance. That entrance stays selected for the session. A future graph strategy can return a polyline through this boundary. The map camera applies the same transform to marker, beacons, entrances and route.

`NavigationService` reads the displayed tracking position, held state, confidence, uncertainty, movement evidence and monotonic timestamps from `FusionController`. A finite, bounded estimate can generate a route. If BLE evidence becomes unavailable, the route and remaining distance stay visible with reduced-signal guidance. Motion instructions require a live position with confidence of at least 0.35 and uncertainty no more than 1.8 m. Arrival uses a configurable 0.5 m corridor radius, confidence of at least 0.40, uncertainty of at most 1.5 m, and three fresh radio rounds spanning at least 1.2 s. Simple tracking supplies arrival evidence only after its marker is within 0.5 m of the latest pair target. Arrival stays latched until the session changes and denotes reaching the corridor access point. These defaults require field validation.

Away and side guidance use accepted displacement with validated walking evidence. Two meaningful same-direction movements must span at least 0.8 m and 0.5 s. An away warning also requires that distance to the access point has consistently increased on the same side of it. Left and right apply only near the access with a confirmed lateral threshold and recent observed travel direction. The service retires motion evidence on a reanchor, insufficient confidence, or a motion gap. Guidance sends no inputs to fusion.

`NavigationController` publishes independent route, destination-access and guidance updates. Route geometry is reused for accepted shifts under 0.05 m while direction is unchanged. Distance and arrival use each accepted update. The guidance panel publishes distance in decimetres. Separate repaint boundaries contain the cached SVG, route, room and entrance, and animated user marker. Route geometry starts at the accepted fix, while the user glyph interpolates independently. Styling and motion are configurable in `MapViewportSettings`. Guidance thresholds are in `NavigationSettings`. The optional **Navigation Debug** overlay uses the same camera and displays the latest route calculation time. Navigation sessions are in-memory and acquisition stays foreground-only.

#### Beacon deployment

| ID | MAC address | Longitudinal m | Demo A dBm | Demo n | Demo R² | Demo RMSE dB |
|---|---|---:|---:|---:|---:|---:|
| B1 | `30:76:F5:60:21:9A` | 0.0 | -59.0 | 2.1 | 0.96 | 3.2 |
| B2 | `8C:94:DF:61:40:92` | 9.6 | -62.0 | 2.4 | 0.93 | 4.1 |
| B3 | `68:09:47:77:10:DE` | 19.2 | -57.0 | 1.9 | 0.97 | 2.8 |

To add an anchor, append a record with a unique `id` and `macAddress`, `name`, `enabled`, position and its own calibration. Remove a record or set `enabled` to `false` to exclude it from scanning and estimation. A scalar `positionMeters` is a longitudinal reference. Supply `lateralOffsetMeters` when measured, or use `positionMeters: {"x": ..., "y": ...}` for a fixed point in the local metre frame. Supply `installationHeightMeters` above the floor. An optional root `phoneHeight` accepts the receiver `meanMeters` and `standardDeviationMeters`. Unknown lateral and height components are omitted from range geometry. Current anchors use the provisional 1D model `D = |s - sBeacon|`. When measurements are available, the same estimators use `D = sqrt(dx² + dy² + dz²)`. The existing fallback phone height applies only when a beacon has a measured height and the phone height is missing.

Demo `calibration.status` is `provisional`, with `rssiAt1Meter`, `pathLossExponent`, `rSquared` and `rmse`. The existing inverse model uses `d = 10^((A - RSSI)/(10n))`. For provisional forward predictions, scores below 1 m use the reference boundary and omit that anchor from the in-range contributor set. The demo has no measured upper distance bound, and the distance diagnostic marks all demo coverage as unverified. After separate calibration, replace that beacon's object with `status: "validated"` and the log-distance fields in the schema below. Use the measured interval, receiver metadata and held-out residual spread. An absent or invalid fit leaves RSSI diagnostics available. Phone-specific biases and model transfer require field validation. Calibration fitting stays in the external workflow.

#### Legacy positioning settings

| Previous settings | Current behavior |
|---|---|
| `smoothingEnabled`, `filterMode: adaptive`, `rssiFilterEnabled` | Preserve adaptive filtering and fusion by default. |
| `rssiMedianWindow: 5`, `rssiOutlierRecoverCount: 3` | Retain the five-reading robust window and three coherent RSSI samples for recovery. |
| `rssiAlphaStationary: 0.25`, `rssiAlphaMoving: 0.55`, `rssiOutlierDb: 12` | Use timestamp-aware EMA with a 500 ms base time constant and an adaptive Hampel limit. |
| `distanceAlpha: 0.5`, `distanceOutlierMeters: 4`, `maxUsableDistance: 25` | Use filtered RSSI, per-beacon physical fit intervals when verified, and the robust RSSI-domain fit. |
| `stationaryAlpha: 0.12`, `normalAlpha: 0.4`, `fastAlpha: 0.65` | Use the adaptive Kalman gain and evidence-based stationary hold. |
| `maxWalkingSpeed: 2.0`, `movementThresholdMeters: 0.5`, `movementSamples: 3` | Use validated step cycles and adaptive signed displacement, including isolated steps when direction is observable. |
| `innovationThresholdMeters: 2.5`, `outlierRecoverCount: 3` | Use normalized innovation with NIS 3.84 and retain three consistent independent radio rounds for recovery. |
| `stationaryDeadbandMeters: 0.12` | Preserve the fusion default of 0.38 m for stationary corrections. |
| `beaconStaleMs: 1500`, `beaconLostMs: 4000`, `updateIntervalMs: 100` | Keep distinct 5 s RSSI and 2.2 s adaptive radio evidence windows. Keep 100 ms coalescing. Packet arrival is opportunistic. |
| `animationEnabled`, `animationDurationMs: 250` | Use the existing 180 ms interruptible visual tween, 3 m idle reanchor threshold and platform reduced-motion preference. |

### Legacy site configuration v1

The previous combined `assets/map/map.json` loader remains supported for existing callers and fixtures. The bundled measured deployment uses the two JSON files above. This schema also specifies the validated calibration metadata accepted by the beacon deployment loader.

| Field | Required values |
|---|---|
| `schemaVersion` | Integer `1`. Increment when the data contract changes incompatibly. |
| `siteId`, `siteVersion`, `siteName` | Stable site ID, site revision, and display name. Revise `siteVersion` when map, geometry, destinations, or calibration changes. |
| `units` | Literal `meters`. All site coordinates and distances are metres. The transform uses radians and pixels. |
| `corridor` | `id`, `startMeters` and `endMeters`. Each endpoint has finite `x` and `y`. Endpoints define the direction of increasing `s` and the path length. |
| `map` | `asset` under `assets/maps/`, positive integer `widthPixels` and `heightPixels`, finite `{x, y}` in `originPixels`, positive `pixelsPerMeter`, and finite `rotationRadians`. |
| `destinations` | Array of `{id, name, distanceMeters}`. Distance `s` must fall within the corridor, including its endpoints. |
| `beacons` | Array of `{id, positionMeters, calibration}` with optional `calibration`. The position has finite `x`, `y`, and `z`, with `z` measured above the site floor. |
| `beacons[].calibration` | When supplied, `model` is `logDistance` per R1 in [RESEARCH.md](RESEARCH.md#r1--external-beacon-calibration). Include `version`, `phoneModel`, `validationReference`, finite `referenceRssiDbm` at 1 m, positive `pathLossExponent`, ordered positive `minDistanceMeters` and `maxDistanceMeters` for the physical calibration range, and nonnegative `rssiNoiseDb` for estimated residual spread. An absent or invalid model leaves that beacon available for RSSI diagnostics and displays **Calibration needed**. |
| `phoneHeight` | Optional. When supplied, include positive `meanMeters` above the site floor and nonnegative `standardDeviationMeters`. |

Identifiers and other required strings are nonempty and must already have leading and trailing whitespace removed. Destination IDs and beacon IDs are each unique within their own list. Beacon IDs are displayed as supplied. The Android adapter interprets six-octet colon-separated IDs as Bluetooth addresses and matches those case-insensitively. Other IDs match the exact advertised local name. An address match takes precedence. Verify that configured identifiers are stable and unique on the deployed ESP32s before using them for positioning. Empty destination or beacon arrays are valid and describe unavailable data.

To map site coordinates to native image pixels, rotate the site point counterclockwise by `rotationRadians` in a Cartesian frame, multiply both coordinates by `pixelsPerMeter`, invert the y coordinate for image space, and translate by `originPixels`. Both corridor endpoints must lie within the declared image extent. The transform serves map rendering. The corridor and all along-path distances remain in metres.

The executable schema and validation live in `lib/config/site_config_parser.dart`. `test/fixtures/synthetic_site.json` supplies structural test values. It references a fake map key for loader tests and is kept outside the Flutter asset bundle.

The map camera projects the floor plan, entrances, and current position from the same corridor coordinate system. The floor plan, entrances, and current position/route have individual repaint boundaries. The tracker publishes the last accepted position in along-corridor metres and a separate age when that position is held. The view keeps a held marker visible and pauses route guidance until a live fix returns. Navigation distance uses the accepted value. The position layer interpolates small corrections for display and reanchors on large relocations.

### Offline corridor estimator

The Phase 4 RSSI baseline precomputes a bounded grid along the segment, including both endpoints. Each prediction uses the beacon's configured 3D coordinates and the configured handheld mean height. If height is absent, the estimator uses a configurable nominal height and labels that assumption in Developer Tools. Fresh filtered RSSI is scored with a Huber loss on residuals divided by the beacon's calibration noise with a floor. At candidate distances outside the measured range, the nearest calibrated boundary contributes a one-sided constraint. A reliable candidate needs at least one in-range contributor, an adequate fit and sufficiently localized support. Separated minima with similar scores produce an ambiguity result. [Research R3](RESEARCH.md#r3--localization-baseline-and-leading-challenger)

The position controller coalesces accepted filtered packets into 100 ms updates and schedules evidence expiry during radio silence. The fix gate retains the last accepted fix when the estimate is ambiguous or weak. A large relocation requires multiple spatially coherent rounds with fresh contributor timestamps after the previous counted round. The threshold, grid spacing and support checks are baseline tuning settings. **Developer Tools** → **Corridor Position** shows the best candidate, alternatives, the accepted fix and its held age, contributors, and the acceptance decision.

## Local diagnostics

The Walking Pattern Dataset Collector uses an isolated Android sensor listener on a worker thread to write raw samples directly to a bounded local draft. Flutter requests a small status snapshot five times per second during capture. After Stop, the Dart store streams samples into a versioned JSONL with user annotations. The existing document-picker adapter streams selected recordings as JSONL or ZIP. The listener exposes the Android sensor clock and callback time for offline analysis. [Collector format and workflow](WALKING_DATASET_COLLECTOR.md)
Use bounded data recorder activated by developer; record raw and filtered streams, timestamps, acceptance/rejection, ground-truth annotation and config/version. Exports CSV/JSON through Android share/save flow on user action. Feature disabled by default; no automatic upload. Keep logs outside estimation hot path using coalesced writes.

### Foreground BLE and scanner diagnostics

The Android activity owns one scan callback for the active foreground session. It reconciles resume and window focus with the screen's interactive state, permissions, Bluetooth and Android location settings. Loss of eligibility retires the callback before requesting that Android stop it. Restart assigns a new generation. The native adapter forwards only configured advertisements and rejects callbacks from retired sessions or with timestamps before the session started. Android's scan event and elapsed-realtime clocks are boot-relative. The Dart controller keeps one latest reading per beacon and shows prior-session readings as stale. [Android scanner API](https://developer.android.com/reference/android/bluetooth/le/BluetoothLeScanner) · [Android scan result timestamp](https://developer.android.com/reference/android/bluetooth/le/ScanResult#getTimestampNanos())

Use **Developer Tools** → **BLE Scanner** for runtime permission and settings actions, raw RSSI and age, filtered RSSI, and per-beacon distance estimates. It flags rejected samples and estimates outside the measured calibration range. The diagnostics page refreshes once per second while scanning and visible. Data is held in memory for the session. Diagnostic recording and export are reserved for a later phase.

The BLE controller applies one bounded Hampel filter and timestamp-aware EMA per beacon. The filter uses accepted packets for its median/MAD baseline. Consecutive, mutually close outliers on the same side can establish a new baseline. Rejected packets update raw diagnostics alone. The five-second freshness window is applied separately to the latest raw packet and latest accepted packet. A scan restart clears filter history while the last raw packet remains visible as stale until a fresh packet arrives. The ranging module uses only the beacon's configured coefficients. Per-beacon ranges feed the scanner diagnostics. Accepted filtered RSSI feeds the corridor estimator. [Research R1 and R2](RESEARCH.md#r1--external-beacon-calibration)
