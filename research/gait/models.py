"""Shared model API and reportable host inference measurements."""

import pickle
import time

import numpy as np
import psutil
from sklearn.ensemble import RandomForestClassifier

from signals import forest_features


class ForestModel:
    def __init__(self, seed, *, full=False):
        self.full = full
        self.forest = RandomForestClassifier(
            n_estimators=180 if full else 96, max_depth=None if full else 12,
            min_samples_leaf=1 if full else 5, class_weight="balanced_subsample",
            n_jobs=4, random_state=seed,
        )

    def train(self, x, y, _validation=None, _epochs=None):
        self.forest.fit(x if self.full else forest_features(x), y)
        self.forest.n_jobs = 1
        return self

    def predict(self, x):
        return self.forest.predict_proba(x if self.full else forest_features(x))

    def save(self, path):
        with path.open("wb") as file:
            pickle.dump(self.forest, file, protocol=5)
        states = [estimator.tree_.__getstate__() for estimator in self.forest.estimators_]
        return {
            "artifact_bytes": path.stat().st_size,
            "tree_nodes": sum(state["node_count"] for state in states),
            "model_payload_bytes": sum(state["nodes"].nbytes + state["values"].nbytes
                                       for state in states),
        }


def make_model(variant, seed, channels, classes, *, event=False):
    if variant in ("forest", "forest561"):
        return ForestModel(seed, full=variant == "forest561")
    from neural import NeuralModel
    return NeuralModel(channels, classes, variant, event, seed)


def host_profile(model, example, artifact):
    if not len(example):
        return model.save(artifact)
    # Include forest feature extraction and neural normalization in the timer.
    model.predict(example[:1])
    process = psutil.Process()
    base = process.memory_info().rss
    sizes, latency = [], []
    for index in range(45):
        row = index % len(example)
        start = time.perf_counter_ns()
        model.predict(example[row:row+1])
        latency.append((time.perf_counter_ns()-start)/1e6)
        sizes.append(process.memory_info().rss)
    return {
        **model.save(artifact),
        "input_window_bytes": int(example[0].nbytes),
        "inference_median_ms": float(np.median(latency)),
        "inference_p95_ms": float(np.percentile(latency, 95)),
        "inference_host_rss_after_warmup_bytes": base,
        "inference_host_sampled_rss_delta_bytes": max(0, max(sizes)-base),
    }
