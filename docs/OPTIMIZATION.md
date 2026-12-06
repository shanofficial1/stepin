# Performance engineering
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
