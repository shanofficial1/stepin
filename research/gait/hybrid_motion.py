"""Causal motion features and training-only combinations of recorded signals."""

from dataclasses import dataclass
from pathlib import Path

import numpy as np

from datasets import uci_archive
from evaluate import EVENT_HOP, EVENT_WIDTH
from signals import G, HZ, Trial, estimate_up, past_windows, resample
from transfer_models import revision4_features


@dataclass
class MotionWindows:
    trial: Trial
    ends: np.ndarray
    # linear device XYZ, world-up XYZ in device coordinates, gyro XYZ.
    motion: np.ndarray
    has_gyro: np.ndarray


def motion_windows(trial, *, minimum=8):
    data = np.column_stack((trial.linear_device, trial.up_device, trial.gyro_vectors))
    windows, ends = past_windows(data, EVENT_WIDTH, EVENT_HOP, minimum=minimum)
    gyro = trial.acquisition.get("gyro_available", True) if trial.acquisition else True
    return MotionWindows(trial, ends, windows, np.full(len(ends), gyro))


def channels(motion):
    a, u, w = np.split(motion, 3, axis=-1)
    vertical = (a*u).sum(axis=-1)
    horizontal = np.sqrt(np.maximum(0, (a*a).sum(axis=-1)-vertical**2))
    total = np.sqrt(np.maximum(0, (G+vertical)**2+horizontal**2))
    return np.stack((total-G, vertical, horizontal, np.linalg.norm(w, axis=-1)), axis=-1)


def _cross_matrix(vec):
    x, y, z = np.moveaxis(vec, -1, 0)
    zero = np.zeros_like(x)
    return np.stack((zero, -z, y, z, zero, -x, -y, x, zero), axis=-1).reshape(*x.shape, 3, 3)


def wrist_residual(motion):
    """Fit an R4-style wrist lever on the earlier samples and test the tail.

    Inputs are SI units. Tail samples contribute to residual evidence but do
    not fit their own motion. No chronological samples after the window enter.
    """
    linear, _, omega = np.split(motion, 3, axis=-1)
    alpha = np.diff(omega, axis=1, prepend=omega[:, :1])*HZ
    skew = _cross_matrix(omega)
    design = _cross_matrix(alpha) + skew @ skew
    split = motion.shape[1]*3//4
    train = design[:, 1:split]
    measured = linear[:, 1:split]
    x = (train-train.mean(axis=1, keepdims=True)).reshape(len(motion), -1, 3)
    y = (measured-measured.mean(axis=1, keepdims=True)).reshape(len(motion), -1, 1)
    transposed = x.transpose(0, 2, 1)
    gram = transposed @ x
    ridge = .06*np.trace(gram, axis1=1, axis2=2) + 1e-4
    lever = np.linalg.solve(gram+ridge[:, None, None]*np.eye(3), transposed@y)
    length = np.linalg.norm(lever, axis=1, keepdims=True)
    lever *= np.minimum(1., .25/np.maximum(length, 1e-6))
    predicted = (design[:, split:] @ lever[:, None]).squeeze(-1)
    return linear[:, split:] - predicted, predicted


def physical_features(motion, has_gyro):
    """Shape, independent-translation and frequency cues at one causal endpoint."""
    x = channels(motion)
    _, up, omega = np.split(motion, 3, axis=-1)
    residual, wrist = wrist_residual(motion)
    tail_vertical = (residual*up[:, -residual.shape[1]:]).sum(axis=-1)
    r = np.sqrt((residual**2).sum(axis=-1).mean(axis=-1))
    g = np.sqrt((wrist**2).sum(axis=-1).mean(axis=-1))
    v = np.sqrt((tail_vertical**2).mean(axis=-1))
    inputs = x[:, :, [1, 3]]
    centered = inputs-inputs.mean(axis=1, keepdims=True)
    tapered = centered * np.hanning(centered.shape[1])[None, :, None]
    spectrum = np.abs(np.fft.rfft(tapered, axis=1))**2
    freq = np.fft.rfftfreq(centered.shape[1], d=1/HZ)
    motion_band = freq >= 1
    fast = (freq >= 3) & (freq <= 10)
    band_ratio = spectrum[:, fast].sum(axis=1)/(1e-6+spectrum[:, motion_band].sum(axis=1))
    c0, c1 = centered.transpose(2, 0, 1)
    coupling = np.abs((c0*c1).sum(axis=1))/np.sqrt((c0*c0).sum(axis=1)*(c1*c1).sum(axis=1)+1e-6)
    # A missing gyro leaves uncorrected translation and explicit missingness.
    aux = np.column_stack((revision4_features(x, omega), np.log1p(r), np.log1p(v),
                           np.log1p(g), band_ratio, coupling, has_gyro))
    return x.astype(np.float32), aux.astype(np.float32)


def rotate_between(vector, source_up, target_up):
    """Minimal rotation with a deterministic half-turn at the antipode."""
    cross = np.cross(source_up, target_up)
    d = (source_up*target_up).sum(axis=-1, keepdims=True)
    v1 = np.cross(cross, vector)
    rotated = vector+v1+np.cross(cross, v1)/np.maximum(1+d, 1e-5)
    axis = np.cross(source_up, np.eye(3)[np.argmin(np.abs(source_up), axis=-1)])
    axis /= np.maximum(np.linalg.norm(axis, axis=-1, keepdims=True), 1e-6)
    half_turn = 2*(axis*vector).sum(axis=-1, keepdims=True)*axis-vector
    return np.where(d < -.9999, half_turn, rotated)


def mixed_training_motion(body, handling, body_gain, handling_gain):
    body_a, body_up, _ = np.split(body, 3, axis=-1)
    wrist_a, wrist_up, wrist_gyro = np.split(handling, 3, axis=-1)
    translated = rotate_between(body_a, body_up, wrist_up)
    combined = body_gain*translated + handling_gain*wrist_a
    return np.concatenate((combined, wrist_up, wrist_gyro), axis=-1).astype(np.float32)


def event_targets(trial, ends):
    """Labels come from timestamped references; explicit zero trials are negative."""
    if trial.contacts is None:
        if trial.source == "manual" and trial.expected == 0:
            return np.zeros(len(ends))
        return np.full(len(ends), -1.)
    if not len(trial.contacts):
        return np.zeros(len(ends))
    timestamps = trial.time[ends]
    ix = np.searchsorted(trial.contacts, timestamps, side="right")-1
    return ((ix >= 0) & (timestamps-trial.contacts[ix] <= .10)).astype(float)


def uci_activity(path, group, maximum, seed):
    """Trailing windows with activity labels only on the official UCI split."""
    _, (acc, gyro), labels, people = uci_archive(path, raw=True)[group]
    chosen = np.random.default_rng(seed).choice(len(labels), min(maximum, len(labels)), replace=False)
    acc, gyro = acc[chosen], gyro[chosen]
    up = np.stack([estimate_up(a, w) for a, w in zip(acc, gyro)]).astype(np.float32)
    motion = np.concatenate((acc-G*up, up, gyro), axis=2)[:, -EVENT_WIDTH:]
    y = np.full((len(chosen), 3), -1, dtype=np.float32)
    y[:, 1] = labels[chosen] < 3
    return motion, y, sorted(set(people[chosen].tolist()))


def oxford_handheld(folder: Path):
    """Independent shoe-reference transitions on the publisher's phone clock."""
    for path in sorted(folder.glob("user*_hand_*.csv")):
        table = np.loadtxt(path, delimiter=",")
        if table.ndim != 2 or table.shape[1] != 7 or not np.isfinite(table).all():
            raise ValueError(f"Unexpected Oxford trace: {path.name}")
        t = (table[:, 0]-table[0, 0])*1e-9
        increments = np.diff(table[:, 5])
        if not np.isin(increments, [0, 1]).all():
            raise ValueError(f"Oxford contact transitions are ambiguous: {path.name}")
        # Column six is the shoe-device running counter, sampled on the same
        # phone timeline. Transitions carry timestamp information from the source.
        stamps = t[1:][increments == 1]
        acc = table[:, 1:4]
        # Initial timestamped rows can cover the logger filter's zero start.
        valid = np.flatnonzero(np.linalg.norm(acc, axis=1) > G*.4)
        if not len(valid):
            raise ValueError(f"No Oxford acceleration: {path.name}")
        f = valid[0]
        origin, times, x, posture, linear, up = resample(
            (t[f:], acc[f:]), (t[f:], np.full_like(acc[f:], np.nan)), include_motion=True,
        )
        t_grid = times+origin
        refs = stamps[(stamps >= t_grid[0]) & (stamps <= t_grid[-1])]
        yield Trial(path.name, path.name.split("_")[0], "mobile_in_hand", t_grid, x, posture,
                    contacts=refs, expected=len(refs), source="oxford_shoe_transition",
                    label="handheld walk", model="Samsung S6",
                    gyro_vectors=np.zeros((len(times), 3), dtype=np.float32),
                    linear_device=linear, up_device=up, acquisition={"gyro_available": False})
