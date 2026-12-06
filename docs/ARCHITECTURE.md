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

### Site configuration v1

The Android app reads one JSON object from `assets/config/site.json` during startup when that key appears in the Flutter asset bundle. Declare that file and its floor plan under `flutter.assets` in `pubspec.yaml` once measured site data is available. The loader reports a missing configuration separately from a configuration that fails to load or validate. Its default mode checks the map key in the manifest. The map home loads valid site geometry in preview mode when the SVG is unavailable. The renderer decodes a bundled SVG once, checks its aspect ratio against the declared image extent, and uses one scale factor and a rotation to align it to the vertical corridor.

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
Use bounded data recorder activated by developer; record raw and filtered streams, timestamps, acceptance/rejection, ground-truth annotation and config/version. Exports CSV/JSON through Android share/save flow on user action. Feature disabled by default; no automatic upload. Keep logs outside estimation hot path using coalesced writes.

### Foreground BLE and scanner diagnostics

The Android activity owns one scan callback for the active foreground session. It reconciles resume and window focus with the screen's interactive state, permissions, Bluetooth and Android location settings. Loss of eligibility retires the callback before requesting that Android stop it. Restart assigns a new generation. The native adapter forwards only configured advertisements and rejects callbacks from retired sessions or with timestamps before the session started. Android's scan event and elapsed-realtime clocks are boot-relative. The Dart controller keeps one latest reading per beacon and shows prior-session readings as stale. [Android scanner API](https://developer.android.com/reference/android/bluetooth/le/BluetoothLeScanner) · [Android scan result timestamp](https://developer.android.com/reference/android/bluetooth/le/ScanResult#getTimestampNanos())

Use **Developer Tools** → **BLE Scanner** for runtime permission and settings actions, raw RSSI and age, filtered RSSI, and per-beacon distance estimates. It flags rejected samples and estimates outside the measured calibration range. The diagnostics page refreshes once per second while scanning and visible. Data is held in memory for the session. Diagnostic recording and export are reserved for a later phase.

The BLE controller applies one bounded Hampel filter and timestamp-aware EMA per beacon. The filter uses accepted packets for its median/MAD baseline. Consecutive, mutually close outliers on the same side can establish a new baseline. Rejected packets update raw diagnostics alone. The five-second freshness window is applied separately to the latest raw packet and latest accepted packet. A scan restart clears filter history while the last raw packet remains visible as stale until a fresh packet arrives. The ranging module uses only the beacon's configured coefficients. Per-beacon ranges feed the scanner diagnostics. Accepted filtered RSSI feeds the corridor estimator. [Research R1 and R2](RESEARCH.md#r1--external-beacon-calibration)
