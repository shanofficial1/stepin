# WAY step and BLE positioning

## Why the marker stayed still

A detected step incremented the production step counter and entered PDR. The previous production direction gate derived the sign exclusively from fresh BLE movement evidence. A stationary result gave the step zero corridor displacement. An uncertain result opened forward, stationary and backward hypotheses and held the marker. A later step with a known direction could advance all three existing hypotheses without resolving the marker. The onset-time check could also reject an accepted cycle that began before the latest BLE update and finished after it. Lower PDR confidence could hold a signed prediction a second time. The map and navigation were already reading the same published fusion position.

## Positioning settings

Open **Settings → Positioning**. Changes apply to the existing scanner and motion stream and persist across restarts. **Enable Step Detection** and **Enable Step-Based Position Updates** are independent. With counting enabled and position updates off, the production detector keeps counting and the marker follows BLE. Disabling detection also stops production displacement. Developer step tests remain available independently.

**Heading-assisted direction with BLE correction** is the default. If neither BLE nor a calibrated heading establishes direction, the marker can remain held and the Monitor explains why. To supply heading, confirm the map endpoints, then face B1 → B3 in **Developer Tools → Heading Alignment** and save the alignment. The heading indicator can be enabled separately in Map Display. **BLE-based direction** uses the range-trend estimate and keeps the stationary or uncertain result when geometry cannot establish movement.

Each accepted step is offered once to the production PDR service when enabled. The default step length is 0.50 m. A fresh moving BLE consensus takes precedence, including when the phone faces the opposite way. Otherwise, in heading-assisted mode, the signed displacement is the step length times the cosine of the phone direction relative to the aligned B1 → B3 axis. Within a projection magnitude of 0.25, the phone is treated as facing across the corridor and the step gives zero along-corridor displacement. Heading samples must pass the existing orientation-quality gate and may be at most 750 ms old at the decision. When measured step gyroscope energy exceeds 6.25 rad²/s², direction falls back to BLE. Heading alone produces no displacement.

An observable step starts from the last committed position when earlier steps remain unresolved. Its decision timestamp establishes ordering against a BLE update inside the step's detection window. The step's absolute time, uncertainty, speed budget, pending relocation and corridor edges still constrain what can be applied. The 19.2 m geometry and B1, B2 and B3 installation points are preserved.

The fusion controller publishes a signed prediction immediately. For the first 1.2 seconds of a continuous direction, a BLE observation still within the pre-step stationary deadband and pulling against that prediction is deferred. Immediately overlapping contributor timestamps can also defer a contradictory round. Subsequent fresh and sufficiently reliable BLE corrects drift. The normal adaptive and increment modes retain their measurement-quality and large-correction gates. The position used by both the map and navigation remains the authoritative fusion position.

## BLE filters

| Mode | What it does |
|---|---|
| **No Filtering** | Takes the latest valid raw RSSI and computes distance on the selected calibration. Qualified radio positions update directly, with no temporal position blend, jump confirmation or marker tween. Freshness, fitting, ambiguity, range confidence and corridor bounds still apply. With PDR on, a stale BLE result still cannot undo a recent step before independent evidence arrives. Measurements can fluctuate visibly. |
| **Existing Adaptive Filter** | Retains the production median/MAD rejection, timestamped adaptive smoothing, slew rate and sustained signal-change recovery. |
| **0.5 dB Increment Filter** | Initializes from the first fresh packet. Moves a maximum of 0.5 dB toward the newest valid target on each logical update. |
| **1.0 dB Increment Filter** | Same standalone limiter with a 1.0 dB maximum. |

Increment modes share one logical timer with separate state for each beacon. The interval defaults to 100 ms and can be adjusted in Settings. Extra advertisements replace the latest target without moving filtered RSSI. Updates stop when a beacon's latest measurement goes stale, and the next fresh reading can initialize a new baseline. The previous actual packet timestamp stays attached to a progressing output so a timer cannot create new radio observations. The limiter clamps changes both ways and finishes at the target without overshooting. Switching modes clears the derived radio state and revalidates from new packets while keeping beacon identities, calibration and the known display position. The values describe changes in dB.

## Optional distance filter, estimator and stationary hold

All three controls are saved under **Settings → Positioning**. Existing installations default to **Normal** for both new selectors and **Off** for stationary hold.

| Setting | Behaviour |
|---|---|
| **Estimated Distance Filter** | **Normal** uses the current calibrated range. The **0.1 m**, **0.5 m** and **1.0 m** modes limit each beacon's calibrated range change in either direction per logical update after RSSI conversion. Each beacon initializes from its first valid fresh range and tracks its latest target without overshoot. The interval defaults to 100 ms and is shared with the existing RSSI increment scheduler. Stale samples expire according to the original packet timestamp. |
| **Position Estimation Method** | Choose **Normal**, **Nearest Beacon Distance**, or **Two-Beacon Distance Ratio**. Normal retains the existing corridor RSSI fit with its reliability weighting. If a distance limiter is selected, the estimator scores the calibrated RSSI equivalent of the limited range while beacon quality uses the measured RSSI. |
| **Stationary Position Hold** | Holds an established position with stationary evidence while scanning, filtering and the heading cone continue. Recent accepted walking steps or consistent fresh BLE movement release the hold. Initial localization, resume and recovery after a loss of fresh beacon data can proceed. If motion is indeterminate and the hold has already engaged, it stays engaged until valid movement or a relocalization condition is observed. |

**Developer Tools → Positioning Monitor** shows the distance filter, per-beacon converted range, limited range and last change in metres, selected estimator, contributing pair, pair confidence and whether stationary hold is active. The smaller increment modes can lag genuine changes. Weak signals or a missed step can delay release of stationary hold, and a false accepted step can release it early.

## Beacon-pair position estimates

Open **Settings → Positioning → Position Estimation Method**. The saved `nearestTwo` selection continues to use the ratio under its new label. Both pair methods rank fresh usable calibrated ranges from all configured beacons and need two distinct corridor coordinates. The existing 25 m range guard for this corridor still applies before pair selection. The formulas use `xA < xB` and `L = xB − xA`.

- **Nearest Beacon Distance** uses `xA + min(dA, L)` when the lower-coordinate beacon is closest and `xB − min(dB, L)` when the other is closest. A range longer than the segment clamps the estimate to its opposite endpoint. The lower coordinate wins an exact tie when acquiring a pair. An established reference is retained while the two ranges differ by less than 0.35 m.
- **Two-Beacon Distance Ratio** uses `xA + (dA / (dA + dB)) × (xB − xA)`. The positive ranges keep the result on the segment. The formula continues to use both actual lengths when a range exceeds the segment.

A replacement pair must improve the distance to its entering beacon or beacons by at least 0.35 m and repeat on a second independent observation. A stale, invalid or otherwise unusable member can be replaced immediately. Noisy or extrapolated ranges and disagreement between the range sum and the segment length reduce confidence. Closure disagreement contributes a bounded penalty, so moderate mismatches can still produce provisional fixes. The existing fusion confidence, jump, stationary-hold and Step-Priority correction gates remain in force.

The Monitor displays the pair used by the reliability-weighted estimator, the measured closest beacon, any retained near-tie reference, the segment length, the estimate and its confidence. It flags provisional estimates, ranges beyond the segment and actual nearest-distance clamping. Slant range, body obstruction, multipath and uncertain selection near B2 still require physical comparison.

## Step-Priority (experimental)

Open **Settings → Positioning → Positioning mode** and select **Step-Priority (experimental)**. Keep **Enable Step Detection** and **Enable Step-Based Position Updates** on. The selection and correction settings persist. **Normal** is the default, and disabling either step switch continues with Normal BLE positioning until both switches are enabled again.

1. WAY first uses the selected calibration, RSSI filter and BLE estimator to confirm a fresh origin. When a distance increment filter is selected, origin acquisition uses the latest usable calibrated ranges before the increment limiter. After acquisition, each beacon’s limiter initializes from its current valid range and resumes ordinary incremental updates. Resume after inactivity repeats fresh acquisition.
2. A step accepted by the existing detector advances the marker by exactly 0.50 m when recent multi-beacon range trends establish a corridor direction. The movement stops at the corridor endpoint. An accepted step can still count while the marker holds if BLE reports stationary or direction is unclear. Phone facing and planned destinations do not select direction in this mode.
3. While active, BLE continues to scan and can confirm the tracked location. The signed disagreement is `BLE position − step position`. Estimates within the threshold can refresh confidence while the marker stays fixed. A larger disagreement requires a quality-gated fix with at least two usable contributors, at least three timestamp-independent rounds and sufficient elapsed validation time. The signed offsets must remain consistent within the selected tolerance. Steps can continue during validation, so the offset is measured from the step position at each round. If the evidence changes, expires or returns within the threshold, the earlier proposal loses its support.
4. An approved correction applies the mean supported offset once to the current corridor position, with the existing marker animation and correction cooldown. A reliable and sustained BLE disagreement can also recover a position after enough steps were missed. Foreground startup and resume use the separate initial localization gate.

| Step-Priority setting | Default |
|---|---:|
| Correction validation time | 2.4 s |
| Minimum BLE disagreement | 1.50 m |
| Agreement tolerance between rounds | 0.60 m |

**Positioning Monitor** reports the active mode, reason, disagreement, independent round count, time span and any applied correction, with the same information recorded in its event log. **System Test** also shows the latest correction reason and round count. Normal’s adjustable step length, heading assistance and independent stationary hold are still available in Normal mode.

The first steps after starting or turning may count without displacement while BLE resolves the new direction. Weak or intermittent coverage can postpone direction or correction, especially with only one usable beacon. The fixed 0.50 m stride can drift when actual stride differs, and a sustained correlated BLE bias can still produce a wrong correction. The correction threshold can leave smaller offsets in place. These behaviours need corridor measurements on the intended phone.

## Physical check

### Simple Two-Beacon Tracking

Enable **Settings → Positioning → Simple Two-Beacon Tracking** to use the two shortest fresh usable calibrated ranges. The target is the distance-ratio point on their connecting corridor segment. The selected RSSI filter and calibration still apply. The toggle takes precedence over the saved position estimator, distance increment filter, stationary hold, step displacement, Step-Priority and BLE correction settings. Turning it off restores those preferences.

The first usable pair establishes the active corridor segment. With a single usable range `d` from a beacon at corridor coordinate `x`, Simple tracking tests `x − d` and `x + d` against that segment. At a segment endpoint, the allowed direction is into the segment. For an interior beacon with two possible positions, the tracker chooses the one closer to the current marker only when recent side evidence and the difference between the candidates support it. The margin uses the beacon's RSSI calibration noise propagated to distance, with a 0.60 m minimum. Unresolved ranges and complete signal loss leave the marker at its current position. The most recent edge stays in session memory. A cold restart restores the saved marker and waits for a fresh pair to establish an edge.

After initial placement, the map follows the newest target by at most 0.50 m per 500 ms update and animates between updates. This applies through fallback, recovery and pair changes. The map keeps the marker, available heading and active route visible while showing a compact signal status. Bluetooth and permission problems have separate statuses. Navigation updates from the displayed position. A clamped, extrapolated, ambiguous or history-resolved single range cannot confirm arrival. A fresh, unambiguous single range can count toward arrival only when the marker is within 0.50 m of the target and normal confidence, uncertainty and dwell checks pass.

Walk past B2 in each direction and interrupt each beacon in turn. In **Developer Tools → Positioning Monitor**, compare the usable beacon count, chosen pair or remaining beacon, last edge, target, marker, signed increment, confidence and hold reason. Near B2 with an active B1–B3 edge, leave only B2 available and check that an ambiguous fix holds. Interrupt all signals, rotate the phone, restore coverage, and restart the app. Compare position and destination distance against surveyed points on the aligned corridor.

Use **Developer Tools → Positioning Monitor** at a known place on the corridor. Confirm the phone heading, the B1 → B3 map bearing, the selected direction and the difference between requested and applied displacement. Compare walking toward both ends, walking backwards, stepping sideways, standing and turning the phone, and passing B2. Disable step updates and verify the count keeps increasing while the displayed position responds only to BLE. Disable detection and verify BLE continues to position. Compare the four filters during beacon dropout and recovery. Switch profiles with a trusted marker, then verify fresh settling and record the actual distance and CSV. The unweighted raw RSSI fit and weighted selected-filter fix are shown separately in the Monitor. Device-level latency, ranging and direction accuracy require on-site measurement.

Repeat with each estimated distance filter, watching for lag as you pass B2, and compare the two estimators at measured points. With stationary hold on, localize from a cold start, stand and rotate the phone, then take a step in either corridor direction. Check that the cone continues to track when the marker is held. Repeat after a beacon dropout and a screen-off/resume cycle. With step detection off, use the Monitor to verify that fresh, consistent BLE movement releases the hold.

## Previous step-to-marker build verification

`flutter analyze --no-pub` found no issues. `flutter test --no-pub --timeout 60s --reporter expanded` passed all 260 tests with the available archived replays enabled. The new tests exercised accepted step delivery and publication, both signed directions, heading without movement, count-only and BLE-only operation, lagging versus corrective BLE, independent beacon filtering, configured cadence, expiry, mode switching and persistent options. `flutter build apk --debug --no-pub` built the APK and Android `apksigner` verified its signature. APK SHA-256 `A2390E85B456666ED302B2F4B52E1F67495C5FDBD7F1B287EC68516887EB5EE1`. No Android phone was attached for physical testing.
