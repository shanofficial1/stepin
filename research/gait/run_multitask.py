"""Train and evaluate the causal multi-task hybrid outside the Android app."""

import argparse
from pathlib import Path
import pickle

import numpy as np
import torch

from audit_transfer import SEED, load_event_model
from datasets import citius_trials, sha256, way_trials
from evaluate import classification, decode, event_summary, participant_split, score_trial
from hybrid_motion import (event_targets, mixed_training_motion, motion_windows,
                           oxford_handheld, uci_activity)
from multitask_model import (MotionRing, MultitaskHybrid, packed_int8, predict,
                             profile_model, tensor_inputs, train)
from run import dump, way_baselines
from run_transfer import score_batches, way_split
from signals import Posture
from transfer_models import TransferModel, context_windows


def training_data(public, verified, uci_path, seed, *, mixtures=True):
    rng = np.random.default_rng(seed)
    motion, labels, gyro_flags = [], [], []
    for batch in public:
        target = event_targets(batch.trial, batch.ends)
        activity = batch.trial.activity[batch.ends]
        walk = np.where(np.isfinite(activity), activity, -1)
        walk[target == 1] = 1
        # Retain all leg peaks and a seeded subset of other windows.
        use = (target > 0) | (rng.random(len(target)) < .42)
        motion.append(batch.motion[use])
        labels.append(np.column_stack((target[use], walk[use], np.full(use.sum(), -1))))
        gyro_flags.append(batch.has_gyro[use])
    public_motion, public_y = np.concatenate(motion), np.concatenate(labels)
    donors = []
    negative_count = 0
    for batch in verified:
        if batch.trial.expected != 0 or batch.trial.source != "manual":
            raise ValueError("Require manually verified zero-step recordings")
        ix = rng.choice(len(batch.ends), min(320, len(batch.ends)), replace=False)
        sample = batch.motion[ix]
        active = batch.trial.label != "Stationary"
        motion.append(sample)
        negative_count += len(sample)
        labels.append(np.tile((0, 0, int(active)), (len(ix), 1)))
        gyro_flags.append(batch.has_gyro[ix])
        if active:
            donors.append(sample)
    if mixtures:
        available = np.flatnonzero(public_y[:, 1] == 1)
        selected = rng.choice(available, min(7000, len(available)), replace=False)
        pool = np.concatenate(donors)
        noise = pool[rng.integers(0, len(pool), len(selected))]
        weights = rng.uniform(.30, .90, (len(noise), 1, 1)).astype(np.float32)
        gait_gain = rng.uniform(.62, 1.0, weights.shape).astype(np.float32)
        motion.append(mixed_training_motion(public_motion[selected], noise, gait_gain, weights))
        # Preserve public reference labels without fabricating WAY footfalls.
        target = public_y[selected].copy()
        target[:, 2] = 1
        labels.append(target)
        gyro_flags.append(np.ones(len(selected), dtype=bool))
    if uci_path:
        uci_m, uci_y, participants = uci_activity(uci_path, "train", 1700, seed)
        motion.append(uci_m)
        labels.append(uci_y)
        gyro_flags.append(np.ones(len(uci_m), dtype=bool))
    else:
        participants = []
    x, y, available = np.concatenate(motion), np.concatenate(labels).astype(np.float32), np.concatenate(gyro_flags)
    dropout = rng.random(len(x)) < .12
    x[dropout, :, 6:] = 0
    return x, y, available & ~dropout, {
        "public_windows": len(public_motion), "verified_negative_windows": negative_count,
        "mixture_windows": len(selected) if mixtures else 0,
        "uci_windows": len(uci_m) if uci_path else 0, "uci_train_people": participants,
        "gyro_dropout_windows": int(dropout.sum()),
    }


def soft_posture(batch, limits):
    roll = batch.trial.posture[batch.ends]
    inc_error = np.maximum(limits.minimum_incline-roll[:, 0], roll[:, 0]-limits.maximum_incline)
    lateral_error = np.abs(roll[:, 1])-limits.maximum_side_tilt
    distance = np.maximum(np.maximum(inc_error, lateral_error), 0)
    return 1-.25*np.clip(np.nan_to_num(distance)/25, 0, 1)


def arrays(batches, posture=None):
    assembly = np.concatenate([b.motion for b in batches])
    available = np.concatenate([b.has_gyro for b in batches])
    reliability = np.concatenate([soft_posture(b, posture) for b in batches]) if posture else None
    return tensor_inputs(assembly, available, reliability)


def separate(array, batches):
    return np.split(array, np.cumsum([len(b.ends) for b in batches])[:-1])


def score_motion(batches, scores, threshold):
    rows = []
    for batch, p in zip(batches, separate(scores, batches)):
        t = batch.trial
        suppressed = []
        detected = decode(t.time[batch.ends], p, threshold, suppressed=suppressed)
        rows.append({**score_trial(t, detected), "suppressed": len(suppressed),
                     "crossing_level_samples": int((p >= threshold).sum()),
                     "max_score": float(p.max()) if len(p) else None})
    return rows


def summarized(rows):
    moving = [r for r in rows if r["expected"] and r["expected"] > 0]
    return {**event_summary(rows), "walking_trial_count": len(moving),
            "moving_trials_with_event": sum(r["detected"] > 0 for r in moving),
            "walking_count": sum(r["detected"] for r in moving)}


def metrics(batches, p, threshold):
    rows = score_motion(batches, p[:, 0], threshold)
    moving_y, moving_p = [], []
    for row, batch, scores in zip(rows, batches, separate(p, batches)):
        overlap = (scores[:, 1] >= .5) & (scores[:, 2] >= .5)
        row["context_at_peak_event_score"] = (
            scores[np.argmax(scores[:, 0]), 1:].tolist() if len(scores) else None
        )
        row["high_context_overlap"] = float(overlap.mean()) if len(overlap) else None
        if batch.trial.activity is not None:
            reference = batch.trial.activity[batch.ends]
            known = np.isfinite(reference)
            moving_y.extend(reference[known])
            moving_p.extend(scores[known, 1] >= .5)
    return {"summary": summarized(rows), "per_recording": rows,
            "walking_head": classification(moving_y, moving_p, ("other", "walking")),
            "both_heads_positive_fraction": float(((p[:, 1] >= .5) & (p[:, 2] >= .5)).mean())}


def archived_results(groups, checkpoint, old_context, way, log_path, output):
    frozen = load_event_model(checkpoint)
    # The trusted pickle was generated locally by run_transfer.py.
    with old_context.open("rb") as handle:
        fusion = pickle.load(handle)
    result = {}
    for name, model, threshold in (
        ("frozen_tcn", TransferModel(frozen, "baseline"), .45),
        ("learned_r4_features", TransferModel(frozen, "r4_fusion", fusion), .65),
    ):
        views = {}
        for key, group in groups.items():
            if key == "oxford_handheld":
                continue  # Older checkpoints require observed gyro.
            batches = [context_windows(trial) for trial in group]
            p = [model.predict(b.x, b.omega) for b in batches]
            rows = score_batches(batches, p, threshold)
            views[key] = {"summary": summarized(rows), "per_recording": rows}
        # Compare both saved checkpoints on the same host and thread configuration.
        result[name] = {"threshold": threshold, **views,
                        "profile": model.profile(context_windows(groups["citius_hand"][0]), output)}
    measured = way_baselines(way, log_path)
    keep = {t.key for t in groups["way"]}
    for name in ("Android TYPE_STEP_DETECTOR", "R2", "R4"):
        rows = [r for r in measured[name]["per_recording"] if r["recording"] in keep]
        result[name] = {"way": {"summary": summarized(rows), "per_recording": rows}}
    return result


def ring_parity(trial):
    data = np.column_stack((trial.linear_device, trial.up_device, trial.gyro_vectors))
    batched = motion_windows(trial)
    ring = MotionRing(48, 9, 8, 2)
    output, ends = [], []
    for i, row in enumerate(data):
        result = ring.add(row)
        if result is not None:
            output.append(result.copy())
            ends.append(i)
    np.testing.assert_array_equal(batched.ends, ends)
    np.testing.assert_array_equal(batched.motion, np.array(output))
    return ring.storage.nbytes+ring.prefix.nbytes, len(ends)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ("citius-hand", "citius-all", "uci", "way-original", "way-new", "way-replay",
                 "baseline", "previous-fusion", "out"):
        parser.add_argument("--"+flag, type=Path, required=True)
    parser.add_argument("--oxford-hand", type=Path)
    parser.add_argument("--inclination-min", type=float, default=0)
    parser.add_argument("--inclination-max", type=float, default=90)
    parser.add_argument("--roll-limit", type=float, default=35)
    parser.add_argument("--epochs", type=int, default=9)
    parser.add_argument("--ablate", action="store_true")
    args = parser.parse_args()
    if args.epochs < 1:
        parser.error("Epochs must be positive")
    limits = Posture(args.inclination_min, args.inclination_max, args.roll_limit)
    args.out.mkdir(parents=True, exist_ok=True)
    public = participant_split(list(citius_trials(args.citius_hand, research=True)), SEED)
    expanded = participant_split(list(citius_trials(args.citius_all, handheld=False, research=True)), SEED)
    training_people = {t.participant for name in ("train", "validation") for t in public[name]}
    expanded_people = {t.participant for t in expanded["test"]}
    if training_people & expanded_people:
        raise ValueError("An expanded evaluation subject overlaps training or validation")
    directories = [(args.way_original, False), (args.way_new, True)]
    negatives, way = way_split(directories)
    groups = {"citius_hand": public["test"], "citius_expanded": expanded["test"], "way": way}
    if args.oxford_hand:
        groups["oxford_handheld"] = list(oxford_handheld(args.oxford_hand))
        if not groups["oxford_handheld"]:
            raise ValueError("No Oxford handheld files found")
    validation = [motion_windows(t) for t in public["validation"]]
    val_inputs = arrays(validation)
    fit = [motion_windows(t) for t in public["train"]]
    negative_windows = [motion_windows(t) for t in negatives]
    tests = {name: [motion_windows(t) for t in trials] for name, trials in groups.items()}
    check = ring_parity(public["test"][0])

    def validate(p):
        scores = []
        for threshold in np.arange(.25, .81, .05):
            observed = event_summary(score_motion(validation, p, float(threshold)))
            scores.append((observed["f1"], -abs(threshold-.45), float(threshold)))
        f1, _, threshold = max(scores)
        return f1, threshold

    result = {
        "sha256": {key: sha256(getattr(args, key))
                   for key in ("citius_hand", "citius_all", "uci", "baseline", "previous_fusion")},
        "splits": {**{name: [t.key for t in batch] for name, batch in groups.items()},
                   "way_negatives": [t.key for t in negatives],
                   "citius_fit_participants": sorted({t.participant for t in public["train"]}),
                   "citius_validation_participants": sorted({t.participant for t in public["validation"]}),
                   "citius_hand_test_participants": sorted({t.participant for t in public["test"]}),
                   "citius_expanded_test_participants": sorted(expanded_people)},
        "pose": vars(limits), "seed": SEED, "epochs": args.epochs,
        "ring_parity": {"buffer_bytes": check[0], "windows": check[1]},
    }
    if args.oxford_hand:
        result["oxford_sha256"] = {p.name: sha256(p) for p in sorted(args.oxford_hand.glob("user*_hand_*.csv"))}
    result["baselines"] = archived_results(groups, args.baseline, args.previous_fusion,
                                          list(way_trials(directories)), args.way_replay, args.out)
    dump(args.out/"baselines.json", result["baselines"])

    backbone = load_event_model(args.baseline)
    cached = {name: arrays(batches) for name, batches in tests.items()}
    study = [("multitask_mixed", True, True)]
    if args.ablate:
        study.extend([("step_loss_only", True, False), ("no_mixture", False, True)])
    result["models"] = {}
    for name, mixtures, multitask in study:
        motion, labels, present, counts = training_data(fit, negative_windows, args.uci, SEED,
                                                       mixtures=mixtures)
        inputs = tensor_inputs(motion, present)
        torch.manual_seed(SEED)
        model = MultitaskHybrid(backbone, inputs[1].shape[1])
        print(f"Fitting {name} on {len(labels)} windows", flush=True)
        threshold, history = train(model, inputs, labels, val_inputs, validate, epochs=args.epochs,
                                   seed=SEED, multitask=multitask)
        predicted = {key: predict(model, inp) for key, inp in cached.items()}
        outcome = {key: metrics(tests[key], p, threshold) for key, p in predicted.items()}
        outcome["training"] = counts
        outcome["history"] = history
        outcome["threshold"] = threshold
        # Report the same two operating points to separate the threshold shift
        # from training effects. Neither is selected using WAY test results.
        outcome["way_fixed_threshold_probe"] = {
            str(cutoff): summarized(score_motion(tests["way"], predicted["way"][:, 0], cutoff))
            for cutoff in (.55, .65)
        }
        outcome["profile"] = profile_model(model, validation[0].motion,
                                            validation[0].has_gyro, args.out/f"{name}.weights")
        if name == "multitask_mixed":
            outcome["soft_posture"] = {
                key: metrics(batch, predict(model, arrays(batch, limits)), threshold)
                for key, batch in tests.items()
            }
            packed = args.out/"multitask_int8_weights.pt"
            restored = packed_int8(model, packed)
            outcome["weight_only_int8"] = {"artifact_bytes": packed.stat().st_size}
            for key, inp in cached.items():
                p = predict(restored, inp)
                outcome["weight_only_int8"][key] = {
                    "summary": metrics(tests[key], p, threshold)["summary"],
                    "max_score_delta": float(np.max(np.abs(p[:, 0]-predicted[key][:, 0]))),
                }
            uci_m, y, people = uci_activity(args.uci, "test", 2947, SEED)
            uci_p = predict(model, tensor_inputs(uci_m, np.ones(len(uci_m), dtype=bool)))
            outcome["uci_activity"] = {"test_people": people, **classification(
                y[:, 1], uci_p[:, 1] >= .5, ("other", "locomotion"))}
        result["models"][name] = outcome
        dump(args.out/"results.json", result)
        print(name, "threshold", threshold, outcome["way"]["summary"], flush=True)


if __name__ == "__main__":
    main()
