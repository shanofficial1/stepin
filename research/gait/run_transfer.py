"""Compare handling-aware step models with independent whole-recording splits."""

import argparse
from dataclasses import replace
from pathlib import Path

import numpy as np

from audit_transfer import SEED, load_event_model, quantiles
from datasets import cambridge_trials, citius_trials, sha256, way_trials
from evaluate import decode, event_summary, participant_split, score_trial
from run import dump
from signals import Posture
from transfer_models import (TransferModel, context_windows, fit_auxiliary_models,
                             select_negatives)


def way_split(directories):
    training, test = [], []
    seen = set()
    for cohort, directory in enumerate(directories):
        for trial, _, _, _ in way_trials([directory], research=True):
            if trial.motion_digest in seen:
                raise ValueError(f"Re-exported motion would duplicate a recording: {trial.key}")
            seen.add(trial.motion_digest)
            # A verified zero in the holdout can never move into training.
            if cohort == 0 and trial.expected == 0 and trial.source == "manual" and trial.contacts is None:
                training.append(trial)
            else:
                test.append(trial)
    if not training or not test:
        raise ValueError("Need separate manual zero-step and test recordings")
    return training, test


def public_training_indices(batches, seed):
    positive = sum(int(b.target.sum()) for b in batches)
    negative = sum(int((b.target == 0).sum()) for b in batches)
    fraction = min(1, 4*positive/max(negative, 1))
    rng = np.random.default_rng(seed)
    return [np.flatnonzero((b.target > 0) | (rng.random(len(b.end)) < fraction))
            for b in batches]


def fit_finetune(checkpoint, train, train_ix, validation, mine, mine_ix, epochs):
    public_x = [b.x[ix] for b, ix in zip(train, train_ix)]
    public_y = [b.target[ix] for b, ix in zip(train, train_ix)]
    way_x = [b.x[ix] for b, ix in zip(mine, mine_ix)]
    # Repeat the verified hard negatives inside the training fold only.
    extra_x = way_x*2
    x = np.concatenate(public_x+extra_x)
    y = np.concatenate(public_y+[np.zeros(len(a), dtype=int) for a in extra_x])
    valid = (np.concatenate([b.x for b in validation]),
             np.concatenate([b.target for b in validation]))
    candidate = load_event_model(checkpoint)
    candidate.train(x, y, valid, epochs, normalize=False, learning_rate=.0006)
    return TransferModel(candidate, "hard_negative")


def score_batches(batches, probabilities, threshold, posture=None, *, refractory=.26):
    rows = []
    for batch, p in zip(batches, probabilities):
        trial = batch.trial
        dropped = []
        time = trial.time[batch.end]
        events = decode(time, p, threshold, refractory=refractory, suppressed=dropped)
        n = len(events)
        if posture is not None:
            indices = np.searchsorted(trial.time, events, side="left")
            events = events[posture.mask(trial.posture[indices])]
        rows.append({**score_trial(trial, events),
                     "pose_rejected_events": n-len(events),
                     "duplicate_rejected_crossings": len(dropped),
                     "max_score": float(p.max()) if len(p) else None,
                     "first_window_ms": float((time[0]-trial.time[0])*1e3) if len(time) else None})
    return rows


def threshold_on_public(batches, probabilities):
    scores = []
    for threshold in (.25, .30, .35, .40, .45, .50, .55, .60, .65, .70, .75):
        summary = event_summary(score_batches(batches, probabilities, threshold))
        scores.append((summary["f1"], -abs(threshold-.45), threshold))
    return max(scores)[2]


def pose_coverage(trials, posture):
    counts = dict(walking_samples=0, outside=0, unknown=0,
                  reference_peaks=0, peaks_outside=0, peaks_unknown=0,
                  count_only_walking_trial_samples=0, count_only_outside=0, count_only_unknown=0)
    for trial in trials:
        valid = np.isfinite(trial.posture).all(axis=1)
        inside = posture.mask(trial.posture)
        if trial.activity is not None:
            positive = trial.activity == 1
            counts["walking_samples"] += int(positive.sum())
            counts["outside"] += int((positive & valid & ~inside).sum())
            counts["unknown"] += int((positive & ~valid).sum())
        elif trial.expected is not None and trial.expected > 0:
            counts["count_only_walking_trial_samples"] += len(trial.time)
            counts["count_only_outside"] += int((valid & ~inside).sum())
            counts["count_only_unknown"] += int((~valid).sum())
        if trial.contacts is not None:
            ix = np.searchsorted(trial.time, trial.contacts, side="right")-1
            ix = ix[(ix >= 0) & (ix < len(trial.time))]
            counts["reference_peaks"] += len(ix)
            counts["peaks_outside"] += int((valid[ix] & ~inside[ix]).sum())
            counts["peaks_unknown"] += int((~valid[ix]).sum())
    return counts


def one_reference_excerpts(trials):
    excerpts = []
    for trial in trials:
        if trial.contacts is None:
            continue
        eligible = []
        for ref in trial.contacts:
            start, end = ref-.30, ref+.24
            if start < trial.time[0] or end > trial.time[-1]:
                continue
            if ((trial.contacts >= start) & (trial.contacts <= end)).sum() == 1:
                eligible.append((start, end, ref))
        for index in np.linspace(0, len(eligible)-1, min(12, len(eligible)), dtype=int):
            start, end, ref = eligible[index]
            use = (trial.time >= start) & (trial.time <= end)
            excerpts.append(replace(trial, key=f"{trial.key}#reference{index}",
                                    time=trial.time[use], signals=trial.signals[use],
                                    posture=trial.posture[use], gyro_vectors=trial.gyro_vectors[use],
                                    contacts=np.array([ref]), expected=1, activity=None))
    return excerpts


def boundary_ablation(model, excerpts, isolated, stationary, threshold):
    settings = [
        ("default", 48, 8, "edge", threshold, .26),
        ("29_samples", 29, 8, "edge", threshold, .26),
        ("64_samples", 64, 8, "edge", threshold, .26),
        ("rest_padding", 48, 8, "rest", threshold, .26),
        ("full_window", 48, 48, "edge", threshold, .26),
        ("lower_score", 48, 8, "edge", threshold-.10, .26),
        ("higher_score", 48, 8, "edge", threshold+.10, .26),
        ("no_refractory", 48, 8, "edge", threshold, 0),
    ]
    report = {}
    for name, width, minimum, pad, cut, refractory in settings:
        report[name] = {"width": width, "minimum": minimum, "padding": pad,
                        "threshold": cut, "refractory_s": refractory}
        for label, trials in (("citius_one_reference", excerpts), ("way_isolated_trials", isolated),
                              ("way_stationary", stationary)):
            batches = [context_windows(t, width=width, minimum=minimum, padding=pad) for t in trials]
            probabilities = [model.predict(b.x, b.omega) for b in batches]
            rows = score_batches(batches, probabilities, cut, refractory=refractory)
            report[name][label] = {"summary": event_summary(rows), "per_recording": rows}
    return report


def receptive_field_comparison(plain_weights, validation, tests, excerpts):
    """Compare the prior plain CNN's 13-sample field with the existing 29-sample TCN."""
    plain = TransferModel(load_event_model(plain_weights, "cnn"), "plain_cnn")
    val_p = [plain.predict(b.x, b.omega) for b in validation]
    threshold = threshold_on_public(validation, val_p)
    groups = {**tests, "citius_one_reference": [context_windows(trial) for trial in excerpts]}
    return {"field_samples": 13, "threshold": threshold,
            **{name: event_summary(score_batches(batches, [plain.predict(b.x, b.omega)
                                                          for b in batches], threshold))
               for name, batches in groups.items()}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("citius-hand", "citius-all", "way-original", "way-new", "baseline", "out"):
        parser.add_argument("--"+key, type=Path, required=True)
    parser.add_argument("--cambridge", type=Path)
    parser.add_argument("--cambridge-reference", type=Path)
    parser.add_argument("--plain-baseline", type=Path)
    parser.add_argument("--epochs", type=int, default=8)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)

    hand = list(citius_trials(args.citius_hand, research=True))
    expanded = list(citius_trials(args.citius_all, handheld=False, research=True))
    public = participant_split(hand, SEED)
    independent = participant_split(expanded, SEED)["test"]
    development = {t.participant for group in ("train", "validation") for t in public[group]}
    if development & {t.participant for t in independent}:
        raise ValueError("Expanded test participants overlap the hand-held development fold")
    mine, way = way_split([(args.way_original, False), (args.way_new, True)])
    train = [context_windows(t) for t in public["train"]]
    validation = [context_windows(t) for t in public["validation"]]
    negative_batches = [context_windows(t) for t in mine]
    evaluation = {"citius_hand": public["test"], "citius_expanded": independent, "way_holdout": way}
    if args.cambridge:
        evaluation["cambridge"] = list(cambridge_trials(args.cambridge, args.cambridge_reference,
                                                        research=True))
        if not evaluation["cambridge"]:
            raise ValueError("No Cambridge traces with usable walking annotations")
    tests = {name: [context_windows(t) for t in trials] for name, trials in evaluation.items()}
    baseline = load_event_model(args.baseline)
    train_ix = public_training_indices(train, SEED)
    mine_ix = select_negatives(baseline, negative_batches, SEED)
    print("Training", sum(len(x) for x in train_ix), "public windows and",
          sum(len(x) for x in mine_ix), "mined negative windows", flush=True)
    models = [TransferModel(baseline, "baseline"),
              fit_finetune(args.baseline, train, train_ix, validation,
                           negative_batches, mine_ix, args.epochs)]
    models += fit_auxiliary_models(baseline, train, train_ix, negative_batches, mine_ix, SEED)
    pose = Posture()
    excerpts = one_reference_excerpts(public["test"])
    isolated = [t for t in way if t.label in ("Single step", "Two steps")]
    stationary = [t for t in way if t.expected == 0]
    outcome = {
        "source_sha256": {"hand": sha256(args.citius_hand), "expanded": sha256(args.citius_all),
                          "frozen_weights": sha256(args.baseline)},
        "seed": SEED, "fine_tune_epochs": args.epochs,
        "splits": {"citius": {name: [t.key for t in group] for name, group in public.items()},
                   "expanded_test": [t.key for t in independent], "way_training": [t.key for t in mine],
                   "way_test": [t.key for t in way]},
        "training_counts": {"public": sum(len(x) for x in train_ix),
                            "way_negative": {b.trial.key: len(ix) for b, ix in zip(negative_batches, mine_ix)}},
        "pose": {"limits": vars(pose),
                 **{name: pose_coverage(trials, pose) for name, trials in evaluation.items()}},
        "models": {},
    }
    for model in models:
        validation_p = [model.predict(b.x, b.omega) for b in validation]
        threshold = .45 if model.strategy == "baseline" else threshold_on_public(validation, validation_p)
        result = {"threshold": threshold, "public_validation": event_summary(
            score_batches(validation, validation_p, threshold)),
                  "profile": model.profile(validation[0], args.out)}
        for name, batches in tests.items():
            predictions = [model.predict(b.x, b.omega) for b in batches]
            rows = score_batches(batches, predictions, threshold)
            gated = score_batches(batches, predictions, threshold, pose)
            result[name] = {"summary": event_summary(rows), "per_recording": rows,
                            "gated_summary": event_summary(gated), "gated_per_recording": gated,
                            "score_distribution": quantiles(predictions),
                            "pose_rejected_events": sum(row["pose_rejected_events"] for row in gated)}
        # Inspect boundary effects with the frozen and fine-tuned TCN.
        if model.strategy in ("baseline", "hard_negative"):
            result["boundary"] = boundary_ablation(model, excerpts, isolated, stationary, threshold)
        outcome["models"][model.strategy] = result
        print(model.strategy, "threshold", threshold,
              result["citius_hand"]["summary"]["f1"],
              result["way_holdout"]["summary"], flush=True)
    if args.plain_baseline:
        outcome["plain_cnn_field_ablation"] = receptive_field_comparison(
            args.plain_baseline, validation, tests, excerpts)
    dump(args.out/"results.json", outcome)


if __name__ == "__main__":
    main()
