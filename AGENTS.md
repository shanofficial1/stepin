# WAY repository instructions

## Mission
Build WAY, an original Flutter Android offline indoor navigation app (application ID `com.way.indoornav.way`). Prioritize correct positioning, false-step rejection, low latency, bounded memory and smooth independent map rendering. Start with a straight corridor represented in a 2D map; keep the design extensible to a path graph. No cloud backend, API keys, Astra DB, network positioning or background tracking.

## Read before implementing
- `docs/REQUIREMENTS.md`: authoritative confirmed scope and unresolved inputs.
- `docs/RESEARCH.md`: equations, candidate decisions, limits and references.
- `docs/ARCHITECTURE.md`: module contracts, DFD and lifecycle.
- `docs/OPTIMIZATION.md`: performance targets and measurement rules.
- `docs/TESTING.md`: acceptance tests, field protocol and metrics.
- `docs/PROGRESS.md`: current phase, evidence, blockers and next task.
- `docs/CODEX_WORKFLOW.md`: session prompts and development sequence.

## Non-negotiable rules
1. Start from a fresh Flutter project, but preserve any measured geometry, assets and real calibration data explicitly supplied by Shan. Never invent or silently replace these values. Keep example data clearly separated from production data.
2. Beacon calibration is performed in a separate experimental app/workflow. WAY consumes versioned configuration containing fitted parameters and uncertainty. Do not add runtime beacon calibration. Developer diagnostic tools may record raw observations; parameter changes are explicit configuration revisions.
3. Separate platform adapters, pure Dart positioning logic, persistence and presentation. All position calculations use metres, radians, m/s² and monotonic sensor timestamps; map pixels are only a rendering concern.
4. Build incremental testable slices. No wholesale rewrite, unnecessary framework/dependency, speculative ML model, or algorithm claims without evidence. Expose interchangeable estimator strategies and tuning parameters.
5. Never count every acceleration peak. Treat step count and signed corridor displacement separately. Phone orientation is not walking direction. Do not use planned route as proof of direction.
6. Stale, missing or unreliable BLE is not zero range. Reject invalid inputs and avoid persistent false locks. Maintain uncertainty, confidence and tracking status. Never claim that 0.5 m accuracy is achieved without real ground truth.
7. Stop app-owned BLE scanning and IMU subscriptions when app inactive or display off. Persist reliable state during active use; do not depend on a final callback on process death. Reopen with fresh localization, not continued step integration across the gap.
8. Do not use neverForLocation for BLE scanning used to infer physical position. Verify actual Android SDK/API permission requirements and plugin behavior.
9. UI must not rebuild on every sensor sample. No synchronous blocking I/O in high-rate paths. Use bounded histories and measure before introducing isolates/native code.
10. Keep diagnostics local, opt-in, bounded and exportable; no hidden data collection or upload.

## Working protocol
- At session start inspect repository, Git status, Flutter/Dart versions, installed Android targets and existing tests. Do not overwrite uncommitted user changes.
- Follow the next uncompleted phase in PROGRESS.md; if user gives a narrower task, honor it. In the initial session produce a short plan, then implement only the requested phase. Do not require approval for routine reversible implementation decisions; ask before destructive or scope-changing actions.
- Use `dart format`, `flutter analyze`, `flutter test` after each relevant phase. Build `flutter build apk --debug` when Android toolchain available; profile on real hardware when available. Report exact command outcomes, skipped checks, test limitations.
- Add tests for normal cases, invalid data, missing sensors/beacons, lifecycle races and edge cases. No fake passing tests or suppressed analyzer errors.
- Update PROGRESS.md with files changed, chosen decisions, measured results, open questions and next action. Never mark physical testing complete from simulation.
- Prefer concise explanations that teach Shan why a feature exists, plus a summary of files changed and how to test it. Avoid unnecessary research reports during coding; cite the research notes for algorithm provenance.
