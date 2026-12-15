# WAY machine-learning gait recognition research

12 December 2026 · Experimental offline study

The pipeline trains **walking recognition** and **individual step-event prediction** as separate tasks. CiTIUS supplies the hand-held training and held-out trials. UCI supplies a waist-mounted activity benchmark. WAY supplies external Android recordings of stationary handling and difficult gaits. The experiments live in `research/gait/`. Production positioning continues to use Revision 2. [Reproduction commands](../research/gait/README.md)

The multi-task hybrid produced events during both mixed-motion walking trials and counted two on the two-step trial. It missed both single-step trials and produced 98 stationary false counts on its 20-trial holdout. The separate walking-pattern reproduction compares Random Forest, One-Class SVM and DTW with the actual Dart revisions and archived native events on 45 trials. [Multi-task experiment](#follow-up--multi-task-motion-and-physical-features) [Walking-pattern reproduction](#walking-pattern-package-reproduction-on-45-recordings)

## Sources and evidence

| Dataset | Recordings and sensors | Labels and evaluation role |
|---|---|---|
| UCI HAR | 30 participants, Samsung Galaxy S II on the waist, 50 Hz, six activities. Official 21-person train and nine-person test split. | 7,352 official training windows and 2,947 test windows. Publisher features and overlapping 128-sample windows. Activity classification. [UCI data and methods](https://archive.ics.uci.edu/dataset/240/human+activity+recognition+using+smartphones) |
| CiTIUS | The publisher reports 77 participants with Bq Aquaris M5 phone data. The explicitly hand-held subset contains 38 recordings. The broader archive includes hybrid and other carry positions. | Main-phone acceleration and angular velocity are inputs. GTBinary supplies walking state. GT supplies combined leg-sensor step references. The protocol used two leg-mounted phones and checked counts manually for a subset. The step reference is a leg-sensor-derived peak. [Publisher dataset](https://citius.gal/en/transfer/datasets/walking-recognition-dataset/) · [Casado et al.](https://doi.org/10.3390/s20041189) |
| Cambridge Unconstrained Smartphone Walking | 27 participants, 130 traces, three pace segments, natural hand-held, interactive, pocket and bag placements. | Additional external evaluation planned. Publisher archive downloads and the repository API returned HTTP 503. The public research mirror returned HTTP 404. The offline adapter supports the source sensor formats and walking intervals. Cambridge scores are unavailable in this run. [Repository record](https://www.repository.cam.ac.uk/items/8c12b8d3-86fd-4817-9f76-8316c96f675d) · [Brajdic and Harle](https://doi.org/10.1145/2493432.2493449) · [Published trace reader](https://github.com/chuntungli/mSIMPAD) |
| WAY physical Android | Original nine plus newer 17 unique Vivo V2307 phone exports, with 64,027 raw readings. Exact-byte deduplication runs before evaluation. | Sixteen recorded counts and ten protocol-derived counts. The exports lack synchronized contact annotations. Count and handling comparisons use the archived Android native events and Dart replays of WAY Revisions 1–4. [WAY corpus provenance](STEP_DETECTION_REVISION_4_REPORT.md#corpus-and-reproduction) |

The UCI outer ZIP SHA-256 is `c00b803081a5c797cd5e4b83700a9810b38d53d9d84e01917e090e1fdbc81031`. The CiTIUS publisher revision is `2878087e552c48ee867bb5bf78c2998929496f96`. The selective fetcher requests four CSVs per trial and retains their Git object IDs in its archive manifest. Raw data and weights are local research inputs and outputs.

## Causal processing, orientation and posture

The continuous pipeline uses a trailing 50 Hz grid and the latest causal sensor samples. Accelerometer and gyro values expire after 80 ms and Android quaternions after 100 ms. For CiTIUS, a lower-decile offset of global timestamp minus main-phone sensor time puts annotations on the sensor clock. This conversion applies to labels only. Inter-device drift, label definition and logger-batch timing can all influence the event comparison.

For WAY, the Android quaternion gives device-frame world up `u = R(q)ᵀ[0, 0, 1]`. On raw-IMU archives, a causal up-vector estimate applies the incremental gyro rotation through Rodrigues' formula, equivalent to applying the inverse incremental gyro quaternion. A slow gravity correction when the acceleration magnitude is near gravity limits tilt drift. The four channels use the raw acceleration `a`, gyro `ω` and `g = 9.80665 m/s²`.

```text
s0 = ‖a‖ − g
s1 = a · u − g
s2 = √max(0, ‖a‖² − (a · u)²)
s3 = ‖ω‖
inclination = acos(|u_z|)
signed side tilt = asin(u_x)
```

Inclination describes the screen plane relative to horizontal. Signed tilt describes the elevation of the screen-right axis. The default 0–90° incline and ±35° tilt are configurable analysis strata, with angles derived from the estimated gravity frame. They never gate model inputs. The features remove yaw and avoid fixed axis templates for a particular hand. Exact orientation and left/right hand generalization remain unverified because the archives lack synchronized reference angles and hand labels. [Android sensor coordinate frames](https://developer.android.com/develop/sensors-and-location/sensors/sensors_motion)

The activity task uses trailing 128-sample windows and a 32-sample hop. Events use a trailing 48-sample window and a two-sample hop. A cold-start event score can run after eight observed samples via left padding with the first sample. Missing input restarts window history. Activity labels, manual counts, position, phone placement and future samples are absent from runtime inputs. The event head runs without requiring sustained walking.

## Model and evaluation protocol

- **UCI benchmark.** The 561-feature Random Forest uses 180 trees on the publisher features. The compact forest uses 96 trees with maximum depth 12 and 39 features, 13 per channel over total-acceleration norm, published body-acceleration norm and gyro norm. Included features measure waveform scale, variability, cadence-band energy, lag similarity and recent changes. The compact CNN uses the same three waveform channels. It withholds four official training participants for checkpoint validation. These are activity-window results using the publisher's preprocessing.
- **CiTIUS learning.** The forest uses 13 features per channel. The light CNN applies three causal width-five convolutions with 16, 24 and 24 output channels. The TCN variant dilates them at 1, 2 and 4 and keeps the same parameter count. The change tests a 29-sample receptive field against 13 samples for the plain CNN. Model normalization is fitted on training data. The gyro-feature ablation drops the explicit gyro norm and retains the gravity projection. [Causal dilated sequence models](https://arxiv.org/abs/1803.01271)
- **Splits.** The seed is 20261211. Participants are separated before windows are generated, and all their files and placements stay together. The split considers explicitly hand-held participation so each fold includes that cohort. Training events use post-reference score targets within 100 ms and at most four negatives per positive. Thresholds are selected using validation participants. Fixed models and scores are then applied to test participants and WAY. Correlated windows in a trial do not increase the number of independent participants.
- **Event scoring.** The event head runs independently of the activity classifier. A learned-score crossing emits at the current timestamp with hysteresis and a fixed 260 ms duplicate guard. Each event matches at most one reference within ±200 ms. Unmatched events and references contribute false positives and false negatives. Timing starts at the leg-sensor reference peak and ends at the offline score decision. Android dispatch is outside that duration. Negative values can reflect an early decision, reference definition or cross-device alignment. Count error is absolute per recording before aggregation.
- **WAY baselines.** Revisions 1–4 replay the original IMU streams. Android TYPE_STEP_DETECTOR comes from complete live archived native streams where available. Public IMU-only recordings do not recreate these events. [Dart replay](../test/app/revision4_field_corpus_test.dart) · [Android native step events](https://developer.android.com/develop/sensors-and-location/sensors/sensors_motion#sensors-motion-stepdetector)

## UCI activity benchmark

| Model | Training windows | Test accuracy | Macro F1 | Walking recall |
|---|---:|---:|---:|---:|
| Random Forest, 561 publisher features | 7,352 | 92.64% | .924 | 97.18% |
| Compact Random Forest, 39 local features | 7,352 | 82.63% | .826 | 97.78% |
| Lightweight causal CNN | 5,912 | 79.33% | .798 | 99.80% |

The supplied prior experiment reported 92.57% and 83.51% accuracy and 96.98% and 96.37% normal-walking recall. This run uses a documented local feature implementation and model seed. UCI has activity-window labels and supplies no individual step precision or recall metric.

## CiTIUS hand-held benchmark

All 38 explicitly hand-held recordings were used. The participant-disjoint split comprised 29 train recordings from three people, seven validation recordings from two people, and two test recordings from two people. The test set holds 511 labeled activity windows and 455 leg-derived peaks. The 29 training recordings are concentrated in one contributor, which limits how much this benchmark says about new users.

| Model | Walking precision | Walking recall | Walking F1 | Macro F1 | Step-event precision | Step-event recall | Step-event F1 | Step count MAE |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Compact Random Forest | .957 | .932 | .944 | .895 | .833 | .624 | .714 | 57.0 |
| Lightweight causal CNN | .925 | .913 | .919 | .845 | .893 | .719 | .797 | 44.5 |
| Dilated causal CNN | .952 | .932 | .941 | .889 | .889 | .829 | .858 | 16.5 |

Matched score decisions had median/p95 offsets of **−37/131 ms**, **−3/133 ms**, and **−7/154 ms** relative to leg-derived peaks for the forest, CNN and dilated CNN. At the same threshold-selection protocol, removing the gyro-norm input changed event F1 to .741, .798 and .824. The hand-held forest's activity macro F1 increased to .906 without the gyro-norm channel. On WAY, the same ablation increased stationary false counts from 35 to 113 for the forest, 77 to 101 for the CNN, and 83 to 121 for the dilated CNN. An improvement on public training-domain participants can coexist with worse rejection of WAY's stationary handling.

## Expanded CiTIUS comparison

The expanded cohort used all **142 available recordings from 77 participants**. It held 93 recordings from 45 participants for training, 27 from 16 for validation and 22 from 16 for test. The held-out side has 3,170 labeled activity windows and 2,716 leg-derived peaks. The explicitly hand-held test subgroup uses the same two participants as the primary run. This is an expanded training and multi-placement test, with overlapping test people between the two CiTIUS experiments.

| Model | Walking precision / recall / F1 | Activity macro F1 | Event precision / recall / F1 | Step count MAE | Event F1 in hand-held subgroup |
|---|---|---:|---|---:|---:|
| Compact forest | .952 / .888 / .919 | .796 | .836 / .634 / .721 | 41.64 | .808 |
| Causal CNN | .943 / .888 / .915 | .782 | .847 / .741 / .790 | 29.23 | .790 |
| Dilated CNN | .947 / .896 / .921 | .795 | .826 / .803 / .814 | 20.82 | .854 |

The dilated model's matched median/p95 was **−16/155 ms** relative to leg-derived reference peaks. Its step matches were 2,180 true positives, 459 false positives and 536 misses under the 200 ms tolerance. Its activity macro F1 was .831 over 2,555 in-range tilt windows and .624 over 615 out-of-range windows. The in-range incline bins at 0–30°, 30–60° and 60–90° measured .901, .749 and .724. Carry placement and participant mix also vary between bins, so this comparison cannot isolate a posture effect. Neither corpus isolates a general left-hand/right-hand effect.

The hand-held ZIP used in this run has SHA-256 `fbcdb256c9a79e1a96785d10d6e2d1963c6ad0ef7b33092a498f63e256e22b45`. The expanded ZIP has SHA-256 `5b592506247e96cfff3a631a363924a0e60029b82b4fc3ed12747d6ef2df8dd9`. Verify a fresh fetch against the pinned publisher commit and per-file Git object IDs because ZIP container metadata can vary.

## External WAY replay

The results below use all 26 trials and 84 expected walking steps across the two collections. Summed absolute errors include zero-step activities. All native references were reported as streaming without recorded drops or disconnects. For this handset and capture protocol, the time-bounded native event archive contained **no in-trial walking detections**. The same archive contained 60 stationary events, so the result is a finding about these captures rather than a device-independent characterization.

| Detector or trained model | Stationary false counts | Walking counts | Sum of absolute trial errors |
|---|---:|---:|---:|
| WAY Revision 1 | 143 | 42 | 187 |
| WAY Revision 2 | 108 | 20 | 172 |
| WAY Revision 3 | 32 | 54 | 66 |
| WAY Revision 4 | 6 | 90 | 22 |
| Android TYPE_STEP_DETECTOR | 60 | 0 | 144 |
| Compact forest, CiTIUS hand-held training | 35 | 43 | 76 |
| Causal CNN, CiTIUS hand-held training | 77 | 34 | 127 |
| Dilated CNN, CiTIUS hand-held training | 83 | 48 | 123 |
| Compact forest, expanded CiTIUS training | 54 | 50 | 88 |
| Causal CNN, expanded CiTIUS training | 87 | 43 | 128 |
| Dilated CNN, expanded CiTIUS training | 122 | 62 | 150 |

The three hand-held-trained models missed both isolated single-step counts on WAY. The forest emitted one event in the newer two-step trial, and the two CNNs emitted zero there. Revision 4 counted both single-step trials and the two-step trial as expected. The WAY recordings were previously used to develop and compare Revision 4. Their count results expose a transfer gap for the current models and cannot establish independent field accuracy for the threshold revisions.

### Newer WAY moving trials

The learned-model columns below use expanded CiTIUS training. The single- and two-step targets are protocol-derived. The other seven targets were entered manually.

| Activity | Expected | WAY R4 | Forest | CNN | Dilated CNN |
|---|---:|---:|---:|---:|---:|
| Single step | 1 | 1 | 1 | 0 | 0 |
| Two steps | 2 | 2 | 0 | 2 | 1 |
| Slow walking | 10 | 11 | 5 | 6 | 6 |
| Normal walking | 10 | 9 | 9 | 8 | 9 |
| Fast walking | 10 | 11 | 8 | 8 | 8 |
| Backward walking | 10 | 12 | 10 | 8 | 12 |
| Sideways walking | 10 | 11 | 8 | 6 | 7 |
| Walking while shaking | 10 | 6 | 1 | 1 | 8 |
| Walking while rotating | 10 | 10 | 1 | 0 | 4 |

The expanded dilated model counted eight in the shaking walk and only four in the rotating walk. Its 122 stationary events across 3.58 minutes correspond to about **34.1 false steps/minute**. The native reference and R4 returned about **16.8** and **1.7** in the same recordings. A count match alone cannot show which footfalls were counted.

## Computational measurements

The host profile repeatedly scores one warm window at a time. Forest timing includes feature extraction. CNN timing includes the model transform and normalization. These measurements exclude Android acquisition, scheduling, UI and serialization.

| Hand-held event model | Weight file | Parameter/tree payload | Input window | Host median / p95 |
|---|---:|---:|---:|---:|
| Compact forest | 6,898,803 B | 6,869,600 B | 768 B | 1.925 / 2.341 ms |
| Causal CNN | 25,445 B | 21,160 B | 768 B | .375 / .518 ms |
| Dilated CNN | 25,445 B | 21,160 B | 768 B | .510 / .643 ms |

The profiler also records the warmed host process RSS and the change sampled during inference. The same process holds data and model-training allocations, so its RSS is not an estimate of Android runtime memory. The input and model payloads provide a useful lower bound. The 128-sample activity head uses a 2,048 B four-channel input. Verify on-device scratch memory, inference cost, battery and startup in an eventual shadow build.

The run used Python 3.13.5, NumPy 2.2.6, scikit-learn 1.7.2 and PyTorch 2.7.1 CPU. The expanded event TCN retained a 25,445 B artifact and measured .769/1.175 ms host median/p95. The expanded forest artifact was 14,539,999 B. Eight research unit tests passed, including timestamp causality, split isolation, exact-byte deduplication and reference parsing. On the unchanged Flutter project, analysis found no issues, all 220 tests passed with both WAY corpora enabled, and the debug APK built successfully.

## Follow-up — hard negatives and handling-aware event scores

The frozen hand-held TCN reproduced **.858 event F1** and **83 stationary false counts** over the full archive before retraining. The frozen expanded-training model reproduced **122 stationary false counts**. This follow-up uses a common isolated holdout for the adaptation comparison. Results below are independent of training recordings. The same WAY phone is represented in both sets, so these results cannot establish cross-phone generalization.

### Input and confidence audit

Rates below are medians of per-recording measurements on 38 explicitly handheld CiTIUS records and all 26 WAY records. The respective motion streams stayed in m/s² and rad/s. The predictor, grid, normalization in the checkpoint, and lag conventions reproduced the prior results before model changes.

| Quantity | CiTIUS handheld | WAY |
|---|---:|---:|
| Raw accelerometer rate | 199.93 Hz | 50.28 Hz |
| Raw gyro rate | 200.00 Hz | 50.28 Hz |
| Typical accelerometer p95 timestamp gap | 5.85 ms | 19.89 ms |
| Typical p95 age of last accelerometer sample on the model grid | 4.90 ms | 18.66 ms |
| Typical p95 age of last gyro sample on the model grid | 3.12 ms | 18.66 ms |
| Median raw acceleration norm | 9.88 m/s² | 9.64 m/s² |
| Median gyro norm | .998 rad/s | .736 rad/s |

Both streams use trailing 48-sample, 50 Hz event windows with a 40 ms stride, latest-sample hold and no dedicated antialias filter. Resampling creates different observation ages within those otherwise identical windows. The CiTIUS wall-to-sensor bridge had a typical p95 residual of 17.40 ms after its lower-decile alignment. WAY's same-clock accelerometer delivery had a typical p95 delay of 41.84 ms. These measure different parts of acquisition. CiTIUS peak labels also come from another device, so neither statistic supplies contact-to-decision latency.

The frozen checkpoint applies the same channel centres `[1.023, −0.134, 3.467, 1.421]` and scales `[2.585, 2.573, 3.430, 1.201]` in both sources. CiTIUS provides mixed placements on the M5 and leg-peak references with walking intervals. The WAY captures use the V2307 held by the tester and have trial counts with no time-aligned positive labels. Replaying the same WAY motion using the CiTIUS-style gyro/gravity tilt estimator changed stationary false counts **83 → 84** and total absolute count error **123 → 126**. The orientation source difference alone does not explain the domain gap. Sideways tilt estimates and gyro vectors still help characterize the motion.

| Frozen TCN score group | Median vertical RMS | Median horizontal RMS | Median gyro RMS | Score median / p95 | Windows at or above .45 |
|---|---:|---:|---:|---:|---:|
| CiTIUS held-out walking intervals | 2.28 | 1.96 | 1.00 | .167 / .784 | 25.92% |
| CiTIUS held-out event-target windows | 2.27 | 1.93 | 1.00 | .372 / .802 | 41.87% |
| CiTIUS held-out nonwalking intervals | .04 | .04 | .003 | .002 / .301 | 2.43% |
| WAY walking trials, including onset and rest | 1.05 | 1.25 | .49 | .047 / .450 | 5.05% |
| WAY slow-walking trial | .94 | 1.15 | .39 | .086 / .354 | 2.35% |
| WAY zero-step activities | 1.79 | 1.83 | 3.04 | .035 / .337 | 2.63% |
| WAY small-shaking trials | 2.01 | 1.67 | 2.35 | .100 / .555 | 7.41% |

RMS columns use m/s² for acceleration and rad/s for gyro. The public nonwalking windows concentrate near quiet motion. WAY shaking and rotations produce acceleration pulses at or above many WAY walking trials. WAY walking rows include preparation/rest and cannot identify footfall-level confidence distributions. These measurements justify hard handling negatives and a learned motion-shape score. They do not isolate a single causal hardware difference.

### Verified negatives and five-model comparison

Use only the six original recordings with a manually entered zero for training. They cover stationary activity, small shaking, natural shivering, gentle repeated shaking, large shaking and X-axis rotation. The operator supplied their zero counts. Select 1,323 causal windows across those six files, half high-scoring and half seeded random per file, up to 240 per file. The three original walking and all 17 newer recordings remain whole and held out. The newer eight stationary controls use protocol-zero labels. Hash raw motion separately from headers and annotations and reject an amended re-export before splitting. No WAY positive samples or detector-derived step labels enter training. There are still **no synchronized positive WAY footfall labels**.

All additions train with the same 29 public handheld recordings and the same verified negatives. Seven separate public handheld records select the score threshold. The eight-epoch fine-tune keeps the four-channel scaling fixed. The two context variants estimate nonwalking from public activity intervals and verified new negatives, using a small random forest or logistic model over the same 52 trailing features. Both can reduce the event score without requiring an established walking sequence. The fifth model learns a score from the frozen TCN output and seven R4-inspired cues: angular RMS, dominant-axis share, angular acceleration RMS, lobe balance, vertical energy share, crest factor, and amplitude. These are recomputed causally from signal history. The model receives no Revision 4 count, candidate label, or hand-tuned veto.

| Model | Cutoff | Handheld public precision / recall / F1 | Expanded public precision / recall / F1 | WAY false counts / min | WAY walking count / 84 | WAY sum absolute count error | Model file size | Host median |
|---|---:|---|---|---:|---:|---:|---:|---:|
| Frozen handheld TCN | .45 | .889 / .829 / .858 | .829 / .694 / .756 | 29 / 13.68 | 48 | 69 | 25.5 kB | .49 ms |
| TCN fine-tuned with hard negatives | .50 | .877 / .765 / .817 | .847 / .602 / .704 | 3 / 1.42 | 34 | 53 | 25.7 kB | .48 ms |
| Frozen TCN plus RF context | .35 | .880 / .804 / .840 | .844 / .642 / .729 | 0 / 0 | 31 | 53 | 142.5 kB | 1.62 ms |
| Frozen TCN plus logistic handling head | .40 | .899 / .785 / .838 | .890 / .570 / .695 | 0 / 0 | 23 | 61 | 28.5 kB | 1.16 ms |
| Frozen TCN plus learned R4-feature score | .65 | .867 / .802 / .833 | .814 / .666 / .733 | 6 / 2.83 | 58 | 42 | 26.9 kB | .85 ms |

The new comparison groups are two CiTIUS handheld test participants, 16 participants across placements, and 20 WAY recordings. The 2.12 stationary minutes across eight records are the same for all rows. The across-placement column evaluates the **handheld-trained** weights or their adaptations on the shared expanded test fold. The earlier .814 used expanded training. The matched handheld decision p95 values were approximately 154, 154, 158, 147 and 155 ms against leg-sensor references. Host cost excludes native acquisition and is not Android profiling.

| Newer WAY trial | Expected | Frozen | Hard negatives | RF context | Logistic handling | Learned R4 cues | Existing R4 |
|---|---:|---:|---:|---:|---:|---:|---:|
| Single step | 1 | 0 | 0 | 0 | 0 | 1 | 1 |
| Two steps | 2 | 0 | 0 | 0 | 0 | 1 | 2 |
| Slow walking | 10 | 4 | 2 | 1 | 1 | 7 | 11 |
| Sideways walking | 10 | 9 | 8 | 5 | 5 | 9 | 11 |
| Walking while shaking | 10 | 2 | 0 | 1 | 0 | 0 | 6 |
| Walking while rotating | 10 | 1 | 0 | 0 | 0 | 0 | 10 |

The three false counts of fine-tuning and six of learned feature fusion were all large shaking. Both separate context heads removed every held-out stationary event, while their walking counts fell. The learned R4 cues improved slow walking and preserved the frozen model's newer sideways count. Every adaptation lost the single count the frozen model produced in the rotating-walk trial. None passed the requested mixed-motion test. Existing R4 gave one stationary false count and an absolute count error of 17 on the same 20-recording comparison. These counts do not establish event recall on WAY.

### Posture exclusion

The paired experiment first decodes with the same ungated model and then discards a decision if its causal orientation estimate lies outside 0°–90° incline and ±35° sideways tilt or is unavailable. This avoids rearming the decoder when the phone crosses a pose boundary. Either hand is allowed. Signed sideways tilt is a gravity-relative screen axis and the current archives do not provide a hand identity or reference angles.

| Source | Walking samples | Outside pose | Unknown pose | Reference peaks outside |
|---|---:|---:|---:|---:|
| CiTIUS handheld binary walking labels | 12,320 | 131 (1.06%) | 0 | 7 / 455 |
| CiTIUS expanded binary walking labels | 85,087 | 17,405 (20.46%) | 0 | 539 / 2,716 |
| WAY entire moving trials, including preparation and rest | 5,161 | 97 (1.88%) | 6 | Unavailable |

| Model | Handheld event F1, ungated → gated | Expanded event F1, ungated → gated | WAY false counts, ungated → gated |
|---|---:|---:|---:|
| Frozen TCN | .858 → .856 | .756 → .652 | 29 → 28 |
| Hard negatives | .817 → .814 | .704 → .603 | 3 → 3 |
| RF context | .840 → .838 | .729 → .622 | 0 → 0 |
| Logistic handling | .838 → .837 | .695 → .586 | 0 → 0 |
| Learned R4 cues | .833 → .830 | .733 → .629 | 6 → 6 |

The larger recall loss on the expanded evaluation includes non-hand placements. Use posture to stratify diagnostics and collection in the next study.

### Cold starts and isolated steps

For the public cold-start probe, fully reset the event state on 24 held-out excerpts, each with one leg reference and no other reference within the excerpt. Each has up to 300 ms of lead-in and 240 ms of tail. The excerpts come from walking recordings, so they test causal short context and cannot substitute for independently annotated isolated WAY movements.

The frozen 48-sample event input with an eight-sample start matched 11/24 references. A 29-sample or 64-sample input at the same trained weights matched 12/24 each. Rest-value padding matched 11/24. Requiring all 48 samples gave 0/24 because no excerpt lasted that long. Removing the 260 ms duplicate guard left 11/24 and changed none of the three isolated WAY outcomes. The prior plain CNN with a 13-sample receptive field and the same 48-sample input matched 15/24 at its public validation threshold of .50, with full handheld F1 .797 versus .858 for the 29-sample TCN. Whole-trial improvement and cold-start performance differ.

The frozen model's two WAY single-step peak scores were .308 and .379 and the two-step score peaked at .428, all below .45. The duplicate guard suppressed zero crossings on those three recordings. The unselected .35 threshold matched 19/24 public excerpts, emitted once on the newer single-step and two-step trials, and increased stationary false counts **29 → 45**. The .55 threshold yielded nine excerpt matches and 12 stationary false counts. The hybrid can emit a single event without a gait-history gate, as seen on one WAY isolated trial at its fixed threshold. Timing and genuine one-step recall on WAY require independent contact annotations.

The official Cambridge archive and two official repository alternatives again returned HTTP 503 on retry. The adapter remains available and Cambridge results remain unmeasured.

The follow-up passed all 11 Python tests, including duplicate re-export protection and repeated preprocessing parity checks. Flutter analysis found no issues, all 220 Flutter tests passed with both WAY corpora configured, and the debug APK built successfully. The new audit and transfer CLIs live under `research/gait/`. [Reproduction commands and artifact locations](../research/gait/README.md#hard-negative-transfer-follow-up)

## Follow-up — multi-task motion and physical features

### Architecture and split

The **causal dilated 1D CNN with learned wrist-motion residuals and independent step, walking and handling heads** starts from the archived four-channel handheld TCN. Each score uses a trailing 48-sample window at 50 Hz, with a 40 ms scoring hop, eight-sample startup and padding from the first available sample. The dilated convolution has a 29-sample receptive field per position. Readout pools the full trailing window and its last ten positions. The event head learns a correction to the original event logit. It can use both context scores without a walking-state or rotation veto. The event decoder rearms below 80% of the threshold and suppresses duplicate detections within 260 ms. [Signal and feature implementation](../research/gait/hybrid_motion.py) [Model and training implementation](../research/gait/multitask_model.py)

The Android quaternion transforms world up into device axes. Gravity-compensated acceleration is `b = a − gu`, with vertical acceleration `b · u` and horizontal magnitude `‖b − (b · u)u‖`. The physics branch uses a subset of Revision 4-inspired statistics including acceleration energy, lobe balance and gyro-axis dominance. It adds a local wrist-motion estimate `b_wrist = α × r + ω × (ω × r)`, where `α` is the backward gyro difference and `r` is a regularized lever fitted to the earlier three quarters of the window and bounded to 0.25 m. Tail residuals are evaluated on the last quarter. The resulting residual energies, 3–10 Hz spectral shares and vertical/gyro correlation are inputs to the learned correction. Motion remains heading-independent. Residual acceleration can also include unmodelled hand translation, changing grip, orientation error or sensor delay.

The full run used 14,639 training windows from CiTIUS, 1,614 windows from six original manually confirmed zero-step WAY trials, and 1,700 auxiliary UCI windows from the official training participants. UCI supervises binary locomotion including stairs. It supplies no positive step labels. A further 7,000 training-only windows align a labelled CiTIUS trajectory to a measured WAY handling window's gravity direction and add the two acceleration trajectories. These mixtures preserve the public reference times and can carry both walking and handling targets. Their wrist gyro comes from the negative donor. This superposition is an approximation to physical concurrent motion. The loss uses weights 1.00, 0.35 and 0.30 for event, walking and handling supervision, masking unknown labels. Gyro dropout is applied with probability 0.12 in training, with explicit gyro availability at inference.

Training used complete trials from three CiTIUS participants. Two separate validation participants selected checkpoints and confidence thresholds, using leg-reference event F1 over nine epochs. Handheld test contains two trials from two other people. Expanded test contains 22 trials from 16 people and includes the handheld test; it also excludes all fit and validation participants. UCI uses 21 training and nine official test participants. All 20 WAY evaluation recordings stayed out of this fit and threshold selection. The six WAY training and 20 WAY test recordings come from the same phone, and the test archives were available in earlier studies. The WAY comparison measures transfer to held-out trials from this archive. A newly collected, blinded participant and handset test remains necessary.

### Matched WAY comparison

The 20-trial holdout comprises eight stationary/handling recordings with 2.12 minutes of negative exposure and 12 moving recordings with 84 expected steps. Ten counts are manual and ten come from the agreed protocol. Coverage is the number of moving trials where the detector emitted at least once. Count error is the sum of per-trial absolute errors. Android entries are archived live `TYPE_STEP_DETECTOR` events from recordings with a streaming detector and no reported disconnect or dropped native events. The native output had zero in-window events in all 12 moving trials on this archive. That finding is specific to these captures and the particular phone. Revision 2 and Revision 4 each replayed all 20 recordings.

| Model | Stationary false steps | False events/min | Moving counts / 84 | Coverage / 12 | Absolute count error |
|---|---:|---:|---:|---:|---:|
| Android native | 31 | 14.62 | 0 | 0 | 115 |
| Revision 2 | 41 | 19.34 | 20 | 7 | 105 |
| Revision 4 | 1 | 0.47 | 90 | 12 | 17 |
| Existing dilated CNN | 29 | 13.68 | 48 | 9 | 69 |
| CNN with learned Revision 4 features | 6 | 2.83 | 58 | 10 | 42 |
| Multi-task hybrid with mixtures | 98 | 46.23 | 75 | 10 | 113 |

| Activity | Expected | Native | R2 | R4 | CNN | Learned R4 | Multi-task |
|---|---:|---:|---:|---:|---:|---:|---:|
| Backward walking, original | 5 | 0 | 3 | 9 | 7 | 9 | 5 |
| Sideways walking, original | 5 | 0 | 2 | 7 | 4 | 6 | 3 |
| Single step, original | 1 | 0 | 0 | 1 | 0 | 1 | 0 |
| Gentle repeated shaking | 0 | 1 | 1 | 1 | 0 | 0 | 8 |
| Large shaking | 0 | 0 | 0 | 0 | 7 | 6 | 15 |
| Slow walking | 10 | 0 | 1 | 11 | 4 | 7 | 9 |
| Normal walking | 10 | 0 | 3 | 9 | 4 | 8 | 11 |
| Fast walking | 10 | 0 | 9 | 11 | 9 | 8 | 11 |
| Walking while shaking | 10 | 0 | 1 | 6 | 2 | 0 | 6 |
| Walking while rotating | 10 | 0 | 0 | 10 | 1 | 0 | 11 |
| Backward walking, newer | 10 | 0 | 0 | 12 | 8 | 8 | 7 |
| Sideways walking, newer | 10 | 0 | 1 | 11 | 9 | 9 | 10 |
| Natural hand shivering | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| Single step, newer | 1 | 0 | 0 | 1 | 0 | 1 | 0 |
| Small shaking | 0 | 1 | 3 | 0 | 1 | 0 | 9 |
| Stationary | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| Two steps | 2 | 0 | 0 | 2 | 0 | 1 | 2 |
| X-axis rotation | 0 | 29 | 37 | 0 | 12 | 0 | 43 |
| Y-axis rotation | 0 | 0 | 0 | 0 | 1 | 0 | 8 |
| Z-axis rotation | 0 | 0 | 0 | 0 | 8 | 0 | 15 |

Protocol-inferred counts in the table are gentle repeated shaking, large shaking, natural hand shivering, the newer single step, small shaking, stationary, the two-step trial and all three axis rotations. The automated output records the count source for each file.

### Failure analysis and ablations

The earlier learned R4 correction capped the event score at .596 on shaking gait and .599 on rotating gait, below its .65 threshold. The original CNN emitted two and one, respectively. Suppression occurred at the learned score stage. The new hybrid reached .806 and .873, moving both above .55. It also reached .858 during isolated X-axis wrist rotation and .709 during gentle repeated shaking. At the X-rotation event-score maximum, its walk and handling scores were .891 and 1.000. During genuine rotating gait, they were .989 and 1.000. The handling head recognizes both motion patterns as handling. Its current shared representation and event correction still confuse wrist-only motion with a footfall. These scores are model outputs and their calibration on the WAY phone remains unverified.

On the two isolated single-step recordings, the new hybrid peaked at .403 and .479 with no threshold crossings or duplicate suppressions. Walking scores at those peaks were .725 and .813. High walking evidence alone was insufficient to preserve the event score. The model emitted twice in the two-step trial from two above-threshold windows and zero suppressions. The prior causal-window experiments above show a separate training and boundary problem. No WAY positive contact timestamps exist to distinguish a true event at onset from a coincident crossing or to score footfall recall from these counts.

| Checkpoint | CiTIUS-selected threshold | WAY false / moving at .55 | WAY false / moving at .65 | CiTIUS hand / expanded event F1 | Oxford event F1 |
|---|---:|---:|---:|---:|---:|
| Multi-task with mixtures | .55 | 98 / 75 | 60 / 44 | .851 / .772 | .832 |
| Step loss only with mixtures | .55 | 101 / 73 | 51 / 43 | .848 / .777 | .866 |
| Multi-task without mixtures | .65 | 3 / 41 | 2 / 24 | .823 / .715 | .826 |

At the common .55 cutoff, mixtures raised stationary false counts from 3 to 98 and moving counts from 41 to 75. At .65 the effect remained. Isolating the event loss made little improvement on WAY, which implicates the current training mixture and domain transfer more than the auxiliary losses alone. Without mixtures, the selected checkpoint emitted zero on slow walking, both mixed-motion walks and both single-step trials. Raising the threshold of the mixed checkpoint sacrificed 31 moving counts while leaving 60 stationary false counts. The predeclared cutoffs serve as diagnostics. No WAY threshold was selected from these results.

### Reference events and posture

CiTIUS uses a combined leg-sensor peak as the event reference. Oxford uses increments of the cumulative independent shoe pressure-sensor reading in the sixth CSV column. The Oxford timestamps come from the shared phone logger timeline, where receiver delay may shift the increment relative to foot contact. Both Oxford trials were kept out of training and calibration. They supply 666 reference events from two users carrying a Samsung S6 in hand, and no stationary-only trials. The frozen CNN and previous learned R4 model were evaluated on matched IMU recordings with their expected gyro input. The Oxford test is a separate accelerometer-only check for the three newly trained variants. [Oxford validation files and license](https://github.com/Oxford-step-counter/DataSet/tree/master/validation) [Salvi et al., reference sensor and study methods](https://ora.ox.ac.uk/objects/uuid%3Ab1b3cf44-8fa6-4866-9408-bb65129340a8/files/m6744fe6db3bc67813ba5f21b223555bc)

| Model | CiTIUS hand precision / recall / F1 | Hand timing median / p95, ms | CiTIUS expanded precision / recall / F1 | Expanded timing median / p95, ms |
|---|---:|---:|---:|---:|
| Existing dilated CNN | .889 / .829 / .858 | −7 / 154 | .829 / .694 / .756 | −18 / 154 |
| CNN with learned Revision 4 features | .867 / .802 / .833 | −4 / 155 | .814 / .666 / .733 | −26 / 143 |
| Multi-task hybrid | .876 / .826 / .851 | −15 / 140 | .819 / .729 / .772 | −33 / 146 |

Oxford multi-task precision was .833 and recall .832 at ±200 ms. The two recordings had 326 and 339 model counts against 326 and 340 reference events. Only 554 matched within tolerance despite the combined count error of one. Median scored timestamp minus reference was −130 ms, with p95 −58 ms. Signed timing on the public archives indicates where the causal output crossed relative to the dataset's reference. Reference definition and transfer delay affect it. These numbers do not measure Android delivery or latency relative to a synchronized heel strike. WAY stores trial counts without that reference, and Android native and Dart revisions were compared on WAY only.

The binary walking head achieved precision/recall/F1 of .949/.971/.960 on the CiTIUS handheld set and .929/.924/.926 in the expanded set. The official held-out UCI binary locomotion test obtained .998/.999/.998. That binary waist-mounted benchmark differs from the previous six-class UCI study. The archived trial labels do not time the boundaries of real phone handling, so independent handling precision and recall remain unavailable.

The earlier hard posture check would exclude 20.5% of labelled CiTIUS handheld walking samples. This experiment instead scaled the learned physics embedding by `1 − 0.25 × clamp(distance_outside_limits / 25°, 0, 1)` using inclination 0–90° and signed roll ±35°. It excluded zero windows. The WAY outcomes and handheld F1 stayed the same, while expanded F1 changed from .7716 to .7728. Neither exact pose nor hand symmetry has independent annotations in this dataset. Keep the experimental defaults as analysis strata.

Two additional public sources were checked. The FDA pressure-walkway resource pairs smartphone data with synchronized gait measurements and documents lower-back and thigh placement. It is a potential timing control with a body-worn domain. The Dryad free-living smartphone placement collection includes handheld trials and count/distance references. Published material reviewed here did not provide synchronized individual footfall times for those trials. Cambridge remains unevaluated. [FDA wearable gait resource](https://www.fda.gov/medical-devices/regulatory-science-tools-catalog/open-access-wearables-dataset-evaluate-factors-impacting-accuracy-smartphone-gait-metrics) [Caramaschi et al., Dryad placement dataset](https://datadryad.org/dataset/doi%3A10.5061/dryad.n2z34tn5q)

### Cost, verification and reproduction

| Model | Serialized bytes | Tensor bytes | Host median / p95 per inference window |
|---|---:|---:|---:|
| Existing dilated CNN | 25,509 | 21,160 | 0.45 / 0.62 ms |
| CNN with learned Revision 4 features | 26,905 | 21,360 | 0.93 / 1.08 ms |
| Multi-task hybrid | 34,369 | 26,532 | 1.14 / 1.84 ms |
| Hybrid weight-only int8 | 17,073 | 26,532 after restore | Uses restored FP32 weights |

These warmed host measurements include each model's feature computation. The hybrid's one-window input and gyro availability payload occupy 1,729 bytes. The fixed ring reproduced 4,900 batch windows exactly and used 5,184 bytes including startup scratch. The memory figures exclude internal compute workspaces. The hybrid profiling process included Python, Torch and cached training/evaluation arrays. Its warmed RSS was about 809 MB with a sampled increase of 8 KB over the profiling loop. Measuring Android model memory requires a handset inference build.

The Dart replay logged 34,807 processing calls per revision on the same 20 WAY trials. Revision 2 averaged 0.56 µs/call and Revision 4 averaged 2.41 µs/call on the host. Median of per-trial accepted peak-to-decision medians was 69.6 ms and 59.7 ms, respectively. A Dart input call and a 40 ms Python scoring hop cover different work. Android native compute time and memory are inside the hardware/platform stack, and these recordings supply no resource measurements.

Weight-only int8 cut the file size by roughly half and changed the maximum WAY score by .019. It preserved 75 moving counts and changed stationary false counts from 98 to 96. CiTIUS handheld event F1 stayed the same. Oxford F1 changed from .832 to .838. This is storage quantization with FP32 execution. Platform inference, delegated quantized kernels, energy and Flutter frame-time impact remain unmeasured. Carry the bounded ring into any future prototype. Profile reusable feature buffers and cached causal convolutions before bringing a model to a release/profile Android benchmark.

The research additions are `hybrid_motion.py`, `multitask_model.py` and `run_multitask.py`, with optional inertial inputs in `datasets.py` and `signals.py` and four focused additions in `test_pipeline.py`. All 15 Python tests and all 220 Flutter tests passed. Flutter analysis found no issues and the debug APK built. Research artifacts include per-trial scores, splits, count sources, dataset/checkpoint hashes, thresholds and timings. [Reproduction and artifact paths](../research/gait/README.md#multi-task-hybrid-and-external-shoe-references)

## Walking-pattern package reproduction on 45 recordings

The supplied package contains the 107-feature Random Forest, an RBF One-Class SVM, band-constrained DTW with three nearest positive templates, two count baselines, and an exploratory spacing run. The attached motion plot describes zero-phase-filtered acceleration. Its peaks have no independent footfall labels. The package retains all four model inputs on a 50 Hz common time grid, projects Android linear acceleration with the rotation quaternion, and proposes peaks on positive and negative vertical acceleration and linear-acceleration magnitude. Its prominence selection enforces a 280 ms spacing before model scoring. The filter and symmetric ±0.30/±0.80 s feature windows use future samples. The forest trains on top-prominence candidates selected using the true trial count. The SVM and DTW learn from those same weak proposals. Actual counts never enter the feature vectors at scoring time.

### Data and reproduction

- The collector ZIP contained 19 unique trials and 117,890 sensor events across 335.10 s. There were 83 manually counted steps in ten moving trials and nine zero-step controls covering 230.53 s. One participant held one Vivo V2307 on Android 15 in their right hand. The 50 Hz accelerometer request yielded 50.272–50.275 Hz. The 26 unique older exports contained 64,027 motion samples and 84 expected steps. Sixteen older trials explicitly record a count and ten use the agreed protocol count. The combined fit uses explicitly recorded counts.
- Reran the supplied audit, new-only, combined and spacing scripts using the pinned numerical dependencies under Python 3.13.5. All seven supplied audit, summary and per-trial CSVs matched, using a numerical tolerance for floating-point CSV fields. The regenerated Random Forest export and supplied JSON gave identical probabilities on all 1,458 candidate vectors. The package verifier also compared the regenerated JSON with the locally fitted scikit-learn model. The full-fit exported forest is a serialization reference. The test metrics below come from held-out folds.
- For the 19 new trials, new-only training used the other 18 recordings in each fold. Combined training added 16 older manually labelled recordings to that fold. Archive results for all 26 use models trained exclusively on the 19 new trials. The package's full combined model evaluated the ten inferred archive trials separately. This is whole-recording separation with shared participant and handset conditions. The evaluated recordings have already informed research decisions.
- Replayed the actual Dart Revision 2 and Revision 4 code. The 26 older captures retained the original Step Test input order. For the 19 collector captures, the primary comparison approximates the app's 40 ms or 64 sample batches using arrival timestamps and its within-batch sort. Exact live batch boundaries are unavailable. The Dart engines use their configured accelerometer, gyro and rotation-vector inputs. Native counts are original in-window Android step-detector events for all 45, including zero-event streams. The cumulative counter was excluded.

### Matched count results

Count error is the sum of per-trial absolute errors. A walking total combines overcounts and undercounts and conveys no event recall. The new cohort had 83 expected steps. The archive had 84.

| Detector | New walking counts | New stationary false | New count error | Archive walking counts | Archive stationary false | Archive count error |
|---|---:|---:|---:|---:|---:|---:|
| Revision 2 | 41 | 66 | 108 | 20 | 108 | 172 |
| Revision 4 | 110 | 52 | 85 | 90 | 6 | 22 |
| Android native | 31 | 61 | 113 | 0 | 60 | 144 |
| Peak threshold, new-only | 0 | 38 | 121 | 0 | 1 | 85 |
| One-Class SVM, new-only | 37 | 5 | 59 | 48 | 21 | 73 |
| DTW, new-only | 0 | 4 | 87 | 2 | 0 | 82 |
| Random Forest, new-only | 53 | 31 | 93 | 60 | 16 | 44 |
| Count logistic, new-only | 47 | 91 | 147 | 17 | 57 | 124 |
| Peak threshold, combined | 0 | 0 | 83 | — | — | — |
| One-Class SVM, combined | 35 | 8 | 70 | — | — | — |
| DTW, combined | 27 | 16 | 72 | — | — | — |
| Random Forest, combined | 64 | 6 | 59 | — | — | — |
| Count logistic, combined | 39 | 68 | 116 | — | — | — |
| Random Forest, spacing grid | 64 | 6 | 55 | — | — | — |
| One-Class SVM, spacing grid | 47 | 14 | 76 | — | — | — |

On the 16 explicitly counted archive trials, Revision 4 had absolute error 21 and five stationary false counts. The forest trained on new trials had error 40 and 14 false counts. Across all 26 older trials the forest had error 44, versus 22 for Revision 4. The native sensor recorded zero in-window events across the archived moving trials. Its 31 counts on new moving trials and 61 stationary events show how much device output differed between collection sessions. Combined folds are only comparable across the 19 new trials. The ten protocol-only archive evaluations are available in the machine-readable results.

| New activity | Manual | R2 | R4 | Native | Combined RF | New-only SVM | Combined DTW |
|---|---:|---:|---:|---:|---:|---:|---:|
| Normal walking | 10 | 7 | 15 | 10 | 17 | 12 | 6 |
| Slow walking | 10 | 0 | 11 | 1 | 1 | 0 | 5 |
| Fast walking | 10 | 10 | 12 | 5 | 8 | 0 | 4 |
| Backward walking | 10 | 0 | 12 | 1 | 7 | 6 | 3 |
| Sideways walking | 10 | 10 | 19 | 3 | 19 | 9 | 1 |
| Walking at different phone inclinations | 10 | 4 | 12 | 5 | 7 | 5 | 4 |
| Single genuine step | 1 | 1 | 2 | 1 | 2 | 3 | 0 |
| Two genuine steps | 2 | 1 | 3 | 1 | 2 | 1 | 2 |
| Walking while shaking | 10 | 5 | 7 | 2 | 0 | 0 | 0 |
| Walking while rotating | 10 | 3 | 17 | 2 | 1 | 1 | 2 |
| Stationary | 0 | 0 | 9 | 2 | 2 | 3 | 8 |
| Small stationary shaking | 0 | 0 | 2 | 1 | 2 | 0 | 1 |
| Gentle repeated stationary shaking | 0 | 7 | 10 | 10 | 1 | 0 | 1 |
| Large stationary shaking | 0 | 0 | 17 | 21 | 0 | 0 | 0 |
| Natural hand shivering | 0 | 0 | 2 | 1 | 0 | 0 | 0 |
| Stationary X-axis rotation | 0 | 57 | 1 | 18 | 1 | 1 | 0 |
| Stationary Y-axis rotation | 0 | 1 | 3 | 5 | 0 | 0 | 1 |
| Stationary Z-axis rotation | 0 | 0 | 2 | 2 | 0 | 0 | 1 |
| Stationary phone handling | 0 | 1 | 6 | 1 | 0 | 1 | 4 |

### What explains the difficult cases

- **Extra events and isolated steps.** The one-step trial has ten offline proposals. The combined RF selected peaks at 2.624 s and 3.104 s. R4 selected peaks at 2.650 s and 3.147 s. Both overcounted by one. Without an independent contact timestamp neither pair can be assigned to an actual step. The R4 refractory gap starts at 320 ms and can grow with estimated cadence, so its gap alone cannot reject a 497 ms pair at gait onset. Normal and sideways trials each had six adjacent accepted RF gaps under 450 ms. The package's spacing search chose 280 ms for every RF fold. Its 59-to-55 count-error change came from the threshold grid. At the original thresholds, a separate 520 ms sensitivity check reduced overall error to 50 and selected one candidate in the single-step trial. It also lowered fast walking from eight to six, left sideways overcounting at 12, and reduced the total moving counts from 64 to 46. No new spacing value was selected from this test.
- **Slow walking.** The candidate generator found 36 proposals. Median prominence was 1.47 m/s² versus 3.43 for normal walking, and vertical band-passed RMS was 0.53 m/s² versus 1.16. The RF accepted only one proposal; the failure is downstream of candidate generation. R2 rejected all 32 candidates, with 15 incomplete cycles and ten duration failures. R4 had 20 candidates and emitted 11 counts. Use independent low-amplitude contact labels to test the candidate score.
- **Concurrent shaking.** The combined RF generated 32 proposals. Its highest score was .636 below the fold cutoff of .763. R2 rejected 49 of its 62 candidates on duration. R4 labelled 27 candidate rejections as oscillatory handling in the batch approximation and counted seven. The learned pattern score and the wrist classifier both need examples of the overlap between genuine gait and handling.
- **Concurrent rotation.** Combined RF emitted one from 36 proposals, at 1.711 s. This trial had 26.8% of standard-rotation samples outside the experimental roll band. Those samples were retained. R4 emitted 17, while R2 emitted three. The corresponding stationary X-axis trial produced 57 R2 counts, one R4 count and one combined RF count. This pairing shows why rotation magnitude alone cannot decide whether someone walked.
- **Replay order.** On the 19 new trials, Revision 4 stationary counts were 143 in raw callback order, 52 in reconstructed batches, and 51 after globally sorting sensor timestamps with rotation and gyro first on ties. R4 walking counts in those modes were 123, 110 and 106. R2 stationary counts were 64, 66 and 66. Across 16,836 acceleration frames, exact-timestamp gyro matches increased from 2,785 to 16,194 and 16,834, respectively. The median of per-trial median matched gyro age dropped from 19.89 ms to 0 ms in both reordered runs. R4's wrist fit uses matched gyro rate, its finite difference and a quaternion to estimate rotational acceleration. Lagging same-time measurements can change that context even when orientation remains marked aligned. Comparing with live decisions requires the original batch boundaries.

### Recommended next experiment

Keep the combined Random Forest as an offline scorer and the One-Class SVM as a positive-only comparator. Revision 4 led the older count comparison, while the combined forest suppressed much more stationary handling on the new corpus and lost most mixed-motion and slow counts. Collect repeated paired trials with synchronized foot contacts for stationary and concurrent handling, slow walking, single steps and step pairs. Include both hands and multiple phone models. Reserve complete participants and devices before tuning. Log actual Step Test batch boundaries in a paired capture so the detector replay can be compared with live decisions.

Use the new reference data to separate impact lobes from separate contacts and check whether gyro-compensated acceleration preserves a weak gait proposal during concurrent wrist motion. Compare a causal candidate scorer with an explicit short-window isolated-step path and the same Revision 4 and native baselines. Set operating points on validation participants using stationary false counts and matched reference events. These 45 recordings supplied only trial counts, so individual precision, recall and footfall-to-decision latency remain unmeasured on WAY. Revision 2 continues to drive production positioning. [Reproduction and artifact paths](../research/gait/README.md#walking-pattern-package-reproduction)

## Recommendation and integration strategy

The synchronized full-cycle follow-up is now available as an opt-in Step Test comparison. It uses a separately fitted Random Forest for the causal cycle feature contract. On 19 archived collector trials it emitted 39 counts across 83 manually counted walking steps and two stationary false counts. Slow and concurrent handling remain the main learned-score failures. [Synchronized cycle design, results and phone procedure](WAY_GAIT_REPRODUCTION_AND_DIAGNOSTICS.md#implemented-follow-up-in-way-step-test)

Keep Revision 2 on the production PDR path. Keep Revision 4 as the count and stationary-handling benchmark, the frozen dilated CNN as the public handheld reference, and the learned Revision 4 correction as the best learned WAY count baseline. The current multi-task model's mixed-motion and two-step counts justify further investigation. Its stationary counts and isolated misses rule it out for integration.

Collect real pairs of wrist-only and concurrent gait trials with synchronized contacts before another mixed-training experiment. Train independent event and context heads using those recorded pairs, include causal startup and slow/isolated supervision, and calibrate a single event operating point on reserved validation participants with stationary false events and reference recall scored together. Reserve complete people, recordings and devices for final evaluation. A later shadow experiment can measure event delivery, memory, inference, frame jitter and battery with Revision 2 still driving PDR. [Synchronized WAY collection and scoring protocol](WAY_GAIT_FOOTFALL_PROTOCOL.md)

## Phase 2 future research — BLE relocalization and PDR

- Use the existing 19.2 m corridor, measured map and individually calibrated ESP32 beacons. Compare adaptive step length against measured traversals and actual along-corridor direction inferred from motion with fresh beacon corroboration. Sideways motion and backward walking require separate direction evidence. Phone attitude and the intended route are contextual inputs.
- Compare corridor-constrained PDR, measured BLE fingerprint profiles, confidence-adaptive fusion and uncertainty propagation through radio dropouts. Keep BLE-only, PDR-only and the current fusion baseline. Use whole independent route trials and record measured position ground truth.
- Design versioned offline position snapshots and persist reliable fixes while active. After invalid posture, display-off, inactivity or termination, show the last reliable position as stale and retire the old motion epoch. In foreground, obtain fresh BLE measurements and validate location and uncertainty before resuming PDR. Keep background BLE and sensor processing off. Measure relocalization delay, false locks, PDR drift and battery.

## Phase 3 future research — environment-aware BLE positioning

| Approach | Future experiment |
|---|---|
| Manual context | Compare Automatic, Uncrowded, Moderately crowded and Highly crowded modes. Evaluate separate uncertainty, filtering and fingerprint profiles. |
| Camera context | Investigate a consented one- to two-second offline observation using lightweight person detection or density estimation. Avoid face recognition, unnecessary frame retention and continuous acquisition. Use an uncertain crowd estimate as contextual evidence. |
| Radio context | Test per-beacon RSSI robust variance/MAD, sustained attenuation, packet cadence and reception and multi-beacon agreement. Separate short outlier bursts from persistent reliability changes and validate recovery. |
| Body shadowing | Compare orientation-dependent fingerprints, self- and third-party obstruction probabilities, beacon-relative geometry, measured per-beacon attenuation, weighting and antenna placement. Learn any attenuation from the measured configuration. |
| Multipath | Compare robust median, adaptive EMA, Hampel, robust weighted localization and probabilistic BLE–PDR fusion on matched trials. Investigate diversity when the Android and ESP32 hardware supplies channel-resolved data. The cited study used a receiver configured for three advertising channels. [Naghdi and O’Keefe](https://doi.org/10.3390/s20051350) |

Repeat the techniques under uncrowded, moderately crowded and highly crowded conditions. Vary user orientation, scanner position, third-party obstruction and multipath. Measure absolute localization error, p95 error, percentage within 0.5 m, relocalization latency and battery cost. The 0.5 m goal remains a future measured acceptance target.
