# Codex development workflow
Use the local VS Code Codex extension or local workspace-capable Codex client. The app itself is offline; development-time dependency installation and Codex may need internet. Do not assume chat history is transferred, read repository docs. The docs do not require an external database.

## Initial prompt (copy into Codex)
> Build a completely new WAY Flutter Android app using this repository's AGENTS.md and all docs. Read them first. Inspect the local Flutter/Android environment and Git status. This is a fresh project, not a rewrite of an old prototype. Begin Phase 1 in docs/PROGRESS.md: verify package ID com.way.indoornav.way and app name WAY, establish simple modular architecture, config schema and validation with separate synthetic fixtures, establish tests and basic shell. Keep all core positioning offline and no background scanning. Do not invent measured beacon data or implement all algorithms in one session. Give a concise plan, implement the phase, run dart format, flutter analyze, flutter test and an Android debug build if available. Update PROGRESS.md with actual results and next task. Explain each choice briefly; flag environment and real-world validation limits.

## Next-session prompt
> Read AGENTS.md, all relevant docs and the current PROGRESS.md. Inspect Git status. Continue the next uncompleted phase only. Keep changes small and testable. Add tests for normal and failure cases, run available checks, update PROGRESS.md. Explain actual changes and any unresolved requirements. Do not mark device tests complete without performing them.

## Step-detector prompt (phase 5/6)
> Implement the orientation/gravity adapter and genuine-step engine in stages. Pure Dart processing with timestamped events and replay/tests. Adaptive peak-valley candidate detector; independent phone/pedestrian motion states; gesture rejection, isolated-step mode, bounded correlation and motion features. Compare native Android detector as optional baseline, no duplicate count. Add step-test diagnostics: raw/processed axes, candidate/accepted/rejected counters/reasons, rotation and timestamps. DTW/STFT conditional only after baseline measured; no untrained ML. Validate synthetic fixtures and request real sensor data for tuning. Do not claim zero false positives or 0.5m accuracy.

## Localization prompt (phase 3/4)
> Read RESEARCH R1–R4. Build per-beacon filter with timestamp-aware EMA and Hampel recovery, config model evaluation and uncertainty. Implement robust direct RSSI localization along the corridor with known arbitrary beacon xyz and optional bounded receiver offset; range-domain and two-beacon collinear ratio as explicit comparison baselines. Keep ambiguity, missing-beacon and stale data handling. Test geometry, invalid data, outliers and dropout; benchmark on deterministic fixtures. Do not invent actual calibration values.

## Fusion prompt (phase 7)
> Combine validated signed step displacement with fresh geometric radio estimates. Implement uncertainty-aware scalar Kalman when unimodal, alternative direction hypotheses when ambiguous, innovation gating and sustained-evidence recovery. Avoid using the same BLE evidence twice as independent information. Separate genuine step count from along-path movement. Test stationary handling, wrong prior, dropout, ambiguous direction and recovery. No fixed guarantee from synthetic data.

## Performance/review prompt
> Profile this module against docs/OPTIMIZATION.md using real device profile mode when available; otherwise run deterministic replay benchmarks and label them accordingly. Find measured hot paths, optimize only those, preserve behavior, compare before/after with same data. Inspect rebuild scope, bounded buffers, timestamps, lifecycle cancellation, logging, no network/background work. Run tests, report metrics and limitations. Update PROGRESS.md.

## Practical working routine
- Use one focused task/session per phase. Review diffs before Git commit; preserve current working changes.
- If hardware testing needed, run `flutter devices`, `flutter run` for debugging and `flutter run --profile` for profiling on a selected device. Build APK with `flutter build apk --release` only after tests and appropriate signing setup; development debug APK is not a production release.
- For real calibrations, provide CSVs/config (no secret credentials) and ground truth. Keep large recordings outside Git unless intentionally versioned; commit schemas, fixtures and experiment summaries.
- For a new conversation, repository docs + PROGRESS.md are the handoff. Request specific changes, not entire app regeneration.
