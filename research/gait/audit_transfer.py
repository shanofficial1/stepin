"""Read-only preprocessing and frozen-model transfer audit."""

import argparse
from pathlib import Path

import numpy as np
import torch

from datasets import citius_trials, sha256, way_trials
from evaluate import decode, event_summary, participant_split, score_trial, task_windows
from neural import NeuralModel
from run import dump
from signals import CHANNELS, HZ, Posture


SEED = 20261211


def load_event_model(path, variant="tcn"):
    model = NeuralModel(len(CHANNELS), 2, variant, True, SEED)
    model.module.load_state_dict(torch.load(path, map_location="cpu", weights_only=True))
    return model


def quantiles(x):
    values = np.concatenate([np.ravel(v) for v in x]) if x else np.empty(0)
    values = values[np.isfinite(values)]
    return {"n": len(values), "p05": float(np.percentile(values, 5)),
            "p50": float(np.median(values)), "p95": float(np.percentile(values, 95))} if len(values) else None


def confidence(x):
    stats = quantiles(x)
    if stats is not None:
        values = np.concatenate(x)
        stats["at_least_045_fraction"] = float((values >= .45).mean())
    return stats


def waveforms(windows):
    if not windows:
        return {}
    return {name: quantiles([np.sqrt(np.mean(x[:, :, i]**2, axis=1)) for x in windows])
            for i, name in enumerate(CHANNELS)}


def acquisition(trials):
    def collect(path):
        for trial in trials:
            value = trial.acquisition
            for segment in path:
                value = value[segment]
            if value is not None:
                yield np.array([value])

    keys = [
        ("acc_hz", "acc", "median_hz"), ("gyro_hz", "gyro", "median_hz"),
        ("acc_p95_gap_ms", "acc", "p95_gap_ms"),
        ("gyro_p95_gap_ms", "gyro", "p95_gap_ms"),
        ("acc_hold_age_p95_ms", "acc_hold_age_p95_ms"),
        ("gyro_hold_age_p95_ms", "gyro_hold_age_p95_ms"),
        ("acc_norm_median_m_s2", "acc_norm_median_m_s2"),
        ("gyro_norm_median_rad_s", "gyro_norm_median_rad_s"),
        ("sensor_clock_residual_p95_ms", "sensor_clock_residual_p95_ms"),
    ]
    return {name: quantiles(list(collect(path))) for name, *path in keys}


def frozen_audit(model, trials, threshold):
    classes = {}
    rows = []
    poses = []
    for trial in trials:
        batch = task_windows(trial, event=True)
        signal = model.predict(batch.x)[:, 1] if len(batch.x) else np.empty(0)
        time = trial.time[batch.end]
        stamp = decode(time, signal, threshold)
        rows.append(score_trial(trial, stamp))
        finite = np.isfinite(trial.posture).all(axis=1)
        poses.append(trial.posture[finite])
        if trial.activity is not None:
            activity = trial.activity[batch.end]
            masks = {"citius_nonwalk": activity == 0, "citius_walk": activity == 1,
                     "citius_reference_target": batch.y == 1}
        else:
            label = "way_zero_step" if trial.expected == 0 else "way_walking_trial"
            masks = {label: np.ones(len(batch.end), dtype=bool),
                     f"way_activity:{trial.label}": np.ones(len(batch.end), dtype=bool)}
        for label, mask in masks.items():
            scores, windows = classes.setdefault(label, ([], []))
            scores.append(signal[mask])
            windows.append(batch.x[mask])
    return {"summary": event_summary(rows), "per_recording": rows,
            "series": {name: {"scores": confidence(scores), "window_rms": waveforms(windows)}
                       for name, (scores, windows) in classes.items()},
            "angles": {"incline_deg": quantiles([x[:, 0] for x in poses]),
                       "side_tilt_deg": quantiles([x[:, 1] for x in poses])},
            "acquisition": acquisition(trials)}


def audit(citius, ways, baseline, threshold=.45, *, fallback=None, expanded=None):
    groups = participant_split(citius, SEED)
    model = load_event_model(baseline)
    if fallback:
        original = [t.motion_digest for t in ways]
        if original != [t.motion_digest for t in fallback]:
            raise ValueError("Orientation audit must use identical raw motion")
    return {
        "grid_hz": HZ, "window_samples": 48, "window_hop_samples": 2,
        "baseline_sha256": sha256(baseline), "threshold": threshold,
        "preprocessing": {
            "checkpoint_center": model.module.mean.detach().reshape(-1).tolist(),
            "checkpoint_scale": model.module.scale.detach().reshape(-1).tolist(),
        },
        "citius_hand_all_acquisition": acquisition(citius),
        "citius_hand_test": frozen_audit(model, groups["test"], threshold),
        "way_archive": frozen_audit(model, ways, threshold),
        "way_gyro_gravity_counterfactual": frozen_audit(model, fallback, threshold) if fallback else None,
        "expanded_way_archive": frozen_audit(load_event_model(expanded), ways, threshold) if expanded else None,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for path in ("citius-hand", "way-original", "way-new", "baseline", "out"):
        parser.add_argument("--"+path, required=True, type=Path)
    parser.add_argument("--expanded-baseline", type=Path)
    args = parser.parse_args()
    dirs = [(args.way_original, False), (args.way_new, True)]
    ci = list(citius_trials(args.citius_hand, research=True))
    way = [trial for trial, *_ in way_trials(dirs, research=True)]
    fallback = [trial for trial, *_ in way_trials(dirs, research=True, gyro_gravity=True)]
    args.out.parent.mkdir(parents=True, exist_ok=True)
    result = audit(ci, way, args.baseline, fallback=fallback, expanded=args.expanded_baseline)
    dump(args.out, result)
    for label in ("citius_hand_test", "way_archive", "way_gyro_gravity_counterfactual",
                  "expanded_way_archive"):
        if result[label]:
            print(label, result[label]["summary"], flush=True)


if __name__ == "__main__":
    main()
