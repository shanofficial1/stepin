"""Stage the supplied WAY corpus and compare count-only pattern experiments."""

import argparse
import csv
import hashlib
import json
from pathlib import Path
import shutil
import sys
from zipfile import ZipFile


def file_hash(data):
    return hashlib.sha256(data).hexdigest()


def stage(args):
    inputs = args.out / "inputs"
    new = args.out / "new"
    inputs.mkdir(parents=True, exist_ok=True)
    new.mkdir(parents=True, exist_ok=True)
    by_hash = {}
    by_name = {}
    for directory in args.archive:
        for path in sorted(directory.glob("*.jsonl")):
            content = path.read_bytes()
            digest = file_hash(content)
            if path.name in by_name and by_name[path.name] != digest:
                raise ValueError(f"Different recordings share the basename {path.name}")
            by_name[path.name] = digest
            by_hash.setdefault(digest, []).append(path.name)
            (inputs / path.name).write_bytes(content)
    if len(by_hash) != 26:
        raise ValueError(f"Expected 26 unique archive trials, found {len(by_hash)}")

    bundle = inputs / "way-walking-dataset.zip"
    shutil.copyfile(args.zip, bundle)
    collector = {}
    with ZipFile(bundle) as archive:
        for entry in archive.infolist():
            name = Path(entry.filename)
            if (name.name != entry.filename or name.suffix != ".jsonl"
                    or entry.filename in collector or entry.file_size > 8 * 1024 * 1024):
                raise ValueError(f"Unexpected collector archive member {entry.filename}")
            content = archive.read(entry)
            digest = file_hash(content)
            if digest in by_hash or digest in collector.values():
                raise ValueError(f"Repeated collector recording {entry.filename}")
            collector[entry.filename] = digest
            (new / name).write_bytes(content)
    if len(collector) != 19:
        raise ValueError(f"Expected 19 collector trials, found {len(collector)}")
    for folder, names in ((inputs, by_name), (new, collector)):
        stray = {path.name for path in folder.glob("*.jsonl")} - set(names)
        if stray:
            raise ValueError(f"Use a clean output directory. Stale staged files in {folder}: {sorted(stray)}")
    manifest = {"collector": collector, "archive_names_by_sha256": by_hash,
                "collector_zip_sha256": file_hash(bundle.read_bytes())}
    dump(args.out / "input_manifest.json", manifest)
    print(f"Staged {len(collector)} collector and {len(by_hash)} unique archive recordings.")


def dump(path, payload):
    path.write_text(json.dumps(payload, indent=2, allow_nan=False) + "\n", encoding="utf-8")


def csv_rows(path):
    with path.open(encoding="utf-8", newline="") as handle:
        return list(csv.DictReader(handle))


def check_tables(package, out):
    import numpy as np

    checks = {}
    for name in ["data_audit.csv", *(f"{run}/{table}.csv"
                  for run in ("new_only", "combined", "spacing")
                  for table in ("summary", "trial_results"))]:
        expected, actual = (csv_rows(root / name) for root in (package, out))
        if len(actual) != len(expected):
            raise ValueError(f"Row count differs in {name}")
        differences = []
        for index, (before, after) in enumerate(zip(expected, actual), 2):
            if before.keys() != after.keys():
                raise ValueError(f"Columns differ in {name}")
            for key, value in after.items():
                if value == before[key]:
                    continue
                try:
                    equal = np.isclose(float(value), float(before[key]), rtol=1e-10, atol=1e-12)
                except ValueError:
                    equal = False
                if not equal:
                    differences.append({"row": index, "column": key,
                                        "supplied": before[key], "reproduced": value})
        checks[name] = {"rows": len(actual), "differences": differences}
    return checks


def predict_json_forest(features, forest):
    import numpy as np

    if features.shape[1] != forest["feature_count"]:
        raise ValueError("Feature dimension disagrees with the exported forest")
    matrix = ((features - forest["scaler_mean"]) / forest["scaler_scale"]).astype(np.float32)
    predictions = np.zeros(len(matrix))
    for tree in forest["trees"]:
        left, right, feature, threshold, probability = (
            np.array(tree[key]) for key in ("left", "right", "feature", "threshold", "probability")
        )
        nodes = np.zeros(len(matrix), dtype=int)
        active = np.flatnonzero(left[nodes] >= 0)
        while len(active):
            state = nodes[active]
            nodes[active] = np.where(matrix[active, feature[state]] <= threshold[state],
                                     left[state], right[state])
            active = np.flatnonzero(left[nodes] >= 0)
        predictions += probability[nodes]
    return predictions / len(forest["trees"])


def forest_evidence(package, out, reproduced):
    import numpy as np
    from sklearn.ensemble import RandomForestClassifier
    from sklearn.preprocessing import StandardScaler

    # The caller explicitly supplies the inspected Python research package.
    sys.path.insert(0, str(package.resolve()))
    from experiment import extract, load
    from models import concat, weak_pos

    trials = load(str(out / "inputs"))
    for trial in trials:
        extract(trial)
    new = [t for t in trials if t["source"] == "new"]
    old = [t for t in trials if t["source"] == "old" and not t["inferred"]]
    if len(new) != 19 or len(old) != 16:
        raise ValueError("Unexpected training cohort")

    selected = {}
    guard_rows = []
    for held in new:
        train = [t for t in new if t is not held] + old
        features = concat(train)
        scaler = StandardScaler().fit(features)
        weak_labels = np.concatenate([
            np.isin(np.arange(len(t["X"])), weak_pos(t)) for t in train if len(t["X"])
        ])
        forest = RandomForestClassifier(n_estimators=140, max_depth=5, min_samples_leaf=4,
                                        class_weight="balanced", random_state=42, n_jobs=1)
        forest.fit(scaler.transform(features), weak_labels)
        scores = [forest.predict_proba(scaler.transform(t["X"]))[:, 1] if len(t["X"])
                  else np.empty(0) for t in [*train, held]]
        training = np.concatenate(scores[:-1])
        thresholds = np.r_[np.quantile(training, np.linspace(0, 1, 501)), training.max() + 1e-7]
        counts = np.stack([len(s) - np.searchsorted(np.sort(s), thresholds) for s in scores[:-1]])
        target = np.array([t["actual"] for t in train])
        stationary = counts[target == 0].sum(axis=0)
        error = np.abs(counts - target[:, None]).sum(axis=0)
        best = np.lexsort((-thresholds, error, stationary, error + stationary))[0]
        cutoff = thresholds[best]
        p = scores[-1]
        eligible = np.flatnonzero(p >= cutoff)
        if len(eligible) != reproduced[held["name"]]["weak_RF"]:
            raise ValueError(f"RF fold evidence count disagrees for {held['name']}")
        times = held["t"][held["inds"]]
        accepted = times[eligible]
        counts_by_gap = {}
        for seconds in (.44, .52):
            kept = []
            for index in eligible[np.argsort(-p[eligible], kind="stable")]:
                if all(abs(held["inds"][index] - index2) >= seconds * 50 for index2 in kept):
                    kept.append(held["inds"][index])
            counts_by_gap[str(seconds)] = len(kept)
        guard_rows.append({"actual": held["actual"], "counts": counts_by_gap})
        selected[held["name"]] = {
            "activity": held["label"], "candidates": len(times), "threshold": float(cutoff),
            "medianProminence": float(np.median(held["prior"])) if len(times) else None,
            "bandPassedVerticalRms": float(np.sqrt(np.mean(held["f"][:, 0] ** 2))),
            "maxScore": float(p.max()) if len(p) else None,
            "acceptedSeconds": accepted.tolist(), "acceptedScore": p[eligible].tolist(),
            "acceptedGapsBelow450ms": int(np.sum(np.diff(accepted) < .45)),
            "fixedGapCounts": counts_by_gap,
        }

    supplied, reexported = (
        json.loads((root / "experimental_random_forest.json").read_text(encoding="utf-8"))
        for root in (package, out)
    )
    all_features = concat(trials)
    p1, p2 = (predict_json_forest(all_features, tree) for tree in (supplied, reexported))
    return {"folds": selected,
            "fixedGapSummary": {gap: aggregate(
                [(r["actual"], r["counts"][gap]) for r in guard_rows]) for gap in ("0.44", "0.52")},
            "forestExport": {"candidateVectors": len(all_features),
                             "maxProbabilityDifference": float(np.max(np.abs(p1 - p2))),
                             "featureCount": supplied["feature_count"]}}


def aggregate(pairs):
    available = [(expected, detected) for expected, detected in pairs if detected is not None]
    return {
        "trials": len(available),
        "walkingExpected": sum(expected for expected, _ in available),
        "walkingCount": sum(detected for expected, detected in available if expected > 0),
        "stationaryFalse": sum(detected for expected, detected in available if expected == 0),
        "absoluteCountError": sum(abs(expected - detected) for expected, detected in available),
        "exactCountTrials": sum(expected == detected for expected, detected in available),
    }


def compare(args):
    methods = ("peak_threshold", "positive_OCSVM", "positive_DTW", "weak_RF", "count_logistic")
    checks = check_tables(args.package, args.out)
    dart = json.loads((args.out / "dart_baselines.json").read_text(encoding="utf-8"))
    predictions = {}
    for method in ("new_only", "combined"):
        for row in csv_rows(args.out / method / "trial_results.csv"):
            predictions.setdefault(row["name"], {})[method] = {m: int(row[m]) for m in methods}
            predictions[row["name"]]["actual"] = int(row["actual"])
            predictions[row["name"]]["inferred"] = row["inferred"] == "True"
    spacing = {row["name"]: row for row in csv_rows(args.out / "spacing/trial_results.csv")}
    rows = []
    for trial in dart:
        key = trial["file"]
        pred = predictions[key]
        if trial["actual"] != pred["actual"] or trial["inferred"] != pred["inferred"]:
            raise ValueError(f"Dart and Python disagree on the trial count source for {key}")
        cohort = trial["cohort"]
        baseline = trial.get("simulatedBatchReplay", trial["callbackReplay"])
        offsets = trial["nativeOffsetsNanos"]
        row = {"cohort": cohort, "file": key, "activity": trial["activity"],
               "actual": trial["actual"], "inferred": trial["inferred"],
               "revision2": baseline["revision2"]["count"], "revision4": baseline["revision4"]["count"],
               "native": len(offsets) if offsets is not None else None,
               **{f"new_only_{m}": pred["new_only"][m] for m in methods},
               **{f"combined_{m}": pred.get("combined", {}).get(m) for m in methods}}
        if cohort == "collector":
            if row["native"] != trial["unfilteredNativeCount"]:
                raise ValueError(f"Native event validity changes the supplied count for {key}")
            row.update({m: int(spacing[key][m]) for m in ("weak_RF_spacing", "OCSVM_spacing")})
            row.update({f"{m}_callback_order": trial["callbackReplay"][m]["count"]
                        for m in ("revision2", "revision4")})
            row.update({f"{m}_timestamp_order": trial["timestampReplay"][m]["count"]
                        for m in ("revision2", "revision4")})
        rows.append(row)

    evidence = forest_evidence(args.package, args.out, {
        name: table["combined"] for name, table in predictions.items() if "combined" in table
    })
    groups = {
        "collector": [row for row in rows if row["cohort"] == "collector"],
        "archive": [row for row in rows if row["cohort"] == "archive"],
        "archive_manual": [row for row in rows if row["cohort"] == "archive" and not row["inferred"]],
        "archive_protocol": [row for row in rows if row["cohort"] == "archive" and row["inferred"]],
    }
    metric_keys = [key for key in rows[0] if key not in ("cohort", "file", "activity", "actual", "inferred")]
    totals = {
        cohort: {key: aggregate([(row["actual"], row.get(key)) for row in subset])
                 for key in metric_keys if any(row.get(key) is not None for row in subset)}
        for cohort, subset in groups.items()
    }
    with (args.out / "matched_trial_counts.csv").open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    dump(args.out / "comparison.json", {"reproductionChecks": checks, "totals": totals,
                                       "candidateEvidence": evidence})
    print(json.dumps({"diffCounts": {n: len(v["differences"]) for n, v in checks.items()},
                      "forestExport": evidence["forestExport"],
                      "collector": totals["collector"], "archive": totals["archive"]}, indent=2))


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    modes = cli.add_subparsers(dest="command", required=True)
    prepare = modes.add_parser("stage")
    prepare.add_argument("--zip", type=Path, required=True)
    prepare.add_argument("--archive", type=Path, action="append", required=True)
    prepare.add_argument("--out", type=Path, required=True)
    analyze = modes.add_parser("compare")
    analyze.add_argument("--package", type=Path, required=True)
    analyze.add_argument("--out", type=Path, required=True)
    args = cli.parse_args()
    (stage if args.command == "stage" else compare)(args)


if __name__ == "__main__":
    main()
