# Performance engineering

## Integrated diagnostics costs

The production System Test uses one BLE scan, one native IMU callback stream and the existing fusion cadence. Page display refresh is capped by the existing 500 ms ticker, with listener removal on close. Opt-in recording uses a 32,000-event cap and a 90 s wall-clock limit based on Android monotonic time. Stop or lifecycle interruption detaches BLE and IMU trace work. CSV serialization runs in 128-row chunks after capture with a bounded retention of 10 files per CSV category. Normal navigation allocates no trace rows. Optional map preview reuses the existing painters, with marker animation independent of estimation and static vector decoding.

Step Test stores a raw trial with a 60 s or 15,000-sample limit and builds synchronized CSV on explicit export. Candidate features use running sums, extrema and a minimum quaternion dot product in constant space. The orientation and gyro joins use the latest causal sample when available, with bounded fallback history. These design limits are verified in code and automated tests. Battery, estimator latency and frame timing on Android require the physical profiling protocol below.

## Measured map rendering

The bundle loader reads and validates the two JSON assets once per startup and caches immutable geometry. SVG header validation runs before the map opens. `flutter_svg` caches the compiled vector data, and each mounted map reuses its decoded picture until it is disposed. Pan and zoom share one camera pose and uniform projection across layers. No map data is reparsed during a gesture or sensor update.

The floor-plan picture, room selection and position/route each have a repaint boundary. The position painter reads the accepted fusion position and held age. Its 180 ms tween continues from the current display position when interrupted. The search controls and vector layer stay out of the marker update path, and the footer computes guidance from the accepted metre value. The camera's min, initial and max zoom, padding, animation duration and relocation threshold are in [map_viewport_settings.dart](../lib/presentation/map/map_viewport_settings.dart).

Map coordinate hit tests run on taps. The optional Developer Tools overlay repaints with camera or reference changes. The configuration page samples live diagnostics at 2 Hz while open. Measure SVG cold load, gesture frames and marker latency in Android profile mode using release-like assets. Deterministic painter tests verify layer independence. They do not establish device frame timing.
Correctness first, then measure, then optimize. A high refresh rate does not imply accurate or timely position updates. Performance targets below are provisional engineering budgets, not measured results.

## Budgets and measurements
| Item | Initial target or check |
|---|---|
| UI | 60 FPS on 60 Hz devices (16.67ms per frame); track p95 build/raster time, missed frames and jank; use refresh-aware budgets on other devices |
| Step processing | 50 Hz IMU initially, tune 25–100 Hz based on accuracy/energy; record sensor arrival, candidate closure, decision and display timestamps |
| Step response | aim p95 <=300 ms from completed ground-truth step to accepted event for clear walking; do not include uncertain cases without reporting deferral/miss separately |
| BLE | continuous foreground scan only when needed, adapt per timestamp; measure packet arrival/age, coalescing and fix delay |
| Estimator CPU | aim p95 <5ms per ordinary update on target hardware; benchmark global recovery separately |
| Animation | target 150–250ms interruptible correction, measure perceived lag; avoid double smoothing |
| Memory | bounded sample buffers, bounded diagnostic queue/log quota; no growth on 30-minute session |
| Idle/background | no app-owned sensor/scan/animation timers while inactive; verify on real device |
| Battery | compare 30min matched runs baseline vs candidate; log device, screen brightness, scan mode, sensor rate and thermal conditions. No fabricated battery target. |

## Hot-path practices
- Immutable configuration cached once; precompute corridor geometry and expected radio values when helpful. Grid score O(beacons*grid points), use bounded candidate search/early coalescing when valid; avoid sorting all beacons per packet.
- Bounded ring buffers per beacon/IMU; small windows can use straightforward median sort on copied bounded samples; profile before complex streaming median. Use typed arrays/reuse scratch buffers only when allocation measurements justify. O(1) rolling updates for EMA and statistics if stable.
- Time-based timestamps; event-driven updates, not frame-rate localization. Bound pending queues; coalesce BLE safely but never silently drop step events; log gaps and invalidations.
- Conditional expensive DTW/STFT; run only on uncertain candidates and bounded windows. Avoid per-sample FFT/ML inference. Use Dart isolates or Kotlin only when benchmark demonstrates benefit after marshaling costs; don't spin up isolates per event.
- Single owner of estimator state; deterministic replay. Avoid redundant subscriptions, async race-induced duplicates, repeated scan start/stop; cancel and release on lifecycle.
- UI: static map and dynamic marker/route separate repaint boundaries; use Listenable/ValueNotifier or equivalent local state and CustomPainter repaint rather than rebuilding app root. Reuse path geometry. Avoid decoding image or synchronous file I/O per frame. Avoid saveLayer, excessive clipping/shadows; profile.
- Save snapshot on debounced reliable updates, not per IMU sample; atomic replacement, version check. Opt-in logging asynchronous/batched with capped queue, sampling and dropped-log counters.
- Keep plugin count small, pin compatible versions in application lockfile, check permissions and actual device support. No Firebase/network/background plugins for core function.

## Profiling protocol
1. Establish baseline device(s), OS, Flutter/Dart and app commit/config versions.
2. flutter analyze; flutter test; flutter build apk --debug (where Android SDK available).
3. flutter run --profile on physical Android, use DevTools Performance, CPU Profiler and Memory views, add timeline spans for scanner, filter, step validator, localizer, fusion and frame.
4. Compare same replay file and route with same config on each candidate. Record median/p95/p99 timing, allocation and CPU, missed frames, energy and accuracy. Report hardware and sampling frequency.
5. Optimize measured bottleneck, rerun same benchmark and verify accuracy/latency regressions. Prefer simple changes; no claims based on debug mode.
Official guidance: https://docs.flutter.dev/tools/devtools/performance and https://docs.flutter.dev/perf/best-practices.
