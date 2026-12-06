# WAY

WAY is an offline indoor navigation project for Android (`com.way.indoornav.way`). Phase 1 provides the app shell and validates bundled building configuration at startup. The app currently opens with **No building configured** while measured site inputs are pending.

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
- [Codex workflow](docs/CODEX_WORKFLOW.md) contains phase prompts.
