# WAY distance calibration

Open **Settings → Distance Calibration** from the map. The radio buttons apply immediately and persist locally. The initial selection is **Original Experimental Calibration**. Live BLE Scanner, System Test and the map use the same selected beacon models. The fitted metrics describe RSSI in dB. They do not establish ranging or positioning error in metres.

| Beacon | Current MAC | Corridor position | RSSI at 1 m | Original n / R² / RMSE | Corrected n / R² / RMSE |
|---|---|---:|---:|---:|---:|
| B1 | `30:76:F5:60:21:9A` | 0.0 m | −77.00 dBm | 0.810 / 0.9600 / 2.100 dB | 0.762 / 0.7922 / 1.316 dB |
| B2 | `8C:94:DF:61:40:92` | 9.6 m | −69.10 dBm | 1.990 / 0.8100 / 2.900 dB | 1.884 / 0.8332 / 2.860 dB |
| B3 | `B0:CB:D8:E9:02:6A` | 19.2 m | −48.96 dBm | 1.840 / 0.8496 / 2.340 dB | 1.796 / 0.8838 / 2.102 dB |

The original profile uses the supplied experimental coefficients and reported metrics. The corrected experimental profile uses supplied estimates from calibration graph screenshots. Its irregular interior points were adjusted by local logarithmic interpolation. The path-loss exponent was then fitted by least squares with the original 1 m reference fixed. The corrected R² and RMSE describe the adjusted data. Both fixed profiles use the same per-beacon uncertainty priors, so the adjusted residuals do not independently raise confidence. Neither profile is user-editable.

## Measure an in-app profile

1. Open **Settings → Distance Calibration → Measure beacon distances**. If BLE is unavailable, tap **Open BLE Scanner** to check permissions and radio state.
2. Choose one beacon. Measure the straight-line distance from its antenna to the phone. Enter 1 m, then tap **Capture RSSI** and hold the phone for eight seconds. The shared scanner feeds up to 256 raw samples. A capture needs five readings. Capture can be cancelled and an interrupted scan invalidates that capture.
3. Repeat at two or more distinct distances in the 1–10 m interval. Spread them across the available range. Tap **Fit and save this beacon**. The tool fits one RSSI median per distance, with the 1 m median fixed as the reference. A non-decreasing model, non-positive R² or a fit residual RMSE above 10 dB is rejected. Repeat the measurements for every enabled beacon.
4. Select **In-App Calibration**. A fit stays available when switching profiles. On reopening the measurement page, begin a new set of captures to replace an existing beacon fit. When any enabled beacon lacks a valid fit, the app shows **Requires completed beacon calibration** and pauses distance-based positioning. Live RSSI is still available.

The app stores the selection and the per-site, MAC-keyed in-app fits in separate atomic files in app-private storage. The app fits only after an explicit save in the measurement tool. It uses the greatest measured distance as the in-app upper bound. The displayed fit metrics come from the captured medians. The uncertainty prior has a 3 dB floor.

## Manual Calibration

1. Open **Settings → Distance Calibration → Edit manual beacon values**. Choose a beacon by ID and MAC. Confirm the beacon is advertising by checking the live raw and filtered RSSI.
2. Enter its measured negative RSSI at 1 m in dBm (`A`) and its fitted path-loss exponent (`n`). Leave R² and RMSE blank when unavailable. The preview uses the draft A and n and the latest fresh filtered RSSI. It shows the substituted equation and flags results outside the positioning limit.
3. For a quick estimate, expand **Calculate n from two measurements**. Enter the RSSI measured at 1 m, the second straight-line distance greater than 1 m, and the RSSI measured there. Keep the phone orientation and line of sight consistent. Tap **Calculate and fill**. The tool computes `n = (A − RSSI₂) / (10 × log10(d₂))`, requires weaker RSSI at the farther point, fills A and n, and clears the optional fit metrics. A fit using multiple distances is generally more reliable.
4. Tap **Save** for each beacon and select **Manual Calibration** as the profile. If already selected, a save applies immediately and the app revalidates the position from fresh BLE. An unsaved beacon supplies RSSI for diagnostics and has no range contribution. **Reset** deletes the selected beacon’s manual fit only.

Manual values are saved to the separate, site-specific `distance_calibration_manual.json` atomic file in Android app-private storage. The app uses the beacon MAC when available and the configured ID for name-based beacons. A manual model starts with a nominal 1–10 m interval and a 4 dB RSSI uncertainty floor. Entered RMSE above 4 dB and low R² increase the uncertainty. They never enter the range equation. Two-point calibration supplies no measured residual or independent validation.

## Investigation of 200–240 m estimates

Production uses each beacon’s selected, MAC-matched calibration after applying the selected RSSI filter. The inverse log-distance formula uses negative dBm readings and returns metres. The optional metre limiter runs after conversion. The Normal estimator can map an optional limited distance back to equivalent RSSI to score its existing grid. This is the inverse of the same model and introduces no unit conversion or second range multiplication.

The configured B1 model reproduces the symptom with plausible weak readings. The table uses calculated inputs because no timestamped BLE log of the reported event was available.

| B1 profile | A | n | Fitted RSSI at 5 m | Example filtered RSSI | Calculated distance |
|---|---:|---:|---:|---:|---:|
| Original Experimental | −77.0 dBm | 0.810 | −82.66 dBm | −96 dBm | 221.66 m |
| Corrected Graph | −77.0 dBm | 0.762 | −82.33 dBm | −95 dBm | 230.25 m |

The shallow B1 slopes amplify weak readings far beyond the 10 m calibration interval. Corrected Graph is more sensitive to attenuation for B1 because its exponent is smaller. Previously, finite positive extreme ranges could reach a distance filter or the estimators. The code and supplied parameters establish that mechanism. The reported phone, active profile, individual packet and reason the signal was weak still need a field trace.

## Ranging, switching and fingerprinting

- The shared distance equation is `d = 10^((A − RSSI) / (10n))` metres. Both fixed profiles use 1–10 m as their calibration interval. A non-finite or invalid fit, an exponent below 0.5, and invalid RSSI cannot supply positioning ranges. Gross extrapolation beyond 25 m in the current deployment is excluded by both position estimators and given zero weight in fusion. A deployment with a longer measured model can use its validated upper bound when it exceeds 25 m. The receiver still shows the calculated value and rejection reason in **Positioning Monitor**. Modest extrapolation inside the limit retains the existing weight penalty and boundary treatment.
- The post-conversion limiter remains per beacon and retains the **Normal**, **0.1 m**, **0.5 m** and **1.0 m** modes. When the converted target is rejected, the limiter discards its state so a bogus target cannot yield apparently usable intermediate ranges. The next valid input initializes it again. A rejected raw advertisement can still coexist with a valid filtered reading according to the selected RSSI filter. Real packet timestamps and the existing freshness rules gate the source data.
- Changing the mode preserves the scan session, raw packets, RSSI histories and beacon coordinates. The app replaces the calibrated ranges and precomputed corridor RSSI grid, and clears direction history, pending radio corrections and live fusion state. The last reliable display stays visible as stale until the selected profile has fresh, consistent evidence. In production, the default validation window is 2.4 seconds of qualifying evidence. The time needed may be longer.
- **Fingerprint calibration** in Developer Tools still records and exports RSSI. Its optional position preview is independently controlled in **Distance Calibration**. The archived fingerprint points retain the original B3 MAC `68:09:47:77:10:DE`. The preview uses matching B1 and B2 entries where both are available and excludes the mismatched B3. Fingerprints are optional diagnostic measurements. Navigation uses the selected distance calibration, BLE filtering and PDR.

Run independent corridor trials for each selected profile, including both ends, the B2 crossing, loss of one beacon and switching while a marker is visible. Verify the current beacon MACs on the phone. The reported fit metrics establish no 0.5 m positioning accuracy claim.

## Build and checks

For the 14 Dec 2026 range guard and manual profile, Flutter analysis found no issues, all 270 automated tests passed with archived Android replay enabled, and the debug APK built and passed Android signature verification. The tests reproduce the B1 calculations, exclusion before smoothing, RSSI filter recovery, manual profile persistence and the settings preview. The APK was built and checked on the workstation. On-site BLE measurements remain pending. [Verification record](PROGRESS.md#ble-range-rejection-and-manual-calibration-for-14-dec-2026)

### Previous three-profile build

Flutter 3.47.5 and Dart 3.13.4 ran `flutter analyze --no-pub` with no issues. `flutter test --no-pub --reporter expanded` passed all 244 tests with the archived replay corpora enabled. New tests cover profile coefficients, extrapolation weights, capture and independent fits, selection persistence, incomplete or invalid data, and a held marker followed by fresh relocalization after a live switch. `flutter build apk --debug --no-pub` created `build/app/outputs/flutter-apk/app-debug.apk`. Android `apksigner` verified its signature, and the packaged deployment contains the three current MAC addresses and positions. APK SHA-256 `FCDF5AB3F503912C3DED38D6BA1619959C26732083DC11C8A44E67C64804DC82`. No Android device was connected for a live field check.
