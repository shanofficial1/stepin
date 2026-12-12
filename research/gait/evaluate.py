"""Offline metrics. Reference labels enter only training and scoring."""

from dataclasses import dataclass

import numpy as np
from sklearn.metrics import accuracy_score, classification_report, confusion_matrix

from signals import HZ, past_windows


ACTIVITY_WIDTH = 128
EVENT_WIDTH = 48
EVENT_HOP = 2
TOLERANCE = .20
REFRACTORY = .26


@dataclass
class Windows:
    x: np.ndarray
    end: np.ndarray
    y: np.ndarray | None
    trial: object


def participant_split(trials, seed):
    subjects = sorted({trial.participant for trial in trials})
    if len(subjects) < 6:
        raise ValueError("A participant-disjoint experiment needs at least six participants")
    hand = {trial.participant for trial in trials if trial.placement == "mobile_in_hand"}
    rng = np.random.default_rng(seed)
    validation, test = set(), set()
    for cohort in (sorted(hand), sorted(set(subjects)-hand)):
        order = rng.permutation(cohort)
        n_held = min(len(order)//3, max(2, round(.20 * len(order))))
        validation.update(order[:n_held])
        test.update(order[n_held:2*n_held])
    groups = {"train": [], "validation": [], "test": []}
    seen = set()
    for trial in trials:
        if trial.key in seen:
            raise ValueError(f"Repeated recording: {trial.key}")
        seen.add(trial.key)
        group = "validation" if trial.participant in validation else (
            "test" if trial.participant in test else "train")
        groups[group].append(trial)
    return groups


def task_windows(trial, *, event, channels=4):
    width, hop = (EVENT_WIDTH, EVENT_HOP) if event else (ACTIVITY_WIDTH, 32)
    x, end = past_windows(trial.signals[:, :channels], width, hop,
                          minimum=8 if event else width)
    y = None
    if event and trial.contacts is not None:
        time = trial.time[end]
        prior = np.searchsorted(trial.contacts, time, side="right") - 1
        y = (prior >= 0).astype(np.int64)
        if len(trial.contacts):
            y[(time-trial.contacts[prior]) > .10] = 0
    elif not event and trial.activity is not None:
        raw = trial.activity[end]
        y = np.where(np.isfinite(raw), raw, -1).astype(np.int64)
    return Windows(x, end, y, trial)


def classification(actual, predicted, names):
    if not len(actual):
        return None
    labels = np.arange(len(names))
    return {
        "windows": len(actual),
        "accuracy": float(accuracy_score(actual, predicted)),
        "scores": classification_report(actual, predicted, labels=labels,
                                        target_names=names, output_dict=True, zero_division=0),
        "confusion": confusion_matrix(actual, predicted, labels=labels).tolist(),
    }


def decode(time, probabilities, threshold, *, refractory=REFRACTORY, suppressed=None):
    """Emit causal threshold crossings, optionally collecting duplicate suppressions."""
    result = []
    armed, last, previous = True, float("-inf"), float("-inf")
    for timestamp, probability in zip(time, probabilities):
        if timestamp-previous > .15:
            armed = True
        previous = timestamp
        if probability < threshold*.80:
            armed = True
        if probability >= threshold and armed:
            armed = False
            if timestamp - last >= refractory:
                result.append(timestamp)
                last = timestamp
            elif suppressed is not None:
                suppressed.append(timestamp)
    return np.asarray(result)


def match_events(reference, detection, delivery=None, tolerance=TOLERANCE):
    """Ordered one-to-one matching, with false negatives and positives retained."""
    indices = np.argsort(detection, kind="stable")
    detection = np.asarray(detection)[indices]
    delivery = detection if delivery is None else np.asarray(delivery)[indices]
    reference = np.sort(reference)
    i, j, residuals = 0, 0, []
    while i < len(reference) and j < len(detection):
        delta = detection[j] - reference[i]
        if delta < -tolerance:
            j += 1
        elif delta > tolerance:
            i += 1
        else:
            residuals.append(float(delivery[j] - reference[i]))
            i += 1
            j += 1
    return len(residuals), len(detection)-len(residuals), len(reference)-len(residuals), residuals


def event_summary(rows):
    available = [row for row in rows if row.get("tp") is not None]
    summary = {
        "recordings": len(rows),
        "events_detected": sum(r["detected"] for r in rows),
        "recordings_with_count": sum(r.get("expected") is not None for r in rows),
        "absolute_count_error": sum(r["absolute_error"] or 0 for r in rows),
        "stationary_false_steps": sum(r["detected"] for r in rows if r["expected"] == 0),
        "stationary_minutes": sum(r["duration_s"] for r in rows if r["expected"] == 0) / 60,
    }
    if summary["recordings_with_count"]:
        summary["mean_absolute_count_error"] = (summary["absolute_count_error"]
                                                / summary["recordings_with_count"])
    if available:
        tp, fp, fn = (sum(r[k] for r in available) for k in ("tp", "fp", "fn"))
        delays = [d for row in available for d in row["delay_s"]]
        summary.update({
            "event_labelled_recordings": len(available), "tp": tp, "fp": fp, "fn": fn,
            "precision": tp/max(1, tp+fp), "recall": tp/max(1, tp+fn),
            "f1": 2*tp/max(1, 2*tp+fp+fn),
            "reference_to_delivery_median_ms": np.median(delays)*1000 if delays else None,
            "reference_to_delivery_p95_ms": np.percentile(delays, 95)*1000 if delays else None,
        })
    return summary


def score_trial(trial, stamp, delivery=None, *, coverage=None):
    stamp = np.asarray(stamp)
    expected = trial.expected
    event = {
        "recording": trial.key, "participant": trial.participant, "label": trial.label,
        "placement": trial.placement, "model": trial.model,
        "detected": len(stamp), "expected": expected, "expected_source": trial.source,
        "absolute_error": None if expected is None else abs(len(stamp)-expected),
        "duration_s": trial.time[-1]-trial.time[0], "coverage": coverage,
    }
    if trial.contacts is not None:
        tp, fp, fn, delays = match_events(trial.contacts, stamp, delivery)
        event.update(tp=tp, fp=fp, fn=fn, delay_s=delays)
    return event


def posture_summary(batches, predictions, posture):
    actual, predicted, inclines, tilts = [], [], [], []
    for batch, estimate in zip(batches, predictions):
        if batch.y is None:
            continue
        use = batch.y >= 0
        actual.extend(batch.y[use])
        predicted.extend(estimate[use])
        angles = batch.trial.posture[batch.end[use]]
        inclines.extend(angles[:, 0])
        tilts.extend(angles[:, 1])
    a, p = np.array(actual), np.array(predicted)
    angles = np.column_stack((inclines, tilts))
    inside = posture.mask(angles)
    known = np.isfinite(angles).all(axis=1)
    result = {"in_pose": classification(a[inside], p[inside], ("other", "walking")),
              "out_of_pose": classification(a[known & ~inside], p[known & ~inside],
                                            ("other", "walking")),
              "pose_missing": int((~known).sum())}
    edges = (0, 30, 60, 90.001)
    for lo, hi in zip(edges[:-1], edges[1:]):
        use = inside & (angles[:, 0] >= lo) & (angles[:, 0] < hi)
        result[f"incline_{lo}_{int(hi)}"] = classification(a[use], p[use], ("other", "walking"))
    return result
