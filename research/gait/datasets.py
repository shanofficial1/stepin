"""Source-specific readers. No archives are extracted onto the filesystem."""

from pathlib import Path, PurePosixPath
from decimal import Decimal
import csv
import hashlib
import io
import itertools
import json
import re
import tarfile
import zipfile

import numpy as np

from signals import G, Trial, held, research_acquisition, resample, sorted_sensor


def sha256(path):
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def uci_archive(path, *, raw=False):
    """Read the official six-activity split, including nested UCI archives."""
    def read(archive):
        paths = archive.namelist()
        root = next((n.removesuffix("train/X_train.txt")
                     for n in paths if n.endswith("train/X_train.txt")), None)
        if root is None:
            name = next(n for n in paths if n.endswith("UCI HAR Dataset.zip"))
            with zipfile.ZipFile(io.BytesIO(archive.read(name))) as inner:
                return read(inner)

        def array(name, dtype=np.float32):
            return np.loadtxt(io.BytesIO(archive.read(root + name)), dtype=dtype)

        result = {}
        for group in ("train", "test"):
            base = f"{group}/Inertial Signals"
            total, linear, gyro = (
                np.stack([array(f"{base}/{signal}_{axis}_{group}.txt") for axis in "xyz"], axis=2)
                for signal in ("total_acc", "body_acc", "body_gyro")
            )
            x = np.stack((G*(np.linalg.norm(total, axis=2)-1),
                          G*np.linalg.norm(linear, axis=2),
                          np.linalg.norm(gyro, axis=2)), axis=2)
            y = array(f"{group}/y_{group}.txt", int) - 1
            subjects = array(f"{group}/subject_{group}.txt", int)
            result[group] = (array(f"{group}/X_{group}.txt"),
                             (total*G, gyro) if raw else x, y, subjects)
        return result

    with zipfile.ZipFile(path) as archive:
        result = read(archive)
    if set(result["train"][3]) & set(result["test"][3]):
        raise ValueError("UCI split shares participants")
    return result


def _archive_members(path, keep):
    """Yield selected files in archive order without trusting member paths."""
    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as archive:
            for name in sorted(archive.namelist()):
                if keep(name):
                    yield name, archive.read(name)
    else:
        with tarfile.open(path, mode="r|*") as archive:
            for member in archive:
                if member.isfile() and keep(member.name):
                    with archive.extractfile(member) as handle:
                        yield member.name, handle.read()


def _clock(value):
    hour, minute, second = value.strip().split(":")
    return 3600*int(hour) + 60*int(minute) + float(second)


def _clock_near(value, anchor):
    clock = _clock(value)
    return clock + 86400*round((anchor-clock)/86400)


def _rows(data, delimiter=","):
    records = csv.reader(io.StringIO(data.decode("utf-8-sig")), delimiter=delimiter)
    next(records, None)
    return [row for row in records if row]


_CITIUS_FILES = {"main_ACC", "main_GYRO", "GT", "GTBinary"}


def _nanoseconds(value):
    try:
        return int(value)
    except ValueError:
        # Some publisher traces print integer nanoseconds in scientific notation.
        return int(Decimal(value.strip()))


def citius_trials(path, *, handheld=True, research=False):
    """Use only main-phone signals and the combined two-leg reference."""
    def keep(name):
        parts = PurePosixPath(name).parts
        return ("DATA" in parts and
                (not handheld or "mobile_in_hand" in parts) and
                parts[-1].split("@")[-1].removesuffix(".csv") in _CITIUS_FILES)

    def key(entry):
        return str(PurePosixPath(entry[0]).parent)

    def from_group(parent, files):
        part = PurePosixPath(parent).parts
        data = {name.split("@")[-1].removesuffix(".csv"): value for name, value in files}
        if not _CITIUS_FILES <= data.keys():
            raise ValueError(f"Missing CiTIUS source files in {parent}: {_CITIUS_FILES-data.keys()}")
        acc_rows = _rows(data["main_ACC"])
        gyro_rows = _rows(data["main_GYRO"])
        acc_ns = np.array([_nanoseconds(row[1]) for row in acc_rows], dtype=np.int64)
        gyro_ns = np.array([_nanoseconds(row[1]) for row in gyro_rows], dtype=np.int64)
        acc = np.array([[float(v) for v in row[2:5]] for row in acc_rows])
        gyro = np.array([[float(v) for v in row[2:5]] for row in gyro_rows])
        base_ns = acc_ns[0]
        acc_time, gyro_time = (acc_ns-base_ns)*1e-9, (gyro_ns-base_ns)*1e-9
        # This bridge is used ONLY for annotations. Global logger clocks can
        # show arrival/batch delay. Input features retain the sensor clock.
        anchor = _clock(acc_rows[0][0])
        wall = np.array([_clock_near(row[0], anchor) for row in acc_rows])
        bridge = float(np.quantile(wall - acc_time, .10))
        origin, time, signals, angles, *motion = resample(
            (acc_time, acc), (gyro_time, gyro), include_motion=research,
        )
        gt = _rows(data["GT"])
        refs = np.unique([_clock_near(row[0], anchor)-bridge-origin for row in gt])
        # Tiny clock-edge offsets may move a labelled peak outside the capture.
        within = refs[(refs >= 0) & (refs <= time[-1])]
        binary = _rows(data["GTBinary"])
        bt, bv = sorted_sensor([_clock_near(row[0], anchor)-bridge-origin for row in binary],
                               [[int(row[1])] for row in binary])
        states = held(bt, bv, time, max_age=.22)[:, 0]
        dataset_index = part.index("DATA")
        # user IDs are shared across locations and venues.
        participant = part[dataset_index + 2]
        trial = Trial("/".join(part[dataset_index+1:]), participant,
                      part[dataset_index+3], time, signals, angles, states,
                      within, len(gt), "citius_leg_peak", model="Aquaris M5")
        if research:
            trial.linear_device, trial.up_device = motion
            trial.gyro_vectors, trial.acquisition = research_acquisition(
                origin, time, (acc_time, acc), (gyro_time, gyro),
                clock_error=wall-acc_time-bridge, orientation="causal_gyro_gravity",
            )
            trial.motion_digest = hashlib.sha256(data["main_ACC"]+data["main_GYRO"]).hexdigest()
        return trial

    for parent, files in itertools.groupby(_archive_members(path, keep), key):
        yield from_group(parent, files)


WAY_PROTOCOL = {
    "Stationary": 0, "Small shaking": 0, "Natural hand shivering": 0,
    "Gentle repeated shaking": 0, "Large shaking": 0, "X-axis rotation": 0,
    "Y-axis rotation": 0, "Z-axis rotation": 0, "Single step": 1, "Two steps": 2,
}


def way_trials(directories, *, research=False, gyro_gravity=False):
    seen = set()
    for directory, protocol in directories:
        for path in sorted(directory.glob("*.jsonl")):
            digest = sha256(path)
            if digest in seen:
                continue
            seen.add(digest)
            with path.open(encoding="utf-8-sig") as handle:
                meta = json.loads(next(handle))
                footer = {}
                chunk = {key: ([], []) for key in ("accelerometer", "gyroscope", "rotationVector")}
                arrival_lags = []
                for line in handle:
                    row = json.loads(line)
                    if isinstance(row, dict):
                        footer = row.get("stepAnalysis", footer)
                    elif row[0] in chunk:
                        offset = 4 if meta["schemaVersion"] == 2 else 2
                        size = 4 if row[0] == "rotationVector" else 3
                        if len(row) >= offset + size:
                            times, values = chunk[row[0]]
                            times.append((row[1]-meta["startNanos"])*1e-9)
                            values.append(row[offset:offset+size])
                            if research and row[0] == "accelerometer" and offset == 4 and row[2] is not None:
                                arrival_lags.append((row[2]-row[1])*1e-9)
                series = {name: (times, np.asarray(values).reshape((-1, width)))
                          for (name, (times, values)), width in zip(chunk.items(), (3, 3, 4))}
                rotation = None if gyro_gravity or not series["rotationVector"][0] else series["rotationVector"]
                origin, time, roll, angles, *motion = resample(
                    series["accelerometer"], series["gyroscope"], rotation, include_motion=research)
                expected = meta.get("actualSteps")
                source = "manual" if expected is not None else "unknown"
                label = meta["label"]
                if expected is None and protocol:
                    expected = WAY_PROTOCOL.get(label)
                    source = "protocol" if expected is not None else "unknown"
                marks = footer.get("groundTruthFootfallNanos", [])
                contacts = np.array([(stamp-meta["startNanos"])*1e-9-origin for stamp in marks])
                annotation_complete = bool(len(contacts)) and len(contacts) == expected
                trial = Trial(path.name, "unidentified-WAY", "handheld", time+origin, roll, angles,
                              contacts=contacts+origin if annotation_complete else None,
                              expected=expected, source=source, label=label,
                              model=meta["device"].get("model", "unknown"))
                if research:
                    trial.linear_device, trial.up_device = motion
                    trial.gyro_vectors, trial.acquisition = research_acquisition(
                        origin, time, series["accelerometer"], series["gyroscope"],
                        clock_error=np.asarray(arrival_lags),
                        orientation="android_rotation_vector" if rotation is not None else "causal_gyro_gravity",
                    )
                    # Exclude label/footer/batch transport, keep the physical samples.
                    motion = hashlib.sha256()
                    for name in chunk:
                        t, x = series[name]
                        motion.update(name.encode("ascii"))
                        motion.update((np.rint(np.asarray(t)*1e9).astype("<i8")
                                       + meta["startNanos"]).tobytes())
                        motion.update(np.asarray(x, dtype="<f8").tobytes())
                    trial.motion_digest = motion.hexdigest()
                yield trial, digest, meta, footer


_CAMBRIDGE_SENSOR = np.dtype([("time", ">i8"), ("sensor", "u1"),
                              ("values", ">f4", (3,))])
_CAMBRIDGE_NAME = re.compile(r"(?P<key>p\d+\.\d+)_[^_]+_[^_]+_[^_]+_(?P<place>.+)\.(?:dat|out|txt)$")


def cambridge_trials(path, reference_manifest=None, *, research=False):
    """Read UbiComp'13 trace records and the annotated walking intervals.

    Optional CSV counts or independently verified contacts are supplied via a
    JSON object keyed by the exact archive basename, with expected (integer)
    or contacts_s (list of seconds relative to the first acceleration packet).
    """
    extra = json.loads(reference_manifest.read_text(encoding="utf-8")) if reference_manifest else {}
    members = _archive_members(path, lambda name: name.endswith("groundtruth_WD.txt")
                               or _CAMBRIDGE_NAME.match(PurePosixPath(name).name))
    annotations = {}
    records = []
    for name, data in members:
        base = PurePosixPath(name).name
        if base == "groundtruth_WD.txt":
            for line in data.decode("utf-8-sig").splitlines():
                entry = re.match(r"^(p\d+\.\d+)\s+(\S.*?)\s{2,}(\d+)\s+(\d+)", line)
                if entry:
                    key, place, start, end = entry.groups()
                    annotations[key, place.strip().replace("_", " ")] = int(start), int(end)
        else:
            records.append((base, data))
    if not annotations or not records:
        raise ValueError("Cambridge archive needs the original sensor files and groundtruth_WD.txt")

    for name, data in records:
        info = _CAMBRIDGE_NAME.fullmatch(name)
        position = info["place"].replace("_", " ")
        run = info["key"]
        if (run, position) not in annotations:
            continue
        if name.endswith(".out"):
            rows = np.frombuffer(data, dtype=_CAMBRIDGE_SENSOR)
            stamp, sensor, value = rows["time"], rows["sensor"], rows["values"]
        else:
            rows = np.loadtxt(io.BytesIO(data))
            stamp, sensor, value = rows[:, 0].astype(np.int64), rows[:, 1], rows[:, 2:5]
        acc_mask, gyro_mask = sensor == 1, sensor == 2
        acc_time, gyro_time = stamp[acc_mask], stamp[gyro_mask]
        base = acc_time[0]
        acc_time, gyro_time = (acc_time-base)*1e-9, (gyro_time-base)*1e-9
        acc = value[acc_mask]
        # Some exports are in g. Resolve units from the initial quiet second.
        if np.median(np.linalg.norm(acc[acc_time < 1], axis=1)) < 3:
            acc = acc * G
        origin, time, signals, angles = resample((acc_time, acc), (gyro_time, value[gyro_mask]))
        start, stop = annotations[run, position]
        if not 0 <= start < stop <= len(acc_time):
            raise ValueError(f"Invalid Cambridge walking bounds in {name}")
        states = ((time+origin >= acc_time[start]) & (time+origin <= acc_time[stop-1])).astype(float)
        meta = extra.get(name, {})
        marks = np.asarray(meta["contacts_s"], dtype=float)-origin if "contacts_s" in meta else None
        trial = Trial(name, run.split(".")[0], position, time, signals, angles, states,
                      marks, meta.get("expected"), "cambridge", model="Cambridge archive")
        if research:
            trial.gyro_vectors, trial.acquisition = research_acquisition(
                origin, time, (acc_time, acc), (gyro_time, value[gyro_mask]),
                clock_error=np.empty(0), orientation="causal_gyro_gravity",
            )
            trial.motion_digest = hashlib.sha256(data).hexdigest()
        yield trial
