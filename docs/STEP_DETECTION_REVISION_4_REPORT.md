# WAY experimental step detector Revision 4

11 December 2026 · Offline replay of Android sensor recordings

**Context-Aware Multi-Axis Adaptive Step Detector with Wrist-Motion Compensation**

Revision 4 is selectable in Developer Tools. Revision 2 continues to supply production PDR and sensor fusion. Revision 4 uses the same causal IMU alignment for live diagnostics and replay. It has no radio or positioning dependency.

In the newer development group, Revision 4 reduced zero-step detections from **27 to 1** and the sum of absolute trial count errors from **59 to 11** relative to Revision 3. It counted **73 across the 73 expected moving steps**, with undercounts and overcounts cancelling. In the original transfer group, false counts remained at five and the absolute trial error grew from seven to eleven. These are replay comparisons with count-level labels.

## Corpus and reproduction

The newer development set contains **17 unique recordings and 42,023 raw readings**. The available export folder contained the 17 unique JSONL files. The reported 18th duplicate was absent from that folder. The replay deduplicates by exact file bytes before reading counts. A verification run with a temporary 18th copy yielded the same 17 trials and 42,023 readings. The previous nine captures contribute **22,004 raw readings** and provide a separate transfer comparison. Both groups were available during development and independent field validation remains pending.

Ten new captures have blank `actualSteps`. Their targets come from the agreed protocol. The eight stationary activities have inferred zero, Single step has inferred one and Two steps has inferred two. The seven ten-step walking activities have recorded manual counts. The original nine all have manual count metadata. These targets and labels live in the replay harness. The detector receives only sensor data. No capture in either group has timestamped independent footfalls.

Run from the repository. Set the paths to the folders holding the unmodified exports.

```powershell
$env:WAY_REVISION4_CORPUS = "$env:USERPROFILE/Downloads/Telegram Desktop"
$env:WAY_REVISION3_CORPUS = "$env:USERPROFILE/Downloads"
$env:WAY_REVISION4_DETAIL = "1"
flutter test test/app/revision4_field_corpus_test.dart --reporter expanded
```

Before editing the detector, the replay reproduced the archived Revision 1, 2 and 3 decisions wherever available. The final test checks timestamp, outcome and primary reason against those archives and verifies time and decision equality on a second identical pass. The test prints per-trial JSON metrics. The detail setting adds the four candidate-input comparisons and full Revision 4 decision evidence. Android native reference events remain tied to their original hardware capture. [Replay test](../test/app/revision4_field_corpus_test.dart)

| New file | Readings | SHA-256 prefix |
|---|---:|---|
| `stationary1.jsonl` | 2012 | `D03A16ED5640` |
| `smallskaing1.jsonl` | 4104 | `27FA04099FE0` |
| `naturalshivering1.jsonl` | 2084 | `FDA20964889A` |
| `gentilrepaetedskaing1.jsonl` | 2615 | `40503881AA82` |
| `largeshaking1.jsonl` | 2248 | `B1553C03FCEB` |
| `xroattion1.jsonl` | 6112 | `333123783D54` |
| `yrotation1.jsonl` | 2736 | `4EF841BC6339` |
| `zdirection1.jsonl` | 3716 | `F3C6CD58A848` |
| `single.jsonl` | 1225 | `05836B54EFBF` |
| `twostep.jsonl` | 1103 | `94599C964019` |
| `motion-1796967339314234-45fb382f.jsonl` | 2428 | `423F60B7CB99` |
| `motion-1796967369550583-4aa4ba2f.jsonl` | 1964 | `ADBFA313D05C` |
| `motion-1796967387174161-67aee732.jsonl` | 2472 | `A0DFE1F66312` |
| `motion-1796967416017208-ac44a92a.jsonl` | 1717 | `4F0DE515931C` |
| `motion-1796967459315068-8226cad7.jsonl` | 1972 | `AD8D650BBFF3` |
| `motion-1796967488000228-9fe56f4b.jsonl` | 1811 | `18A11C5BDFA1` |
| `motion-1796967506147963-d76d7527.jsonl` | 1704 | `DC0DB21AF4B9` |

The original source files and hash prefixes are listed in the [Revision 3 report](STEP_DETECTION_REVISION_3_REPORT.md#data-and-reproduction).

## Revision 3 failures

- **Stationary handling.** Revision 3 reproduced 27 false accepts and all 27 carried `rotationDetected=true`. It counts 41 events against 73 expected in the moving trials. The rotation flag reports movement of the handset. It cannot distinguish translation on foot from manipulation. The supplied dominant-axis shares were X 93.0%, Y 98.6%, normal 48.7%, slow 46.5% and walking while rotating 86.3%. The replay also computes this feature from gyro energy held between successive gyro timestamps within each accepted candidate window. Exact percentages vary with window selection and aggregation. Near-single-axis rotation and walking with phone rotation overlap.
- **Why Y regressed.** Revision 3 no longer applies Revision 2's hard vertical-share gate and uses a different confidence score and wrist gate. For each of the ten Y false accepts, the nearest Revision 2 candidate was rejected. Its primary reasons were rotation dominance four, off-axis motion three, confidence two and duration one. Several reasons co-occurred. Median per-candidate R3 fitted variance explained was 0.458, below its 0.64 wrist-rotation gate. The accepted Y candidates had median angular RMS around 5.38 rad/s and median sweep 1.44 rad. High angular motion was present even as the model left substantial unexplained acceleration. Changes in wrist pivot, grip, orientation error and acceleration of the wrist itself can all leave residuals. Only rotation and residual behaviour are measured by these captures.
- **Correlation availability.** R3 computes the two lag bands only if a credible fit has explained fraction ≥0.50, candidate duration ≤350 ms, and the earlier strong-rotation branch has not already fired. Even then, a lag can lack eight close timestamp pairs, sufficient signal variance or enough pre-roll. Only 12 fast and 13 slow values were available among the 68 R3 accepts in the newer corpus. R4 samples correlations from rolling context regardless of which candidate branch fired. Both bands were available for all 74 R4 accepts in that corpus. A blank still means the history lacks usable pairs or variance.
- **Slow and normal gait.** R3 opens a cycle on either sign at 30% of its frozen threshold and expects a positive peak and return. Small negative excursions can start a cycle that later times out, or an early positive oscillation can close it before the useful peak. Slow walking opened 23 candidates and accepted two, with ten incomplete cycles. Normal walking opened 18 and accepted four, with six incomplete cycles. Timing and waveform checks also rejected candidates. The long negative-to-positive sequences can exceed R3's 850 ms rise gate. Counts and peak shapes support fragmentation as a mechanism. Footfall labels would be needed to attribute an individual lost step.
- **Walking while shaking.** R3 opened 39 cycles, accepted three and rejected 32 for minimum duration. The 25 ms vertical smoother leaves short handling peaks that cross the return threshold quickly against the 215 ms minimum cycle duration. Adaptive amplitude can change candidate onset, but a 265 ms accepted-peak refractory check accounted for two R3 rejections in this trial. Refractory alone cannot explain the 32 short closures.

Rolling context measurements below are medians at all R4 closed candidates with the relevant evidence available. They include rejected candidates. Separately, integrating the raw gyro data over accepted R3 candidate windows gave X 93.1%, Y 98.7%, normal 48.7%, slow 47.7%, and walking while rotating 86.2% dominant-axis share.

| New activity | R4 candidate count | Dominant share | Angular RMS rad/s | Angular acceleration RMS rad/s² | Fit explained | Relative lever change | Residual/raw RMS |
|---|---:|---:|---:|---:|---:|---:|---:|
| X-axis rotation | 96 | .965 | 3.88 | 74.0 | .734 | .080 | .676 |
| Y-axis rotation | 37 | .989 | 5.91 | 119.6 | .304 | .116 | .980 |
| Z-axis rotation | 3 | .956 | 3.41 | 33.3 | .137 | .331 | .970 |
| Normal walking | 12 | .466 | .45 | 10.1 | .180 | .537 | .999 |
| Slow walking | 13 | .448 | .40 | 8.9 | .171 | .522 | 1.000 |
| Walking while rotating | 22 | .744 | 6.00 | 98.7 | .534 | .104 | .686 |
| Walking while shaking | 29 | .746 | 8.89 | 312.8 | .690 | .065 | .580 |

Y shows strong single-axis angular acceleration even though compensation removed little residual energy. Walking while rotating has a similar angular rate with a less concentrated axis and bigger absolute residual RMS (4.49 versus 2.48 m/s²). The model fits walking with shaking strongly, with a stable lever, so a high explained fraction cannot be the only handling veto. Revision 4 checks the shape of the residual pulse as well as these context features.

## Architecture and equations

~~~mermaid
flowchart TD
  A[Shared raw IMU and causal alignment] --> B[Revision 2 production detection]
  B --> C[Accepted production steps to PDR and fusion]
  A --> D[Opt-in Revision 4]
  D --> E[Rolling wrist-motion and angular context]
  E --> F[Compensated vertical signal and horizontal support]
  F --> G[Adaptive trough and positive pulse]
  E --> H[Validate each pulse with context]
  G --> H
  H --> I[Step Test counts and local export]
  H --> J[System Test preview and local trace]
~~~

Let `R` be device-to-world attitude, `a` the device acceleration with gravity removed, `ω` device gyro rate, and `α = Δω/Δt` the causal derivative. The 3×3 wrist basis `B` maps a fixed device-frame lever `r` to accelerations consistent with that angular motion.

```text
B r = α × r + ω × (ω × r)
λ(dt) = exp(−dt / 0.40 s)
G = Σ w (B − mean(B))ᵀ(B − mean(B))
d = Σ w (B − mean(B))ᵀ(a − mean(a))
r̂ = (G + 0.06 trace(G) I)⁻¹ d
fit = clamp((2 dᵀ r̂ − r̂ᵀ G r̂) / Σ w ‖a − mean(a)‖², 0, 1)
a_res = a − clamp(fit / 0.65, 0, 1) B r̂
z = (R a_res)z
h = sqrt(max(0, ‖a_res‖² − z²))
axisShare = max(EMA(ωx²), EMA(ωy²), EMA(ωz²)) / EMA(‖ω‖²)
residualRatio = sqrt(EMA(‖a_res‖²) / EMA(‖a‖²))
```

The fit uses sample intervals as weights and ages the previous sums by `λ`. A new estimate is used on subsequent samples. `a_res` falls back to `a` when there is no credible estimate. Device-to-world yaw does not affect `z` or `h`. The dominant gyro axis follows the energy distribution, without special X/Y/Z rules. Angular acceleration, residual amplitude and stability of the estimated lever contribute context. Gyro rate, axis dominance and repeat similarity each require corroborating evidence.

| Stage | Implemented settings |
|---|---|
| Sensor validity | Shared alignment uses up to 100 ms orientation age and resets on input gaps over 160 ms. Wrist compensation uses gyro age ≤40 ms and differentiates samples 5–60 ms apart. Without fresh gyro, a sufficiently shaped pulse can still pass. |
| Rolling context | Fit and lag snapshots at least 100 ms apart. Time constant 0.40 s. Fit needs ≥0.19 s weighted fit duration, ≥0.58 gyro coverage, at least six samples and usable centered energy. Compensation requires fit ≥0.28, lever ≤0.25 m and smoothed gyro energy ≥0.12 (rad/s)². Relative lever change is `‖r_new−r_old‖/(‖r_new‖+0.01 m)`. |
| Lag matching | Fixed 64-sample ring, ±15 ms nearest-time pairing, ≥8 pairs per lag and variance ≥0.02 in each window. Vertical fast lags 160/200/240/280/320/360 ms and slow lags 420/500/600/720/880/1040 ms. The dominant angular axis scans the fast lags plus 420 and 500 ms. |
| Rotation context | Angular RMS ≥0.73 rad/s, axis share ≥0.92, angular acceleration RMS ≥14 rad/s² and residual RMS ≤0.072 m × angular acceleration RMS form one joint check. Another requires angular RMS ≥1.15, axis share ≥0.86 and either repeated angular motion (correlation ≥0.61) with additional fit/vertical-repeat evidence, or fit ≥0.51 with lever change <0.40. |
| Oscillatory context | Angular RMS ≥0.28 with a valid lever and either fit ≥0.56 plus residual ratio <0.80, or lever change <0.54 with corroborating fit/repetition or fit/acceleration evidence. The remaining contexts capture mixed angular movement, translation-like energy, and quiet input. |
| Candidate start and return | 90 ms low-pass followed by subtraction of a 460 ms baseline. A 1.15 s average of capped absolute signal drives `T = clamp(1.55 × noise, 0.85, 1.65)` m/s². Track the trough before opening on a positive signal ≥0.69 × 0.46 m/s² and prominence ≥0.57 × T. Confirm a peak after ≥38 ms and a drop ≥max(0.16 m/s², 0.29 × amplitude), or up to 200 ms after its last increase. An open candidate expires at 1.4 s. |
| Pulse validation | Require 40–1120 ms from trough to peak, amplitude ≥T, peak in 0.46–8.5 m/s², positive lobe ≥55 ms and balance ≥0.12 or multi-axis support (peak ≥1.05, horizontal RMS ≥0.45 m/s²). The score floor is 0.60. Weak peaks during wrist activity and ambiguous startup rotation have additional corroboration checks. |
| Walking with handling | A broad independent pulse requires at least 100 ms rise, ≥95 ms positive width or ≥150 ms with strong short-lag repetition, shape support, and peak ≥max(1.25 m/s², 0.44–0.86 × residual RMS). It can pass the oscillation context. To pass the rotation context it additionally needs dominant share <0.92 and residual RMS ratio >0.62. |
| Duplicate protection | Minimum peak spacing 320 ms. The floor can increase to at most 450 ms, based on 45% of recent trusted peak intervals. Following a long pause or sensor gap the cadence memory clears. Cadence can suppress duplicates. It supplies no acceptance credit and the first pulse can be validated immediately. |

With `ramp(x,l,u)=clamp((x−l)/(u−l),0,1)`, prominence `A`, threshold `T`, balance `b`, horizontal RMS `h`, peak `p` and positive width `w` in seconds, the pulse score is:

```text
score = .47 + .19 ramp(A/T, 1, 2.3)
            + .14 max(ramp(b, .07, .34), ramp(h, .45, 1.45))
            + .13 ramp(p, .40, 1.30) + .07 ramp(w, .04, .14)
```

This is a deterministic score. The short-context rules improved separation on some activities and still overlap with genuine mixed motion. A tree would need time-labelled positive and negative candidates across repeated grips, people, phones and speeds. Trial-level counts, one capture per newer activity and overlapping windows cannot supply that training and validation protocol. No tree was trained. Use complete unseen trials, with participant/device separation where possible, for future validation. [Revision 3 regression derivation](STEP_DETECTION_REVISION_3_REPORT.md#algorithm-and-thresholds)

## Choosing the candidate input

The comparison changes only the signal entering the same filter and pulse finder. Horizontal and linear magnitudes are centred by that filter, since their raw values have no signed valley. All modes use the same rolling context evidence and compensation pipeline for the validator. A magnitude's extra peaks need not correspond to extra footfalls.

| New trial | World vertical candidates / accepted | Horizontal magnitude | Gravity-removed magnitude | Wrist-compensated vertical |
|---|---:|---:|---:|---:|
| Slow walking | 13 / 11 | 14 / 9 | 17 / 10 | 13 / 11 |
| Normal walking | 12 / 9 | 12 / 6 | 13 / 8 | 12 / 9 |
| Walking while shaking | 38 / 5 | 24 / 2 | 27 / 4 | 29 / 6 |
| Walking while rotating | 26 / 13 | 30 / 7 | 28 / 7 | 22 / 10 |
| Small shaking | 109 / 2 | 38 / 6 | 48 / 11 | 78 / 0 |
| Y-axis rotation | 35 / 0 | 42 / 0 | 42 / 0 | 37 / 0 |

The signed compensated signal was selected for candidate timing. Horizontal residual RMS remains validation evidence, including for sideways and backward walking. Compensation lowered fragmentation in the shaking and rotating walking replays. The Y-rotation comparison shows the context validator rejecting candidates from all input variants. An almost entirely horizontal step can still fail to open a candidate.

## Replay results

Each cell shows **detected / absolute count error**. Zero-step accepts are stationary false counts. Expected counts marked **protocol** were inferred from the agreed activity. A walking subtotal can conceal compensating errors.

| Corpus | Walking expected | Walking detected R1 / R2 / R3 / R4 | Stationary false counts R1 / R2 / R3 / R4 | Sum of absolute errors R1 / R2 / R3 / R4 |
|---|---:|---:|---:|---:|
| Newer development captures | 73 | 34 / 15 / 41 / 73 | 65 / 41 / 27 / 1 | 104 / 99 / 59 / 11 |
| Original transfer captures | 11 | 8 / 5 / 13 / 17 | 78 / 67 / 5 / 5 | 83 / 73 / 7 / 11 |

### Newer development captures

| Activity | Expected | R1 | R2 | R3 | R4 |
|---|---|---:|---:|---:|---:|
| Stationary | 0 (protocol) | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Small shaking | 0 (protocol) | 11 / 11 | 3 / 3 | 6 / 6 | 0 / 0 |
| Natural hand shivering | 0 (protocol) | 3 / 3 | 0 / 0 | 0 / 0 | 0 / 0 |
| Gentle repeated shaking | 0 (protocol) | 4 / 4 | 1 / 1 | 3 / 3 | 1 / 1 |
| Large shaking | 0 (protocol) | 1 / 1 | 0 / 0 | 0 / 0 | 0 / 0 |
| X-axis rotation | 0 (protocol) | 45 / 45 | 37 / 37 | 8 / 8 | 0 / 0 |
| Y-axis rotation | 0 (protocol) | 1 / 1 | 0 / 0 | 10 / 10 | 0 / 0 |
| Z-axis rotation | 0 (protocol) | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Single step | 1 (protocol) | 1 / 0 | 0 / 1 | 1 / 0 | 1 / 0 |
| Two steps | 2 (protocol) | 1 / 1 | 0 / 2 | 1 / 1 | 2 / 0 |
| Slow walking | 10 | 2 / 8 | 1 / 9 | 2 / 8 | 11 / 1 |
| Normal walking | 10 | 5 / 5 | 3 / 7 | 4 / 6 | 9 / 1 |
| Fast walking | 10 | 9 / 1 | 9 / 1 | 10 / 0 | 11 / 1 |
| Backward walking | 10 | 8 / 2 | 0 / 10 | 5 / 5 | 12 / 2 |
| Sideways walking | 10 | 7 / 3 | 1 / 9 | 7 / 3 | 11 / 1 |
| Walking while shaking | 10 | 1 / 9 | 1 / 9 | 3 / 7 | 6 / 4 |
| Walking while rotating | 10 | 0 / 10 | 0 / 10 | 8 / 2 | 10 / 0 |

### Original transfer captures

| Activity | Expected | R1 | R2 | R3 | R4 |
|---|---|---:|---:|---:|---:|
| Stationary | 0 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Small shaking | 0 | 32 / 32 | 26 / 26 | 0 / 0 | 0 / 0 |
| Natural hand shivering | 0 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Gentle repeated shaking | 0 | 0 / 0 | 1 / 1 | 0 / 0 | 3 / 3 |
| Large shaking | 0 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| X-axis rotation | 0 | 46 / 46 | 40 / 40 | 5 / 5 | 2 / 2 |
| Single step | 1 | 0 / 1 | 0 / 1 | 1 / 0 | 1 / 0 |
| Backward walking | 5 | 6 / 1 | 3 / 2 | 6 / 1 | 9 / 4 |
| Sideways walking | 5 | 2 / 3 | 2 / 3 | 6 / 1 | 7 / 2 |

In the newer trials, all three rotation controls replay with zero R4 counts. New gentle repeated shaking still yielded one. Walking while shaking produced 6 of 10 counts. In the original trials, gentle repeated shaking yielded three false counts and X-axis rotation two. R4 counted nine and seven in the two five-step original walks. Those transfer results expose the cost of the more permissive pulse generator.

### Candidate rejection reasons

Codes show primary reasons per trial. **A** weak amplitude, **C** confidence/handling score, **D** duration, **E** acceleration energy/peak, **G** sensor gap, **I** incomplete cycle, **O** off axis, **R** rotation-dominant, **S** oscillatory handling, **T** weak translation, **U** duplicate impact, **V** irregular waveform, **W** waveform shape/order. The JSON result includes full names.

#### Newer development captures

| Activity | R1 | R2 | R3 | R4 |
|---|---|---|---|---|
| Stationary | I5 W1 | D1 I5 W1 | D1 I5 W1 | A2 |
| Small shaking | A1 C2 D83 I4 O1 U7 W2 | A1 C1 D86 I4 O1 R9 U3 W3 | D91 I2 R8 U2 V1 W3 | A20 D4 S50 W4 |
| Natural hand shivering | A2 D43 I3 U3 W5 | A2 D45 I3 R3 W6 | A2 D45 I3 V3 W6 | A12 R2 |
| Gentle repeated shaking | A1 C10 D6 I9 O1 W1 | A1 D8 I7 R12 W4 | A1 D6 I6 R12 U2 V1 W2 | A7 S13 |
| Large shaking | D6 E12 O1 U1 W19 | D7 E10 O2 W21 | D7 E10 S2 W21 | A1 D1 E1 R2 S38 |
| X-axis rotation | C12 D13 I1 O3 U4 W3 | C14 D13 I1 O2 R1 U4 V3 W7 | D17 I1 R52 S1 V3 W4 | A14 D2 R63 S12 W5 |
| Y-axis rotation | C5 D23 I2 O6 U1 W8 | C2 D26 I2 O5 R4 W8 | D19 I2 U5 V3 W8 | A3 D1 R22 S7 W4 |
| Z-axis rotation | D3 I3 W2 | D3 I3 W2 | D3 I3 W2 | A2 R1 |
| Single step | I3 W1 | I3 T1 W1 | I2 W2 | A1 S1 |
| Two steps | A1 C1 D3 I2 W2 | A1 C1 D3 I2 T1 W2 | A1 D3 I2 V1 W2 | A3 U1 |
| Slow walking | A1 D6 I11 O1 W3 | A1 D6 I11 O1 R1 W3 | A1 D5 I10 V2 W3 | A1 U1 |
| Normal walking | C1 D1 I5 W6 | D1 I5 R2 T1 W6 | A1 D3 I6 V1 W3 | A1 U1 W1 |
| Fast walking | D1 I3 O1 | D1 I3 O1 | D1 I4 U1 | A2 U2 |
| Backward walking | C1 D3 I1 U3 W3 | D5 I1 R9 T1 W3 | D3 I1 U2 V5 W3 | U4 |
| Sideways walking | D4 I3 O1 U1 W1 | D6 I4 O1 R5 W1 | D3 I3 U2 V1 W1 | U2 |
| Walking while shaking | C3 D34 I2 U1 | C2 D36 I2 R1 | D32 I1 U2 W1 | D5 S12 U4 W2 |
| Walking while rotating | C9 D14 I1 O5 W3 | C8 D15 I1 O6 V1 W2 | D7 I1 R2 U3 V3 W4 | A2 R1 S5 U3 W1 |

#### Original transfer captures

| Activity | R1 | R2 | R3 | R4 |
|---|---|---|---|---|
| Stationary | — | — | — | — |
| Small shaking | I2 U3 W2 | D1 I2 R7 U1 W2 | D1 I2 R3 S31 W2 | A11 R1 S24 W1 |
| Natural hand shivering | A1 C1 D15 I5 W6 | A1 D15 I5 R1 W6 | A1 D15 I5 V1 W6 | A8 D1 S3 W1 |
| Gentle repeated shaking | C11 D32 E7 I1 O1 W5 | C8 D32 E8 I1 O1 R1 U1 W4 | D33 E8 I1 R11 W4 | A3 D5 S23 U2 W2 |
| Large shaking | D5 E3 I2 O1 W3 | D5 E3 I2 O1 W3 | D5 E3 I2 V1 W3 | E6 R5 W5 |
| X-axis rotation | A1 C5 D17 I2 U12 W8 | A1 C2 D16 I2 R8 U12 V1 W8 | D29 I1 R52 U2 V2 W2 | A23 D4 R25 S33 U1 W6 |
| Single step | C1 I2 | I2 T1 | I2 | — |
| Backward walking | A1 D3 I4 O3 U1 W2 | D4 I4 O4 R3 W2 | D2 I4 S2 U2 V2 W2 | A4 U2 |
| Sideways walking | A1 C1 D3 I4 O4 U1 W2 | A1 C1 D3 I4 O4 U1 W2 | A2 D3 I4 U2 V1 W1 | A4 U4 |

### Workstation processing and peak-to-decision latency

Each cell gives **processing µs / accepted-event median, p95 ms**. The second replay pass was measured inside the diagnostic motion session, excluding file loading and UI. Values can vary with host scheduling and JIT. An em dash means the revision accepted no events. These latencies start at the estimated signal peak.

Across the 31,517 motion-session calls in the newer corpus, measured processing was 23.1, 10.5, 18.0 and 42.3 ms for R1, R2, R3 and R4. Across the 16,502 calls in the original corpus it was 6.9, 5.0, 7.3 and 15.6 ms.

#### Newer development captures

| Activity | R1 | R2 | R3 | R4 |
|---|---:|---:|---:|---:|
| Stationary | 586 / — | 384 / — | 446 / — | 1642 / — |
| Small shaking | 6696 / 60, 99 | 1294 / 40, 60 | 2702 / 80, 119 | 5196 / — |
| Natural hand shivering | 708 / 40, 40 | 491 / — | 720 / — | 1614 / — |
| Gentle repeated shaking | 1809 / 139, 199 | 1022 / 99, 99 | 1936 / 99, 199 | 4119 / 99, 99 |
| Large shaking | 1584 / 40, 40 | 850 / — | 1067 / — | 2995 / — |
| X-axis rotation | 3132 / 60, 159 | 1329 / 60, 179 | 2896 / 60, 139 | 5195 / — |
| Y-axis rotation | 521 / 60, 60 | 443 / — | 647 / 60, 80 | 1399 / — |
| Z-axis rotation | 1097 / — | 599 / — | 697 / — | 2583 / — |
| Single step | 250 / 60, 60 | 177 / — | 294 / 60, 60 | 793 / 60, 60 |
| Two steps | 427 / 60, 60 | 248 / — | 390 / 80, 80 | 733 / 60, 60 |
| Slow walking | 1424 / 60, 80 | 683 / 80, 80 | 810 / 60, 80 | 2951 / 60, 179 |
| Normal walking | 907 / 80, 99 | 492 / 80, 99 | 809 / 80, 99 | 3541 / 80, 139 |
| Fast walking | 992 / 60, 99 | 570 / 60, 99 | 927 / 60, 99 | 2431 / 60, 80 |
| Backward walking | 549 / 60, 139 | 346 / — | 653 / 60, 60 | 1410 / 60, 139 |
| Sideways walking | 676 / 80, 159 | 417 / 60, 60 | 785 / 60, 159 | 1753 / 80, 179 |
| Walking while shaking | 984 / 40, 40 | 622 / 119, 119 | 1394 / 80, 119 | 1931 / 80, 139 |
| Walking while rotating | 786 / — | 553 / — | 845 / 40, 119 | 2015 / 80, 139 |

#### Original transfer captures

| Activity | R1 | R2 | R3 | R4 |
|---|---:|---:|---:|---:|
| Stationary | 429 / — | 1201 / — | 460 / — | 1702 / — |
| Small shaking | 728 / 60, 80 | 579 / 80, 80 | 927 / — | 2016 / — |
| Natural hand shivering | 711 / — | 477 / — | 577 / — | 1488 / — |
| Gentle repeated shaking | 792 / — | 532 / 40, 40 | 863 / — | 1870 / 119, 219 |
| Large shaking | 1107 / — | 190 / — | 250 / — | 734 / — |
| X-axis rotation | 2223 / 80, 219 | 1424 / 60, 199 | 3270 / 60, 119 | 5553 / 60, 99 |
| Single step | 200 / — | 117 / — | 162 / 99, 99 | 453 / 60, 60 |
| Backward walking | 429 / 80, 159 | 247 / 80, 159 | 394 / 60, 159 | 899 / 80, 99 |
| Sideways walking | 301 / 60, 80 | 260 / 60, 80 | 367 / 60, 239 | 883 / 60, 99 |

## Phone workflow and ground truth

1. Open **Developer Tools → Step Test → Algorithm Comparison**. Enable **Include experimental Revision 3** and **Include experimental Revision 4** to see all four historical revisions. Select the activity, start the countdown and record. Revision 4 appears as card **I**.
2. Enter the independent count, including an explicit **0** for no steps. Blank means unknown. For an existing recording, tap the pencil beside it in **Saved recordings**, enter the count and optional distinct comma-separated footfall times in milliseconds from the recording cue, then save. The editor checks the trial duration and count. Use externally synchronized footfalls for timing. The values persist through replay, JSONL and comparison CSV export.
3. Use the play, download and table icons for replay, JSONL export and comparison CSV. The CSV includes signed and absolute count error, peak-to-decision latency, candidate outcomes and R4 context evidence. Footfall-to-decision latency is reported only for matched annotations. A partial footfall list is suitable for checking those matches and cannot establish whole-trial precision or recall.
4. In **Developer Tools → System Test**, turn on **Preview experimental Revision 4** before recording. It processes the same acquisition stream and appears in the local CSV as revision 4 experimental settings and decisions. The current position and PDR still follow the production stream.

## Source and performance

- `lib/engine/motion/{step_detector,step_motion_session,revision3_step_classifier,revision4_step_detector}.dart` implements the experimental path and reuses the causal join and wrist-fit math.
- `lib/app/{step_trial_analysis,step_test_controller,step_comparison_export,fusion_controller}.dart`, `lib/presentation/developer/{step_test_page,sensor_fusion_page}.dart` and `lib/infrastructure/motion/{motion_trial_store,positioning_trace}.dart` implement selection, annotation, diagnostics and export.
- `test/app/{revision4_field_corpus_test,step_test_controller_test,fusion_controller_test}.dart` and `test/engine/motion/revision4_step_detector_test.dart` cover actual-export replay, annotation, preview isolation, range of synthetic step spacing and stream gaps.
- Revision 4 adds **2,848 bytes of fixed typed-array payload** per detector, plus scalar/object storage and the shared bounded sensor histories. Incremental filtering and regression sums are constant work per input. Each context refresh has a constant 3×3 solve and at most twenty scans of a 64-entry ring. Device frame timing, power, heap and CPU costs require on-handset measurement. The app updates the diagnostic UI on its existing throttled cadence.
- `dart format` succeeded. `flutter analyze` exited 0 with no issues. `flutter test` exited 0 with all **220 tests passed**, including both corpora. `flutter build apk --debug` exited 0 with 34.0 s reported for Gradle assembly. The APK is `build/app/outputs/flutter-apk/app-debug.apk`. No Android handset was connected for new physical testing.
- Verified the two Revision 4 controls and the ground-truth editor in the APK's Flutter kernel. APK SHA-256 is `12740498E50AFA20B2C1516B74302020197D961C06461BC6A05DEDCF2E460C4A`.

## Remaining validation

Freeze this experimental revision for newly collected repetitions with timestamped footfalls. Include pure rotation controls, gentle handling and shivering, isolated one and two steps, very slow and brisk gait, turns, and sustained walking with deliberate shaking. Collect different rooms, phone grips, handset rates and people. Separate trial selection from the resulting held-out evaluation. Measure matched precision/recall, false steps per minute, absolute count error, missed steps and peak-to-decision versus contact-to-decision latency. Wrist-model assumptions, large grip changes and repeated mixed accelerations remain limitations. Keep Revision 2 in production during the test.
