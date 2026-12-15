# WAY gait research pipeline

This Python project acquires and evaluates physical sensor data outside the Flutter application. Use Python 3.13 for the pinned environment. Train and replay offline after acquiring the public datasets. Keep raw recordings, archives, weights and output files under the ignored workspace cache.

## Setup and data

```powershell
py -3 -m venv .dart_tool/way-gait-env
$python = ".dart_tool/way-gait-env/Scripts/python.exe"
& $python -m pip install -r research/gait/requirements.txt
& $python -m unittest discover -s research/gait -v
New-Item -ItemType Directory -Force .dart_tool/way-gait-input
```

- Save the archive from the publisher's UCI page as `.dart_tool/way-gait-input/uci.zip`. The reader accepts the official outer or inner ZIP. [UCI HAR](https://archive.ics.uci.edu/dataset/240/human+activity+recognition+using+smartphones)
- Fetch the 38 explicitly handheld CiTIUS recordings with the command below. The fetcher reads the official file tree at the specified commit, downloads only main-phone accelerometer and gyro plus the combined-leg event and binary labels, and saves a manifest of the source object IDs. Pass `--all-placements` for the expanded cohort. The reader also accepts the complete publisher tar/ZIP archive. [CiTIUS dataset](https://citius.gal/en/transfer/datasets/walking-recognition-dataset/)
- Save Cambridge's original `ubicomp13.tar.gz` if available. The adapter reads `groundtruth_WD.txt` and the corresponding binary or text sensor traces. Optional `--cambridge-reference` accepts JSON keyed by exact trace basename with an integer `expected` and optional verified `contacts_s` relative to the first accelerometer sample. Enter counts or timestamps only from the publisher or independent measurement. [Cambridge dataset](https://www.repository.cam.ac.uk/items/8c12b8d3-86fd-4817-9f76-8316c96f675d)

```powershell
& $python research/gait/fetch_citius.py .dart_tool/way-gait-input/citius-hand.zip --ref 2878087e552c48ee867bb5bf78c2998929496f96
& $python research/gait/fetch_citius.py .dart_tool/way-gait-input/citius-all.zip --ref 2878087e552c48ee867bb5bf78c2998929496f96 --all-placements --reuse .dart_tool/way-gait-input/citius-hand.zip
```

## Reproduce

The original WAY JSONL folder should contain the nine original trial exports. The newer folder should contain the 17 newer trials and any duplicate copies. The code deduplicates byte-identical recordings and preserves explicit zero ground truth. It uses agreed protocol counts for the ten recognized blank labels only when those files are supplied as the newer cohort.

```powershell
$env:WAY_REVISION3_CORPUS = "$env:USERPROFILE/Downloads"
$env:WAY_REVISION4_CORPUS = "$env:USERPROFILE/Downloads/Telegram Desktop"
flutter test test/app/revision4_field_corpus_test.dart --reporter expanded |
  Tee-Object .dart_tool/way-gait-baselines.log

& $python research/gait/run.py --uci .dart_tool/way-gait-input/uci.zip --models forest cnn --out .dart_tool/way-gait-uci

& $python research/gait/run.py --citius .dart_tool/way-gait-input/citius-hand.zip `
  --way-original $env:WAY_REVISION3_CORPUS --way-new $env:WAY_REVISION4_CORPUS `
  --way-replay .dart_tool/way-gait-baselines.log --models forest cnn tcn `
  --accelerometer-ablation --out .dart_tool/way-gait-hand

& $python research/gait/run.py --citius .dart_tool/way-gait-input/citius-all.zip `
  --citius-all-placements --way-original $env:WAY_REVISION3_CORPUS `
  --way-new $env:WAY_REVISION4_CORPUS --way-replay .dart_tool/way-gait-baselines.log `
  --models forest cnn tcn --out .dart_tool/way-gait-all
```

Add `--cambridge .dart_tool/way-gait-input/ubicomp13.tar.gz` to the CiTIUS run to evaluate the trained models on separate Cambridge trials. `--accelerometer-ablation` removes the gyro-norm model channel while retaining the same gravity projection. Posture stratification uses `--incline-min`, `--incline-max` and `--side-tilt-max`. It does not change the training split or gate events.

`results.json` records archive hashes, participant and trial splits, test metrics, per-recording counts, model measurements, and startup settings. Separate task JSON files provide checkpoints on larger runs. The `.weights` files are local research artifacts. The forest weights are Python pickles and should only be loaded from a trusted local run. [Full research report](../../docs/WAY_ML_GAIT_RECOGNITION_RESEARCH.md)

## Hard-negative transfer follow-up

Generate the two TCN checkpoints above first. Run the frozen preprocessing audit before retraining. The follow-up CLI uses the existing hand-held checkpoint, mines manually verified original zero-step recordings and keeps the newer files and original moving trials held out. The plain CNN checkpoint supplies an optional receptive-field comparison.

```powershell
$wayOriginal = "$env:USERPROFILE/Downloads"
$wayNew = "$env:USERPROFILE/Downloads/Telegram Desktop"

& $python research/gait/audit_transfer.py --citius-hand .dart_tool/way-gait-input/citius-hand.zip `
  --way-original $wayOriginal --way-new $wayNew --baseline .dart_tool/way-gait-hand/imu_event_tcn.weights `
  --expanded-baseline .dart_tool/way-gait-all/imu_event_tcn.weights --out .dart_tool/way-gait-transfer/audit.json

& $python research/gait/run_transfer.py --citius-hand .dart_tool/way-gait-input/citius-hand.zip `
  --citius-all .dart_tool/way-gait-input/citius-all.zip --way-original $wayOriginal --way-new $wayNew `
  --baseline .dart_tool/way-gait-hand/imu_event_tcn.weights --plain-baseline .dart_tool/way-gait-hand/imu_event_cnn.weights `
  --out .dart_tool/way-gait-transfer
```

The audit JSON contains raw cadence, clock residuals, waveform RMS, frozen-checkpoint confidence, and the matched orientation counterfactual. The transfer JSON contains the five comparisons, thresholds, preassigned splits, pose exclusions, cold-start ablations and per-recording counts. Add `--cambridge PATH` when the official archive is available.

## Multi-task hybrid and external shoe references

Generate the UCI and both CiTIUS archives, the frozen handheld TCN weights, the Dart baseline replay log, and the trusted local `r4_fusion_context.pkl` using the commands above. For the optional Oxford evaluation, save `user1_hand_1506421989895.csv` and `user2_hand_1506421987098.csv` from the authors' `validation` folder into `.dart_tool/way-gait-input/oxford-hand`. The adapter uses increments in the sixth CSV column, the independently recorded shoe reference. The Oxford files supply accelerometer data and reference times. They contain no gyro. [Oxford Step Counter data and license](https://github.com/Oxford-step-counter/DataSet/tree/master/validation)

```powershell
$env:OMP_NUM_THREADS = '4'
& $python research/gait/run_multitask.py --citius-hand .dart_tool/way-gait-input/citius-hand.zip `
  --citius-all .dart_tool/way-gait-input/citius-all.zip --uci .dart_tool/way-gait-input/uci.zip `
  --way-original $env:WAY_REVISION3_CORPUS --way-new $env:WAY_REVISION4_CORPUS `
  --way-replay .dart_tool/way-gait-baselines.log --baseline .dart_tool/way-gait-hand/imu_event_tcn.weights `
  --previous-fusion .dart_tool/way-gait-transfer/r4_fusion_context.pkl `
  --oxford-hand .dart_tool/way-gait-input/oxford-hand --ablate --out .dart_tool/way-gait-multitask
```

Leave out `--oxford-hand` to run without Oxford. `--ablate` adds separate step-loss-only and no-mixture training runs. The defaults run nine epochs and use a fixed seed. Checkpoint selection and threshold calibration use only the existing CiTIUS validation participants. The two fixed-threshold probes are diagnostics for the trained checkpoints. `--inclination-min`, `--inclination-max` and `--roll-limit` configure the soft-posture comparison.

The output includes data and checkpoint hashes, replay provenance, whole-trial splits, per-recording count and score diagnostics, time-reference metrics and host performance. `multitask_int8_weights.pt` is an experimental weight-only artifact that restores FP32 tensors for inference. Keep source data and trained artifacts under the ignored cache. [Results and evaluation scope](../../docs/WAY_ML_GAIT_RECOGNITION_RESEARCH.md#follow-up--multi-task-motion-and-physical-features) [Future synchronized WAY collection protocol](../../docs/WAY_GAIT_FOOTFALL_PROTOCOL.md)

## Walking-pattern package reproduction

This separate experiment needs the supplied `WAY_Walking_Pattern_Research` package with its source, original CSVs and plain JSON forest, the collector ZIP, and the 26 unique older Step Test exports. The Python model scripts run outside Flutter. Use a separate Python environment because their pins differ from the earlier gait pipeline.

```powershell
$package = 'N:/my works/DOWNLOAD/WAY_Walking_Pattern_Research'
$out = '.dart_tool/walking-pattern-reproduction'
$original = "$env:USERPROFILE/Downloads"
$later = "$env:USERPROFILE/Downloads/Telegram Desktop"
py -3 -m venv .dart_tool/way-pattern-env
$patternPython = '.dart_tool/way-pattern-env/Scripts/python.exe'
& $patternPython -m pip install -r "$package/requirements.txt"
& $patternPython -B research/gait/compare_patterns.py stage --zip "$later/way-walking-dataset.zip" `
  --archive "$original" --archive "$later" --out "$out"

$env:OMP_NUM_THREADS = '1'
$env:OPENBLAS_NUM_THREADS = '1'
$env:MKL_NUM_THREADS = '1'
& $patternPython -B "$package/audit.py" "$out/inputs" "$out/data_audit.csv"
& $patternPython -B "$package/models.py" "$out/inputs" "$out/new_only"
& $patternPython -B "$package/combined.py" "$out/inputs" "$out/combined"
& $patternPython -B "$package/spacing.py" "$out/inputs" "$out/spacing"
& $patternPython -B "$package/export_rf.py" "$out/combined/experimental_models.joblib" "$out/experimental_random_forest.json"
& $patternPython -B "$package/verify.py" "$out/inputs" "$out"

$env:WAY_PATTERN_REPLAY_DIR = $out
flutter test --no-pub test/app/walking_pattern_dataset_replay_test.dart --reporter expanded
& $patternPython -B research/gait/compare_patterns.py compare --package "$package" --out "$out"
```

`input_manifest.json` records raw file hashes. `dart_baselines.json` contains the actual Dart replay counts, matching and rejection diagnostics for three collector input orders, and archived native detector events. `matched_trial_counts.csv` joins both cohorts. `comparison.json` reports all CSV differences, plain JSON forest parity, aggregate metrics, candidate offsets and the fixed-gap sensitivity check. The verifier and exporter load only joblib files generated by the commands above. Any time offsets represent estimated event peaks or native sensor timestamps. The recordings contain trial counts and no verified footfall times. [Matched comparison and findings](../../docs/WAY_ML_GAIT_RECOGNITION_RESEARCH.md#walking-pattern-package-reproduction-on-45-recordings)

## Synchronized full-cycle forest

Stage the same recordings using the walking-pattern commands above. The replay uses the actual Dart feature extractor and writes bounded alignment diagnostics and the 21-feature vectors. The fit reads only the 16 archive trials with manual counts at the 40 ms buffer. The second run scores with the regenerated APK asset.

```powershell
$out = '.dart_tool/walking-pattern-reproduction'
$env:WAY_PATTERN_REPLAY_DIR = $out
$asset = 'assets/research/step_cycle_forest.json'
flutter test --no-pub test/app/synchronized_step_cycle_corpus_test.dart --reporter expanded
& $patternPython -B research/gait/train_step_cycle_forest.py fit "$out/synchronized_step_cycles.json" $asset
flutter test --no-pub test/app/synchronized_step_cycle_corpus_test.dart --reporter expanded
& $patternPython -B research/gait/train_step_cycle_forest.py audit "$out/synchronized_step_cycles.json" $asset `
  --results "$out/synchronized_step_cycle_results.json"
```

The JSON model format records feature order and score cutoff. The audit checks Dart score and decision parity across both corpora and all three buffer settings. Retraining does not require contact labels for this exploratory baseline. Trial-count supervision provides weak positive candidates. The new model uses a different feature contract from the offline 107-feature forest. [Implementation and results](../../docs/WAY_GAIT_REPRODUCTION_AND_DIAGNOSTICS.md#implemented-follow-up-in-way-step-test)
