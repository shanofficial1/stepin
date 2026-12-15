"""Fit and audit the experimental Dart step-cycle scorer from replayed features."""

import argparse
import json
from pathlib import Path

import numpy as np
from sklearn.ensemble import RandomForestClassifier


def features(trial, dimension):
    return np.asarray([cycle["features"] for cycle in trial["cycles"]], dtype=np.float32).reshape(-1, dimension)


def train(trials, dimension):
    inputs, labels = [], []
    for trial in trials:
        x = features(trial, dimension)
        # This ranking assigns weak labels from the manual trial total.
        rank = np.sqrt(x[:, 2] * x[:, 3])
        y = np.zeros(len(x), dtype=int)
        y[np.argsort(-rank, kind="stable")[:trial["steps"]]] = 1
        inputs.append(x)
        labels.append(y)
    model = RandomForestClassifier(
        n_estimators=96, max_depth=5, min_samples_leaf=4,
        class_weight="balanced", random_state=42, n_jobs=1,
    )
    return model.fit(np.concatenate(inputs), np.concatenate(labels))


def probabilities(model, trial, dimension):
    x = features(trial, dimension)
    return model.predict_proba(x)[:, 1] if len(x) else np.empty(0)


def cutoff(trials, scores):
    pooled = np.concatenate(scores)
    grid = np.r_[0, np.quantile(pooled, np.linspace(0, 1, 201)), 1]
    counts = np.stack([len(p) - np.searchsorted(np.sort(p), grid) for p in scores])
    target = np.array([t["steps"] for t in trials])
    error = abs(counts - target[:, None]).sum(axis=0)
    false = counts[target == 0].sum(axis=0)
    return float(grid[np.lexsort((-grid, false, error + false))[0]])


def fit_model(records, output):
    names = records["features"]
    trials = [r for r in records["runs"] if r["cohort"] == "inputs"
              and r["watermarkMs"] == 40 and r["steps"] is not None]
    if len(trials) != 16 or len({r["file"] for r in trials}) != 16:
        raise ValueError("Expected 16 separate manually counted archive trials")
    predictions = [
        probabilities(train([r for r in trials if r is not held], len(names)), held, len(names))
        for held in trials
    ]
    threshold = cutoff(trials, predictions)
    model = train(trials, len(names))
    trees = []
    for estimator in model.estimators_:
        tree = estimator.tree_
        trees.append([
            [int(tree.feature[i]) if tree.children_left[i] != -1 else -1,
             float(tree.threshold[i]), int(tree.children_left[i]), int(tree.children_right[i]),
             float(tree.value[i][0, 1] / tree.value[i][0].sum())]
            for i in range(tree.node_count)
        ])
    artifact = {
        "format": "way.experimental.cycle_forest.v1", "features": names, "threshold": threshold,
        "training": {"corpus": "16 manually counted archive trials", "watermark_ms": 40,
                     "label_source": "weak two-lobe ranking and manual trial totals",
                     "threshold_source": "whole-recording out-of-fold counts, double stationary cost"},
        "trees": trees,
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(artifact, separators=(",", ":"), allow_nan=False) + "\n", encoding="utf-8")
    print(f"{len(trials)} training trials, {sum(len(p) for p in predictions)} cycles, "
          f"cutoff {threshold:.6f}, {output.stat().st_size} bytes")


def audit(records, model_path, output):
    artifact = json.loads(model_path.read_text(encoding="utf-8"))
    results = []
    maximum_difference = 0.0
    for trial in records["runs"]:
        for cycle in trial["cycles"]:
            values = np.asarray(cycle["features"], dtype=np.float32)
            votes = []
            for tree in artifact["trees"]:
                index = 0
                while tree[index][0] >= 0:
                    feature, split, left, right, _ = tree[index]
                    index = left if float(values[feature]) <= split else right
                votes.append(tree[index][4])
            score = sum(votes) / len(votes)
            if cycle["score"] is None:
                raise ValueError("Rerun Dart corpus extraction with the fitted asset before auditing")
            maximum_difference = max(maximum_difference, abs(cycle["score"] - score))
            if (score >= artifact["threshold"]) != (cycle["status"] == "accepted"):
                raise ValueError(f"Dart model decision differs for {trial['file']}")
        results.append({key: value for key, value in trial.items() if key != "cycles"})
    if maximum_difference > 1e-12:
        raise ValueError(f"Dart forest score difference {maximum_difference}")
    for buffer in (20, 40, 60):
        group = [r for r in results if r["cohort"] == "new" and r["watermarkMs"] == buffer]
        walking = [r for r in group if r["steps"]]
        stationary = [r for r in group if not r["steps"]]
        print(json.dumps({
            "bufferMs": buffer, "trials": len(group),
            "walkingCount": sum(r["summary"]["accepted"] for r in walking),
            "stationaryFalse": sum(r["summary"]["accepted"] for r in stationary),
            "absoluteError": sum(abs(r["steps"] - r["summary"]["accepted"]) for r in group),
            "lateInputs": sum(r["summary"]["alignment"]["lateInputs"] for r in group),
        }))
    output.write_text(json.dumps({"maxDartScoreDifference": maximum_difference, "runs": results},
                                 indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=("fit", "audit"))
    parser.add_argument("replay", type=Path)
    parser.add_argument("model", type=Path)
    parser.add_argument("--results", type=Path)
    args = parser.parse_args()
    records = json.loads(args.replay.read_text(encoding="utf-8"))
    if args.phase == "fit":
        fit_model(records, args.model)
    elif args.results:
        audit(records, args.model, args.results)
    else:
        parser.error("audit requires --results")


if __name__ == "__main__":
    main()
