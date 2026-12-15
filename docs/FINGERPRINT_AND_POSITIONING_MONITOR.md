# WAY fingerprint capture and positioning diagnostics

## What the fingerprint tool does

The tool records received signal strength at a measured point along the corridor. Its preview looks for the recorded reference point with the closest RSSI pattern. The points are measured distances from B1, with B1 at 0 m, B2 at 9.6 m and B3 at 19.2 m. Choose distances where you need comparison data. Navigation can run from BLE distance calibration and PDR without any fingerprint points.

**Capture.** The shared foreground scanner collects raw dBm for every enabled configured beacon whose identity matches an advertisement. Each CSV row holds the measured distance in metres, beacon ID, raw dBm, monotonic Android timestamp in microseconds and the filter's outlier flag. A capture runs for up to eight seconds, stops on **Stop and save** or scanner interruption, and stores up to 4,096 rows. Any nonempty capture can be saved. There is no fixed per-beacon sample count because advertising and reception rates vary. Check per-beacon coverage in the export before using a capture as a reference.

**References.** The bundled `assets/config/fingerprint_session_002.json` holds 32 measured reference rows through 15.5 m. A row associates a corridor distance with `[median RSSI, RSSI standard deviation, packet count]` for each recorded beacon. Nodes match enabled beacons by ID and MAC. The asset's B3 MAC belongs to the previous device, so the current preview uses matching B1 and B2 and has 30 eligible rows. The preview preserves the bundled physical distances and requires the corridor length to match the asset. It computes no new reference statistics when a CSV is saved.

**Matching.** The preview samples live filtered RSSI about once a second. It uses values younger than 2.2 seconds. For each reference row, it computes the mean of `((live RSSI − reference median) / max(2 dB, recorded standard deviation))²` over matching live and reference beacons. A missing beacon contributes no error term. A point needs at least two matching readings to compete. The position is the measured distance of the lowest-scoring eligible row, provided its score is no greater than 9. Equal scores keep the earlier reference row. The displayed score is a fit indicator, with lower scores closer to the recorded pattern. WAY calculates no probability, position uncertainty or calibrated confidence from it. Without an eligible score the preview is unavailable.

**Storage and integration.** The bundled table is read-only. Captures are saved in Android app-private `noBackupFilesDir/fingerprint_trials` with the existing most-recent-ten retention and CSV picker. Fingerprint Calibration and Positioning Monitor share the same optional diagnostic matcher. Its output never goes into the live range estimator, PDR, fusion or route guidance. The fingerprint preview toggle under **Settings → Distance Calibration** controls both diagnostic previews. Capture remains available with the preview off.

## Physical capture and individual recalibration

1. Power on the fixed beacons at their installed locations. In **Developer Tools → BLE Scanner**, verify beacon IDs and MAC addresses against the installation, then check that fresh advertisements arrive.
2. Use a tape or an existing surveyed mark to measure the distance along the 19.2 m corridor from B1. The value is corridor distance rather than slant range to a beacon. Start with points of interest such as the endpoints, midpoint, or known problem areas.
3. Open **Developer Tools → Fingerprint calibration** and expand **Instructions**. Enter the measured distance from B1. Stand on the mark, hold the phone in a normal navigation grip, and tap **Start calibration capture**.
4. Stay still for eight seconds. Allow the capture to stop and save, then export its CSV. If it saw too few usable packets from either of the two matching anchors, repeat the same point. Record grip, phone, orientation and conditions separately when comparing captures.
5. To recalibrate only that point, repeat the capture at the same surveyed distance using the current beacon deployment, then export the new CSV. Offline, group the new valid readings by beacon, compute each median, spread and count, and replace that distance's row in a versioned reference table. Record the current MAC for each contributing anchor. Preserve earlier CSVs and retain the other reference rows. Updating the bundled table requires a build with that revised asset. The app saves raw captures separately and has no live CSV replacement operation.

## Startup marker and map settings

On open or resume, WAY can display a saved position as last known for up to three seconds. A trusted live fix replaces it immediately and the existing marker animation handles relocation. After the timeout the marker and separate corridor indicator disappear until a live fix arrives. The display timer leaves the stored snapshot, BLE scanning and validation running. A cause-specific status distinguishes missing readings, incomplete calibration, ambiguous geometry, inconsistent readings, weak geometry and a fix being confirmed.

The Android scanner still matches the configured identities. Initial accepted advertisements pass through the same median, transient outlier and timestamped smoothing pipeline. The corridor estimator groups the first arrival burst for up to 80 ms before evaluating it. The selected profile, bounded corridor estimate, contributor freshness, agreement, quality and default 2.4-second stable-evidence window still govern acquisition. Delay can come from scanning, packet arrival, filter rejection, geometry, calibration or an interrupted confirmation. A reliable stationary estimate can appear in approximately three seconds under suitable conditions. That is a target, and no expiry timer approves a position. A valid B1–B3 map transform controls whether a fix appears on the SVG or on the separate corridor line.

Open **Settings → Map Display** to control beacon labels, beacon circles, the reference path and the phone cone independently. The default shows the reference path and hides labels, circles and the cone. Active routes and diagnostic geometry have their own layers. Settings use the app-private `map_display.json` file.

## Phone direction and alignment

1. Confirm B1 and B3 floor-plan references in the existing Map Coordinate Inspector.
2. Open **Developer Tools → Heading Alignment**. Hold the phone in its usual portrait viewing pose. Check that a live heading appears and let it settle.
3. Face along the corridor from B1 toward B3. Tap **Align to corridor**. WAY subtracts the measured phone heading from the B1-to-B3 bearing of the displayed map. Adjust manually if needed, or use **Reset** and **Save** to clear the offset. Save the chosen adjustment and enable **Show Phone Direction Indicator**.
4. Stand at a known point, turn the phone through the 359°/0° crossing, and verify that the cone follows it without shifting the marker, rotating the map, or changing the inferred travel direction.

The foreground rotation vector rotates an axis halfway between device top and the rear-facing normal into Earth coordinates. WAY calculates the heading from its horizontal projection and smooths along the shortest angle with a 160 ms time constant. It hides the cone on unavailable or held position, unaligned map, missing calibration offset, near-vertical projection, stale orientation, low sensor quality, or reported heading uncertainty above 25°. The cone is visual only. Travel direction remains based on BLE movement evidence.

## Positioning Monitor

The monitor reads the production scanner, selected calibration models, unweighted corridor fit, weighted BLE measurement, PDR and final fusion. The unweighted BLE estimate already uses filtered RSSI. It shows that stage explicitly rather than running another locator on raw RSSI. Per-beacon confidence is the signal-health and stability component of the actual positioning weight. The weight also includes freshness, outlier and extrapolation penalties. In a scan-only system, availability refers to received advertisements.

Open the monitor before a walk to count accepted and rejected production step events. **Reset Counter** moves the display baseline for counts and the walking-distance estimate. It leaves fusion, navigation and filters in place. The latest applied displacement is the change to the fused corridor coordinate from that step. A blank displacement means the step produced no resolved displacement. A recorded zero means a resolved step contributed zero along the corridor. Enter a surveyed position from B1 to compare against a live accepted fix.

The page refreshes twice per second. A rolling 200-event display buffer keeps event bursts bounded. **Start recording** records production events and position snapshots, with monotonic times, UTC estimates and any known reference point. **Stop recording** saves the CSV under Android app-private `noBackupFilesDir/positioning_monitor_trials`. Each recording holds up to 6,000 event/snapshot rows plus its end row. The page offers the Android file picker for CSV export and retains up to ten monitor recordings. **Clear displayed logs** only clears the view. System Test remains available with its existing export and trace options.

Device acceptance still needs checks at known corridor marks, visibility just before and after three seconds, loss and recovery of available beacons, phone tilt and magnetic interference, independent cone and travel directions, fingerprint coverage, and the Android CSV picker.

## Build verification

`flutter analyze --no-pub` found no issues. `flutter test --no-pub --reporter expanded` passed all 252 tests with the archived replay corpora enabled. Coverage includes marker expiry on startup and resume, recovery after expiry, independent map layers, persisted heading alignment, heading wraparound, production step counts and monitor export. `flutter build apk --debug --no-pub` produced `build/app/outputs/flutter-apk/app-debug.apk`. Android `apksigner` verified it. APK SHA-256 `415E0D1CF865BF9DDC60B862F88A74D771742E77605A690C3DA40EFE035BE8BE`. No Android phone was connected for a live check.
