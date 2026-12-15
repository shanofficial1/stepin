# Walking Pattern Dataset Collector

The collector records handheld walking and stationary handling for offline gait research. Open **Developer Tools → Walking Pattern Dataset Collector** on Android.

## Record and label a trial

1. Enter a participant pseudonym, choose the activity and hand, and set the intended inclination. Check **Expected steps**, which starts with an activity-specific example and can be edited or left blank. Add notes for grip, pace, phone motion or deviations from the trial plan.
2. Choose **50 Hz** or **100 Hz** as the requested rate for continuous sensors. Tap **Start**. Android may ask for physical activity permission to expose native step detector and counter events. The other available motion sensors can still record after a denial. Keep the app in view through the three-second countdown. Capture begins when the display says **Recording**.
3. Hold still briefly, perform the selected movement, then hold still before tapping **Stop**. For an isolated step or pair, leave about three seconds of stillness on both sides. If the native cumulative counter is part of the comparison, include a longer quiet tail to allow it to report. During the trial, the phone graphic and angle values show the most recent available measurement. The status records out-of-range roll for later analysis. [Android motion sensors and native step timing](https://developer.android.com/develop/sensors-and-location/sensors/sensors_motion)
4. Open **Sensor availability and rates** after Stop to see which streams registered and their observed rates. Tap **Save**, enter the actual manually counted steps, and confirm **Save**. Enter **0** for a verified stationary trial. Leave the field blank when the count is unknown. Enter comma-separated footfall offsets in whole milliseconds from recording start only when an independent timed reference is available. Native step events and the expected count are separate fields. Use **Edit ground truth** in the saved recording menu to correct the manual count or offsets later.
5. Repeat normal, slow, fast, backward and sideways trials with both hands, at different inclinations and with different participants and phones. Collect separate stationary controls for shivering, gentle repeated shaking, larger shaking, each rotation axis and other handling. Pair those controls with walking while shaking or rotating. [Detailed collection and reference-clock protocol](WAY_GAIT_FOOTFALL_PROTOCOL.md)

Backgrounding, screen-off or loss of window focus ends the current capture as interrupted. Reopen WAY and review the stopped trial before saving. A trial is saved only after confirmation. A draft abandoned by process termination may be cleared when a new trial starts.

## Export files

- For one trial, open its menu under **Saved recordings** and choose **Export JSONL**. To correct the manual count before exporting, choose **Edit ground truth**.
- For multiple trials, tick their boxes or tap **Select all**. Tap **Export selected ZIP**. The ZIP contains one JSONL file per selected trial. In Android's file picker, choose a local folder such as **Downloads**, then copy the files to the offline research machine. WAY sends files to the chosen destination on request.
- **Delete recording** removes the selected local file after confirmation. Exported copies are managed separately. The collector caps each trial at two minutes or 32 MiB and reserves storage within a 256 MiB dataset budget and a 500-recording limit. At the limit, export and delete selected trials to free space.

## JSONL schema version 1

The first row has `type: "metadata"` and `format: "way.walking.dataset"`. It contains the UUID-based recording ID, stable activity code and label, participant pseudonym, hand, intended inclination, notes, expected steps, actual steps, optional footfall offsets, the recording boundaries and duration, device metadata and sensor availability. The device ID is a random app-local identifier. It is separate from the participant ID and the phone model. It can change after clearing app data or reinstalling.

Subsequent rows have `type: "sample"`. Each row has a `sensor` key, Android sensor `timestampNanos`, callback `arrivalNanos`, Android `accuracy` indicator and the original `values` array. The header's `sensors` map describes units, value layouts, registration state, counts, reporting mode and native sensor details. For continuous sensors, `observedHz` uses the number of recorded samples and the span between their earliest and latest sensor timestamps. Native step sensors are event-driven and have no continuous observed rate. Missing sensors and denied step access are recorded as statuses. Non-finite sensor values are represented as JSON null. [Android sensor sample contract](https://developer.android.com/reference/android/hardware/SensorEvent)

| Sensor key | What the values represent |
|---|---|
| `accelerometer`, `linearAcceleration`, `gravity` | Android XYZ in m/s², each its own stream |
| `gyroscope` | Angular velocity XYZ in rad/s |
| `magnetometer` | Magnetic field XYZ in µT |
| `rotationVector`, `gameRotationVector` | Android rotation-vector components as delivered, with the optional scalar and standard rotation's heading-accuracy value preserved when present |
| `stepDetector` | Native step event value |
| `stepCounter` | Native cumulative count since reboot while active. A first reading can have a timestamp before trial start. Keep that reading as a potential baseline and retain the native timestamp. |

The Android axes are +X toward the screen's natural right edge, +Y toward its natural top and +Z outward from the screen. Flutter display rotation does not remap the stored axes. Each usable gravity, rotation or game rotation sample has its own derived `orientation` at that sample's timestamp. Quaternion rows add normalized XYZW using Android's rotation convention. The display prefers a fresh standard rotation vector, then a game rotation vector, then gravity. Raw rows remain time-stamped independently, with no interpolation or alignment in the collector. [Android sensor axes](https://developer.android.com/develop/sensors-and-location/sensors/sensors_overview#sensors-coords)

Inclination is `acos(abs(up_z))`, in degrees. A flat screen is 0° and a vertical screen is 90°. Sideways roll is `asin(up_x)`, the signed elevation of the screen-right axis. Below 5° inclination, the roll direction is treated as ambiguous and the row marks `rollState: "nearHorizontal"` with a null roll. Values outside ±35° have `outsideRoll: true` and stay in the file. These are research settings. Compass heading is unrestricted.

## Prepare model input

Use each JSONL as a complete acquisition group. Extract ZIPs without changing the recordings and retain the original IDs and file hashes. Assign whole recordings and participants to a split before creating training windows. Reserve additional phones for device-transfer evaluation. The collector uses a separate schema from the historical Step Test archives. Version 1 can be read with standard JSONL tools using one JSON object per line.

Use the sensor timestamps to reconstruct the individual step waveform. Compute relative time with `(timestampNanos − startNanos) / 1e9`, keeping timestamps as integers until subtraction. Use callback timestamps to study delivery. A footfall entered in milliseconds maps to `startNanos + offsetMs × 1,000,000`. The annotation alone does not establish external clock quality. Preserve synchronization evidence alongside the recordings.

Keep raw continuous signals for causal windows, waveform templates, Dynamic Time Warping and adaptive peak–valley replay. Random Forest, One-Class SVM and hybrid models can extract their own features offline. Keep positive event supervision separate from activity labels, counts, Android step output and any earlier detector. Preserve quiet lead-in and tail around isolated one- and two-step trials.
