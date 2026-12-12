"""Offline learned augmentation of the archived dilation model."""

from dataclasses import dataclass
import pickle
import time

import numpy as np
from sklearn.ensemble import RandomForestClassifier
from sklearn.linear_model import LogisticRegression
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

from evaluate import EVENT_HOP, EVENT_WIDTH
from signals import HZ, forest_features, past_windows


@dataclass
class ContextWindows:
    trial: object
    end: np.ndarray
    x: np.ndarray
    omega: np.ndarray
    target: np.ndarray | None


def context_windows(trial, *, width=EVENT_WIDTH, minimum=8, padding="edge"):
    signals = np.concatenate((trial.signals, trial.gyro_vectors), axis=1)
    joint, end = past_windows(signals, width, EVENT_HOP, minimum=minimum)
    if padding == "rest":
        # Compute the available prefix length directly from the causal gap mask.
        ix = np.arange(len(signals))
        gaps = np.maximum.accumulate(np.where(np.isfinite(signals).all(axis=1), -1, ix))
        size = end - gaps[end]
        mask = np.arange(width)[None, :] < width - size[:, None]
        joint[mask] = 0
    target = None
    if trial.contacts is not None:
        event_time = trial.time[end]
        prior = np.searchsorted(trial.contacts, event_time, side="right")-1
        target = np.zeros(len(end), dtype=np.int64)
        if len(trial.contacts):
            target = ((prior >= 0) & (event_time-trial.contacts[prior] <= .10)).astype(np.int64)
    return ContextWindows(trial, end, np.ascontiguousarray(joint[:, :, :4]),
                          np.ascontiguousarray(joint[:, :, 4:]), target)


def revision4_features(x, omega):
    """Trailing-window counterparts of selected R4 cues; no R4 decisions used."""
    vertical, horizontal = x[:, :, 1], x[:, :, 2]
    centered = vertical - np.mean(vertical, axis=1, keepdims=True)
    upper = centered.max(axis=1)
    lower = -centered.min(axis=1)
    axis = (omega**2).mean(axis=1)
    energy = axis.sum(axis=1)
    vertical_energy = (vertical**2).mean(axis=1)
    horizontal_energy = (horizontal**2).mean(axis=1)
    acceleration = np.diff(omega, axis=1)*HZ
    jerk_rms = np.sqrt((acceleration**2).sum(axis=2).mean(axis=1))
    return np.column_stack((
        np.log1p(np.sqrt(energy)),
        axis.max(axis=1)/(energy+1e-6),
        np.log1p(jerk_rms),
        np.minimum(upper, lower)/(upper+lower+1e-6),
        vertical_energy/(vertical_energy+horizontal_energy+1e-6),
        np.max(abs(centered), axis=1)/(np.sqrt((centered**2).mean(axis=1))+1e-6),
        np.log1p(upper+lower),
    )).astype(np.float32)


def probability_logit(p):
    p = np.clip(p, 1e-5, 1-1e-5)
    return np.log(p/(1-p))


def select_negatives(model, batches, seed, *, limit=240):
    """Select high-scoring and uniform windows within each verified zero trial."""
    rng = np.random.default_rng(seed)
    indices = []
    for batch in batches:
        trial = batch.trial
        if trial.expected != 0 or trial.source != "manual" or trial.contacts is not None:
            raise ValueError(f"Unverified negative recording: {trial.key}")
        p = model.predict(batch.x)[:, 1]
        n = min(len(p), limit)
        hard = np.argsort(-p, kind="stable")[:n//2]
        remainder = np.setdiff1d(np.arange(len(p)), hard, assume_unique=True)
        random = rng.choice(remainder, n-len(hard), replace=False)
        indices.append(np.sort(np.r_[hard, random]))
    return indices


def context_reference(batch, ix):
    """Public walking intervals and step targets supervise the context head."""
    states = batch.trial.activity[batch.end[ix]]
    # Preserve onset events even if the public interval starts just afterward.
    return np.where(batch.target[ix] == 1, 0, np.where(states == 0, 1,
                    np.where(states == 1, 0, -1)))


class TransferModel:
    def __init__(self, backbone, strategy, secondary=None):
        self.backbone, self.strategy, self.secondary = backbone, strategy, secondary

    def predict(self, x, omega):
        if not len(x):
            return np.empty(0)
        base = self.backbone.predict(x)[:, 1]
        if self.secondary is None:
            return base
        if self.strategy == "r4_fusion":
            features = np.column_stack((probability_logit(base), revision4_features(x, omega)))
            return self.secondary.predict_proba(features)[:, 1]
        handling = self.secondary.predict_proba(forest_features(x))[:, 1]
        # A context score penalizes uncertain events. There is no walking gate.
        return base*(1-.70*handling)

    def profile(self, example, out):
        backbone = self.backbone.save(out/f"{self.strategy}_backbone.weights")
        auxiliary_bytes = auxiliary_payload = 0
        if self.secondary is not None:
            model_path = out/f"{self.strategy}_context.pkl"
            with model_path.open("wb") as handle:
                pickle.dump(self.secondary, handle, protocol=5)
            auxiliary_bytes = model_path.stat().st_size
            if isinstance(self.secondary, RandomForestClassifier):
                for est in self.secondary.estimators_:
                    state = est.tree_.__getstate__()
                    auxiliary_payload += state["nodes"].nbytes + state["values"].nbytes
            else:
                scale, classifier = self.secondary.steps
                auxiliary_payload = sum(v.nbytes for v in (
                    scale[1].mean_, scale[1].scale_, classifier[1].coef_, classifier[1].intercept_,
                ))
        sample = (example.x[:1], example.omega[:1])
        self.predict(*sample)
        times = []
        for _ in range(35):
            start = time.perf_counter_ns()
            self.predict(*sample)
            times.append((time.perf_counter_ns()-start)*1e-6)
        auxiliary_window = sample[1].nbytes if self.strategy == "r4_fusion" else 0
        return {
            "artifact_bytes": backbone["artifact_bytes"]+auxiliary_bytes,
            "model_payload_bytes": backbone["model_payload_bytes"]+auxiliary_payload,
            "input_window_bytes": sample[0].nbytes+auxiliary_window,
            "host_median_ms": float(np.median(times)),
            "host_p95_ms": float(np.percentile(times, 95)),
        }


def fit_auxiliary_models(base, train, training_ix, negatives, hard_ix, seed):
    pub = [(b, ix) for b, ix in zip(train, training_ix) if len(ix)]
    hard = [(b, ix) for b, ix in zip(negatives, hard_ix) if len(ix)]
    x = np.concatenate([b.x[ix] for b, ix in pub+hard])
    omega = np.concatenate([b.omega[ix] for b, ix in pub+hard])
    y = np.concatenate([b.target[ix] for b, ix in pub]+[np.zeros(len(ix), dtype=int) for _, ix in hard])
    context = np.concatenate([context_reference(b, ix) for b, ix in pub]
                             + [np.ones(len(ix), dtype=int) for _, ix in hard])
    usable = context >= 0
    x_context = forest_features(x[usable])
    rf = RandomForestClassifier(n_estimators=24, max_depth=5, min_samples_leaf=8,
                                class_weight="balanced_subsample", random_state=seed, n_jobs=1)
    logistic = make_pipeline(StandardScaler(), LogisticRegression(
        C=.3, class_weight="balanced", max_iter=500, random_state=seed))
    rf.fit(x_context, context[usable])
    logistic.fit(x_context, context[usable])
    hybrid = make_pipeline(StandardScaler(), LogisticRegression(
        C=.3, class_weight="balanced", max_iter=500, random_state=seed))
    event_features = np.column_stack((probability_logit(base.predict(x)[:, 1]),
                                     revision4_features(x, omega)))
    # Weight mined negatives so they are visible beside the larger public set.
    weights = np.r_[np.ones(sum(len(ix) for _, ix in pub)),
                    np.full(sum(len(ix) for _, ix in hard), 2.)]
    hybrid.fit(event_features, y, logisticregression__sample_weight=weights)
    return [
        TransferModel(base, "rf_context", rf),
        TransferModel(base, "learned_handling", logistic),
        TransferModel(base, "r4_fusion", hybrid),
    ]
