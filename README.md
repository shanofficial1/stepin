# WAY

WAY is an offline indoor navigation app for Android (`com.way.indoornav.way`). It opens the measured first-floor map and offers search across its nine named rooms. Confirm the corridor references in **Developer Tools → Map Coordinate Inspector** to display the fused position on the floor plan. The bundled beacon fits are provisional. See the [deployment requirements](docs/REQUIREMENTS.md#measured-first-floor).

## Run the checks

From the project root with Flutter and the Android SDK installed, run these PowerShell commands.

```powershell
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
flutter build apk --debug
```

To launch on a connected Android device, check its ID with `flutter devices` and use `flutter run -d <android-device-id>`.

## Project documentation

- [AGENTS.md](AGENTS.md) covers the repository workflow.
- [Requirements](docs/REQUIREMENTS.md) cover the confirmed scope and outstanding site data.
- [Research](docs/RESEARCH.md) records candidate algorithms and their evaluation criteria.
- [Architecture](docs/ARCHITECTURE.md) covers the configuration contract, data flow and lifecycle.
- [Optimization](docs/OPTIMIZATION.md) covers performance budgets and profiling.
- [Testing](docs/TESTING.md) covers automated cases and field validation.
- [Progress](docs/PROGRESS.md) records phase status, checks and next steps.
- [System review](docs/CHATGPT_REVIEW_REPORT.md) covers map setup, the implemented algorithms, diagnostics and physical trial procedures.
- [Codex workflow](docs/CODEX_WORKFLOW.md) contains phase prompts.
