"""Causal feature extraction shared by all continuous recordings."""

from dataclasses import dataclass
import math

import numpy as np


HZ = 50
G = 9.80665
CHANNELS = ("specific_norm_minus_g", "vertical_linear", "horizontal_linear", "gyro_norm")


@dataclass(frozen=True)
class Posture:
    minimum_incline: float = 0.0
    maximum_incline: float = 90.0
    maximum_side_tilt: float = 35.0

    def __post_init__(self):
        if not (0 <= self.minimum_incline <= self.maximum_incline <= 90
                and 0 <= self.maximum_side_tilt <= 90):
            raise ValueError("Invalid posture bounds in degrees")

    def mask(self, angles):
        return (np.isfinite(angles).all(axis=1)
                & (angles[:, 0] >= self.minimum_incline)
                & (angles[:, 0] <= self.maximum_incline)
                & (np.abs(angles[:, 1]) <= self.maximum_side_tilt))


@dataclass
class Trial:
    key: str
    participant: str
    placement: str
    time: np.ndarray
    signals: np.ndarray
    posture: np.ndarray
    # References are intentionally excluded from signal extraction.
    activity: np.ndarray | None = None
    contacts: np.ndarray | None = None
    expected: int | None = None
    source: str = "unknown"
    label: str = ""
    model: str = ""
    # Optional research-only metadata. The original predictor still sees signals.
    gyro_vectors: np.ndarray | None = None
    linear_device: np.ndarray | None = None
    up_device: np.ndarray | None = None
    acquisition: dict | None = None
    motion_digest: str | None = None


def timing_statistics(stamps):
    """Measure cadence and clock gaps before resampling."""
    stamps = np.asarray(stamps, dtype=np.float64)
    deltas = np.diff(np.sort(stamps))
    positive = deltas[deltas > 0]
    return {
        "samples": len(stamps),
        "duplicates": int((deltas == 0).sum()),
        "nonincreasing_in_file_order": int((np.diff(stamps) <= 0).sum()),
        "median_hz": float(1/np.median(positive)) if len(positive) else None,
        "p95_gap_ms": float(np.percentile(positive, 95)*1e3) if len(positive) else None,
    }


def research_acquisition(origin, grid, acc, gyro, *, clock_error, orientation):
    """Collect diagnostics and preserve gyro vectors independently of model inputs."""
    acc_time, acc_values = sorted_sensor(*acc)
    gyro_time, gyro_values = sorted_sensor(*gyro)
    aligned_gyro = held(gyro_time-origin, gyro_values, grid, max_age=.08).astype(np.float32)
    ix = np.searchsorted(gyro_time-origin, grid, side="right") - 1
    age = (grid[ix >= 0] - (gyro_time-origin)[ix[ix >= 0]]) if len(gyro_time) else np.empty(0)
    positions = np.searchsorted(acc_time-origin, grid, side="right") - 1
    acc_age = grid[positions >= 0] - (acc_time-origin)[positions[positions >= 0]]
    percentile = lambda values, p: float(np.percentile(values, p)) if len(values) else None
    return aligned_gyro, {
        "acc": timing_statistics(acc[0]),
        "gyro": timing_statistics(gyro[0]),
        "sensor_clock_residual_p95_ms": percentile(np.abs(clock_error)*1e3, 95),
        "gyro_hold_age_p95_ms": percentile(age*1e3, 95),
        "acc_hold_age_p95_ms": percentile(acc_age*1e3, 95),
        "acc_norm_median_m_s2": percentile(np.linalg.norm(acc_values, axis=1), 50),
        "gyro_norm_median_rad_s": percentile(np.linalg.norm(gyro_values, axis=1), 50),
        "orientation_source": orientation,
    }


def sorted_sensor(time, values):
    time, values = np.asarray(time, dtype=np.float64), np.asarray(values)
    if len(time) != len(values) or values.ndim != 2:
        raise ValueError("Invalid sensor vectors")
    finite = np.isfinite(time) & np.isfinite(values).all(axis=1)
    ix = np.argsort(time[finite], kind="stable")
    stamps, vectors = time[finite][ix], values[finite][ix]
    unique = np.r_[True, np.diff(stamps) > 0] if len(stamps) else np.array([], dtype=bool)
    return stamps[unique], vectors[unique]


def held(sample_time, values, target_time, max_age):
    """Zero-order hold with a freshness limit. No interpolation across time."""
    shape = (len(target_time), *values.shape[1:])
    result = np.full(shape, np.nan, dtype=np.float64)
    if len(sample_time):
        ix = np.searchsorted(sample_time, target_time, side="right") - 1
        use = (ix >= 0) & (target_time - sample_time[ix] <= max_age + 1e-8)
        result[use] = values[ix[use]]
    return result


def quaternion_up(quaternion):
    """World up represented in Android device axes from normalized XYZW."""
    q = np.asarray(quaternion, dtype=np.float64)
    norm = np.linalg.norm(q, axis=1, keepdims=True)
    safe = np.where(norm > 1e-6, norm, np.nan)
    x, y, z, w = (q / safe).T
    return np.column_stack((2 * (x*z - y*w), 2 * (y*z + x*w), 1 - 2 * (x*x + y*y)))


def estimate_up(acceleration, gyro, rate=HZ):
    """Yaw-free tilt estimate using inverse gyro rotation and slow gravity correction.

    Rodrigues rotation applies the same incremental rotation as the unit
    quaternion with axis -omega and angle |omega| dt. Gravity supplies no yaw.
    """
    output = np.full_like(acceleration, np.nan, dtype=np.float64)
    dt = 1 / rate
    up = None
    for i, (a, omega) in enumerate(zip(acceleration, gyro)):
        ax, ay, az = a
        magnitude = math.sqrt(ax*ax + ay*ay + az*az)
        if not math.isfinite(magnitude):
            up = None
            continue
        if up is None:
            if magnitude > G * .4:
                up = ax/magnitude, ay/magnitude, az/magnitude
                output[i] = up
            continue
        x, y, z = up
        wx, wy, wz = omega
        speed = math.sqrt(wx*wx + wy*wy + wz*wz)
        if math.isfinite(speed) and 1e-6 < speed < 40:
            kx, ky, kz = -wx/speed, -wy/speed, -wz/speed
            sine, cosine = math.sin(speed*dt), math.cos(speed*dt)
            along = (kx*x + ky*y + kz*z) * (1-cosine)
            x, y, z = (
                x*cosine + sine*(ky*z-kz*y) + kx*along,
                y*cosine + sine*(kz*x-kx*z) + ky*along,
                z*cosine + sine*(kx*y-ky*x) + kz*along,
            )
        if G*.8 <= magnitude <= G*1.2:
            correction = (1-math.exp(-dt/.85)) * (1-abs(magnitude-G)/(.2*G))
            ax, ay, az = ax/magnitude, ay/magnitude, az/magnitude
            x += correction*(ax-x)
            y += correction*(ay-y)
            z += correction*(az-z)
        length = math.sqrt(x*x + y*y + z*z)
        up = x/length, y/length, z/length
        output[i] = up
    return output


def aligned_motion(acc, gyro, quaternion=None):
    """Causal 50 Hz join in SI units, with device-frame world up."""
    stamp, a = sorted_sensor(*acc)
    if len(stamp) < 2:
        raise ValueError("A trial needs at least two accelerometer samples")
    origin = stamp[0]
    time = np.arange(int((stamp[-1] - origin) * HZ) + 1) / HZ
    a = held(stamp-origin, a, time, max_age=.08)
    stamps, values = sorted_sensor(*gyro)
    omega = held(stamps-origin, values, time, max_age=.08)
    if quaternion is None:
        up = estimate_up(a, omega)
    else:
        stamps, values = sorted_sensor(*quaternion)
        up = quaternion_up(held(stamps-origin, values, time, max_age=.10))
    return origin, time, a, omega, up


def resample(acc, gyro, quaternion=None, *, include_motion=False):
    """Map a complete trial to a 50 Hz grid on its own clock."""
    origin, time, a, omega, up = aligned_motion(acc, gyro, quaternion)
    vertical = np.sum(a * up, axis=1) - G
    horizontal = np.sqrt(np.maximum(0, np.sum(a*a, axis=1) - (vertical + G)**2))
    signals = np.column_stack((np.linalg.norm(a, axis=1)-G, vertical, horizontal,
                               np.linalg.norm(omega, axis=1))).astype(np.float32)
    angles = np.degrees(np.column_stack((np.arccos(np.clip(abs(up[:, 2]), 0, 1)),
                                        np.arcsin(np.clip(up[:, 0], -1, 1)))))
    result = origin, time, signals, angles.astype(np.float32)
    if include_motion:
        return (*result, (a-G*up).astype(np.float32), up.astype(np.float32))
    return result


def past_windows(signals, width, hop, *, minimum=None):
    """Emit only trailing windows; re-prime on missing data instead of bridging."""
    if width <= 0 or hop <= 0 or (minimum is not None and not 1 <= minimum <= width):
        raise ValueError("Invalid window sizes")
    minimum = width if minimum is None else minimum
    if not len(signals):
        return np.empty((0, width, signals.shape[1]), dtype=signals.dtype), np.empty(0, dtype=int)
    finite = np.isfinite(signals).all(axis=1)
    index = np.arange(len(signals))
    last_gap = np.maximum.accumulate(np.where(finite, -1, index))
    origin = last_gap + 1
    ends = index[(index % hop == 0) & (index - origin + 1 >= minimum)]
    start = ends[:, None] - np.arange(width - 1, -1, -1)
    start = np.maximum(start, origin[ends, None])
    return signals[start], ends


def forest_features(windows):
    """Thirteen temporal, spectral and variability features per channel."""
    mean = windows.mean(axis=1)
    std = windows.std(axis=1)
    median = np.median(windows, axis=1)
    centered = windows - mean[:, None, :]
    deltas = np.diff(windows, axis=1)
    power = abs(np.fft.rfft(centered * np.hanning(windows.shape[1])[None, :, None], axis=1))**2
    power[:, 0] = 0
    normalizer = power.sum(axis=1)
    freq = np.fft.rfftfreq(windows.shape[1], d=1/HZ)
    peak = freq[np.argmax(power, axis=1)]
    band = (freq >= .7) & (freq <= 3.5)
    lag = min(15, windows.shape[1]//3)
    prior, later = centered[:, :-lag], centered[:, lag:]
    correlation = (prior * later).sum(axis=1) / (
        np.sqrt((prior**2).sum(axis=1) * (later**2).sum(axis=1)) + 1e-9)
    q25, q75 = np.percentile(windows, [25, 75], axis=1)
    tail = windows[:, -max(1, windows.shape[1]//5):]
    return np.concatenate((
        mean, std, np.sqrt((windows**2).mean(axis=1)), windows.min(axis=1),
        windows.max(axis=1), median, q75-q25, abs(deltas).mean(axis=1),
        np.sqrt((deltas**2).mean(axis=1)), peak,
        power[:, band, :].sum(axis=1)/(normalizer+1e-9), correlation,
        tail.mean(axis=1)-mean,
    ), axis=1).astype(np.float32)
