"""Train, evaluate and write reproducible offline reports. This CLI has no network I/O."""

import argparse
import json
import os
from pathlib import Path
import platform
import time

import numpy as np
import sklearn

from datasets import cambridge_trials, citius_trials, sha256, uci_archive, way_trials
from evaluate import (TOLERANCE, classification, decode, event_summary,
                      participant_split, posture_summary, score_trial, task_windows)
from models import host_profile, make_model
from signals import CHANNELS, HZ, Posture


UCI_LABELS = ("walking", "upstairs", "downstairs", "sitting", "standing", "laying")
BINARY_LABELS = ("other", "walking")


def dump(path, value):
    path.write_text(json.dumps(value, indent=2, allow_nan=False)+"\n", encoding="utf-8")


def score_windows(batches, predictions):
    rows = [(batch.y >= 0, batch.y, estimate)
            for batch, estimate in zip(batches, predictions) if batch.y is not None]
    if not rows:
        return None
    return classification(np.concatenate([y[use] for use, y, _ in rows]),
                          np.concatenate([p[use] for use, _, p in rows]), BINARY_LABELS)


def score_predictions(batches, probabilities, threshold):
    rows = []
    for batch, scores in zip(batches, probabilities):
        trial = batch.trial
        predictions = decode(trial.time[batch.end], scores, threshold)
        channels = batch.x.shape[2]
        coverage = np.isfinite(trial.signals[:, :channels]).all(axis=1).mean()
        measured = score_trial(trial, predictions, coverage=float(coverage))
        if trial.activity is not None:
            ix = np.searchsorted(trial.time, predictions, side="left")
            measured["events_in_annotated_nonwalking"] = int((trial.activity[ix] == 0).sum())
        rows.append(measured)
    return rows


def assemble(batches, *, event, seed, training):
    x = np.concatenate([batch.x for batch in batches])
    y = np.concatenate([batch.y for batch in batches])
    use = np.flatnonzero(y >= 0)
    if training and event:
        positive = use[y[use] == 1]
        negative = use[y[use] == 0]
        rng = np.random.default_rng(seed)
        chosen = rng.choice(negative, min(len(negative), 4*len(positive)), replace=False)
        use = np.sort(np.r_[positive, chosen])
    if set(y[use]) != {0, 1}:
        raise ValueError("Both binary labels must be represented in this split")
    return x[use], y[use]


def eval_uci(args):
    data = uci_archive(args.uci)
    features, x, y, subjects = data["train"]
    eval_features, eval_x, eval_y, test_subjects = data["test"]
    ids = np.sort(np.unique(subjects))
    validation_people = np.random.default_rng(args.seed).permutation(ids)[:4]
    validation = np.isin(subjects, validation_people)
    output = {}
    for variant in ["forest561", *args.models] if "forest" in args.models else args.models:
        model = make_model(variant, args.seed, x.shape[2], len(UCI_LABELS))
        train_x, test_x = (features, eval_features) if variant == "forest561" else (x, eval_x)
        train = ~validation if variant in ("cnn", "tcn") else np.ones(len(y), dtype=bool)
        model.train(train_x[train], y[train],
                    (train_x[validation], y[validation]), args.epochs)
        measured = classification(eval_y, model.predict(test_x).argmax(axis=1), UCI_LABELS)
        model_file = args.out/f"uci_{variant}.weights"
        output[variant] = {
            "train_windows": int(train.sum()), "train_subjects": sorted(set(subjects[train].tolist())),
            "validation_windows": int(validation.sum()) if variant in ("cnn", "tcn") else 0,
            "test_subjects": sorted(set(test_subjects.tolist())),
            **measured, **host_profile(model, test_x, model_file),
        }
        print(f"UCI {variant} accuracy {measured['accuracy']:.3f}", flush=True)
    return {"sha256": sha256(args.uci), "models": output}


def way_baselines(way, replay_log):
    replay = {}
    if replay_log:
        raw = replay_log.read_bytes()
        text = raw.decode("utf-16" if raw.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig")
        for line in text.splitlines():
            if line.startswith("{"):
                data = json.loads(line)
                if "file" in data and "revision" in data:
                    replay[data["file"], data["revision"]] = data
    by_model = {key: [] for key in ("R1", "R2", "R3", "R4", "Android TYPE_STEP_DETECTOR")}
    for trial, _, meta, footer in way:
        archived = {r["algorithm"]: r for r in footer.get("algorithms", [])}
        for revision, profile in enumerate("ABHI", start=1):
            saved = archived.get(profile, {})
            replayed = replay.get((trial.key, profile), {})
            value = replayed.get("detected", saved.get("acceptedSteps"))
            if value is None:
                continue
            decisions = [d for d in saved.get("decisions", []) if d["outcome"] == "accepted"]
            if trial.contacts is not None and len(decisions) == value:
                start = meta["startNanos"]
                result = score_trial(trial, [(d["timestampNanos"]-start)*1e-9 for d in decisions],
                                     [(d["decisionNanos"]-start)*1e-9 for d in decisions])
            else:
                result = score_trial(trial, np.zeros(value))
                for field in ("tp", "fp", "fn", "delay_s"):
                    result.pop(field, None)
            result["replayed"] = bool(replayed)
            by_model[f"R{revision}"].append(result)
        native = footer.get("nativeReferences") or {}
        if (native.get("availability", {}).get("detector") != "streaming"
                or native.get("disconnected") or native.get("dropped", 0)):
            continue
        start, end = meta["startNanos"], meta["endNanos"]
        live = [r for r in native.get("readings", []) if r["sensor"] == "detector"
                and start <= r["timestampNanos"] <= end and r.get("value", 0) > 0]
        by_model["Android TYPE_STEP_DETECTOR"].append(
            score_trial(trial, [(r["timestampNanos"]-start)*1e-9 for r in live],
                        [(r.get("arrivalNanos", r["timestampNanos"])-start)*1e-9 for r in live]))
    return {key: {"summary": event_summary(rows), "per_recording": rows}
            for key, rows in by_model.items()}


def fit_task(args, groups, externals, *, event, channels, channel_label):
    kind = "event" if event else "activity"
    by_split = {name: [task_windows(trial, event=event, channels=channels)
                       for trial in trials] for name, trials in groups.items()}
    by_external = {name: [task_windows(trial, event=event, channels=channels)
                         for trial in trials] for name, trials in externals.items()}
    x, y = assemble(by_split["train"], event=event, seed=args.seed, training=True)
    valid = assemble(by_split["validation"], event=event, seed=args.seed, training=False)
    model_results = {}
    for variant in args.models:
        print(f"Training {channel_label} {kind} {variant}: {len(y)} windows", flush=True)
        start = time.perf_counter()
        model = make_model(variant, args.seed, x.shape[2], 2, event=event)
        model.train(x, y, valid, args.epochs)
        duration = time.perf_counter()-start
        validation = [model.predict(batch.x)[:, 1] if len(batch.x) else np.empty(0)
                      for batch in by_split["validation"]]
        thresholds = np.arange(.25, .81, .05)
        tuning = []
        for threshold in thresholds:
            if event:
                summary = event_summary(score_predictions(by_split["validation"], validation, threshold))
                score = summary["f1"]
            else:
                summary = score_windows(by_split["validation"], [p >= threshold for p in validation])
                score = summary["scores"]["macro avg"]["f1-score"]
            tuning.append((score, -abs(.50-threshold), threshold, summary))
        _, _, threshold, valid_metrics = max(tuning, key=lambda item: item[:2])
        result = {"threshold": threshold, "validation": valid_metrics,
                  "training_s": duration, "train_windows": len(y),
                  "train_positive": int(y.sum()),
                  **host_profile(model, valid[0], args.out/f"{channel_label}_{kind}_{variant}.weights")}
        for name, batches in {"citius_test": by_split["test"], **by_external}.items():
            probabilities = [model.predict(b.x)[:, 1] if len(b.x) else np.empty(0) for b in batches]
            if event:
                rows = score_predictions(batches, probabilities, threshold)
                result[name] = {"summary": event_summary(rows), "per_recording": rows,
                                "by_placement": {
                                    place: event_summary([r for r in rows if r["placement"] == place])
                                    for place in sorted({r["placement"] for r in rows})
                                }}
            else:
                predictions = [p >= threshold for p in probabilities]
                placements = {}
                for batch, predicted in zip(batches, predictions):
                    place = batch.trial.placement
                    placements.setdefault(place, []).append((batch, predicted))
                result[name] = {
                    "scores": score_windows(batches, predictions),
                    "posture": posture_summary(batches, predictions, args.posture),
                    "by_placement": {
                        place: score_windows(*zip(*pairs)) for place, pairs in placements.items()
                    },
                    "per_recording": [
                        {"recording": b.trial.key, "label": b.trial.label, "windows": len(p),
                         "positive_fraction": float(p.mean()) if len(p) else None}
                        for b, p in zip(batches, predictions)
                    ],
                }
        model_results[variant] = result
        print(f"Complete {channel_label} {kind} {variant} threshold {threshold:.2f}", flush=True)
    return model_results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    paths = ("uci", "citius", "cambridge", "cambridge-reference", "way-original", "way-new", "way-replay")
    for name in paths:
        parser.add_argument(f"--{name}", type=Path)
    parser.add_argument("--citius-all-placements", action="store_true")
    parser.add_argument("--accelerometer-ablation", action="store_true")
    parser.add_argument("--models", nargs="+", choices=["forest", "cnn", "tcn"], default=["forest", "cnn"])
    parser.add_argument("--epochs", type=int, default=10)
    parser.add_argument("--seed", type=int, default=20261211)
    parser.add_argument("--incline-min", type=float, default=0)
    parser.add_argument("--incline-max", type=float, default=90)
    parser.add_argument("--side-tilt-max", type=float, default=35)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    args.posture = Posture(args.incline_min, args.incline_max, args.side_tilt_max)
    if args.epochs < 1 or not (args.uci or args.citius or args.way_original or args.way_new):
        parser.error("Select a dataset and a positive epoch count")
    args.out.mkdir(parents=True, exist_ok=True)
    config = {
        "python": platform.python_version(), "platform": platform.platform(),
        "cpu_threads": os.cpu_count(), "numpy": np.__version__, "sklearn": sklearn.__version__,
        "seed": args.seed, "epochs": args.epochs, "sampling_hz": HZ, "channels": CHANNELS,
        "posture": vars(args.posture), "contact_tolerance_s": TOLERANCE,
    }
    if "cnn" in args.models or "tcn" in args.models:
        import torch
        config["torch"] = torch.__version__
    results = {"config": config}
    if args.uci:
        results["uci"] = eval_uci(args)
        dump(args.out/"uci.json", results["uci"])
    way = list(way_trials([(folder, protocol) for folder, protocol in [
        (args.way_original, False), (args.way_new, True)] if folder]))
    externals = {"way": [row[0] for row in way]} if way else {}
    if args.cambridge:
        externals["cambridge"] = list(cambridge_trials(args.cambridge, args.cambridge_reference))
        if not externals["cambridge"]:
            raise ValueError("Cambridge had no matching annotated sensor traces")
        results["cambridge_sha256"] = sha256(args.cambridge)
    if way:
        results["way"] = {"recordings": [{"file": row.key, "sha256": digest,
                                         "raw_samples": meta["sampleCount"],
                                         "label": row.label, "expected": row.expected,
                                         "expected_source": row.source}
                                        for row, digest, meta, _ in way],
                          "baselines": way_baselines(way, args.way_replay)}
        dump(args.out/"way.json", results["way"])
    if args.citius:
        trials = list(citius_trials(args.citius, handheld=not args.citius_all_placements))
        groups = participant_split(trials, args.seed)
        results["citius"] = {
            "sha256": sha256(args.citius), "handheld_only": not args.citius_all_placements,
            "split": {name: {"recordings": [trial.key for trial in split],
                             "participants": sorted({trial.participant for trial in split}),
                             "reference_peaks": sum(len(trial.contacts) for trial in split)}
                      for name, split in groups.items()},
        }
        profiles = [("imu", len(CHANNELS))]
        if args.accelerometer_ablation:
            profiles.append(("accel", len(CHANNELS)-1))
        for profile, channels in profiles:
            for task in ("activity", "event"):
                tag = f"{profile}_{task}"
                results["citius"][tag] = fit_task(args, groups, externals,
                                                   event=task == "event", channels=channels,
                                                   channel_label=profile)
                dump(args.out/f"{tag}.json", results["citius"][tag])
    dump(args.out/"results.json", results)


if __name__ == "__main__":
    main()
