import json
from pathlib import Path
import tempfile
import unittest
import zipfile

import numpy as np

from datasets import cambridge_trials, citius_trials, way_trials
from evaluate import decode, match_events, participant_split, task_windows
from hybrid_motion import (channels, event_targets, motion_windows, oxford_handheld,
                           rotate_between, wrist_residual)
from multitask_model import MotionRing
from run_multitask import soft_posture
from run_transfer import one_reference_excerpts, pose_coverage, score_batches, way_split
from signals import G, Posture, Trial, held, past_windows, quaternion_up, resample
from transfer_models import context_windows, revision4_features


class PipelineTests(unittest.TestCase):
    def test_causal_join_and_gap(self):
        stamps = np.array([.01, .03, .08])
        probes = np.array([0, .02, .035, .06, .09])
        values = held(stamps, np.array([2, 3, 8]), probes, max_age=.02)
        np.testing.assert_equal(values, [np.nan, 2, 3, np.nan, 8])
        x, index = past_windows(np.array([[0.], [1.], [np.nan], [3.], [4.], [5.]]),
                                3, 1, minimum=2)
        np.testing.assert_equal(index, [1, 4, 5])
        np.testing.assert_equal(x[:, :, 0], [[0, 0, 1], [3, 3, 4], [3, 4, 5]])

    def test_future_samples_cannot_change_current_features(self):
        t = np.arange(160)*.02
        a = np.tile([0., 0., G], (len(t), 1))
        w = np.tile([.03, .04, 0], (len(t), 1))
        _, _, original, _ = resample((t, a), (t, w))
        a[85:] *= -1
        w[85:] *= 9
        _, _, perturbed, _ = resample((t, a), (t, w))
        np.testing.assert_array_equal(original[:85], perturbed[:85])

    def test_quaternion_posture_uses_gravity_relative_axes(self):
        pitch = np.pi/4
        q = np.array([[0, np.sin(pitch/2), 0, np.cos(pitch/2)]])
        np.testing.assert_allclose(quaternion_up(q), [[-np.sqrt(.5), 0, np.sqrt(.5)]])
        valid = Posture().mask(np.array([[0, 0], [90, -35], [90, 35], [45, 36], [np.nan, 0]]))
        np.testing.assert_equal(valid, [True, True, True, False, False])
        with self.assertRaises(ValueError):
            Posture(60, 45)

    def test_participant_and_trials_disjoint(self):
        trials = [Trial(f"{person}/{run}", str(person), "", np.arange(3), np.empty((3, 4)),
                        np.empty((3, 2))) for person in range(12) for run in range(3)]
        split = participant_split(trials, 24)
        participants = [{r.participant for r in group} for group in split.values()]
        self.assertEqual(sum(len(group) for group in participants), 12)
        self.assertEqual(len(set.union(*participants)), 12)
        with self.assertRaises(ValueError):
            participant_split([*trials, trials[0]], 24)

    def test_duplicate_contact_matches_and_isolated_decisions(self):
        tp, fp, fn, latency = match_events([1, 2], [1.02, 1.07, 2.10], [1.05, 1.08, 2.15])
        self.assertEqual((tp, fp, fn), (2, 1, 0))
        np.testing.assert_allclose(latency, [.05, .15])
        np.testing.assert_equal(decode([.02, .10, .12, .48, .50], [.1, .9, .95, .1, .9], .7),
                                [.10, .50])

    def test_citius_uses_combined_leg_labels_and_monotonic_samples(self):
        parent = "DATA/building1/user9/mobile_in_hand/session"
        times = ["10:30:00.000", "10:30:00.020", "10:30:00.040", "10:30:00.060"]
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)/"test.zip"
            with zipfile.ZipFile(path, "w") as archive:
                sensor = "\n".join(f"{clock},{1000000000+i*20000000},0,0,9.8,9.8"
                                   for i, clock in enumerate(times))
                gyro = "\n".join(f"{clock},{1000000000+i*20000000:.8e},0,0,0,0"
                                 for i, clock in enumerate(times))
                binary = "\n".join(f"{clock},{int(i>0)}" for i, clock in enumerate(times))
                for field, payload in {
                    "main_ACC": "time,local,x,y,z,m\n"+sensor,
                    "main_GYRO": "time,local,x,y,z,m\n"+gyro,
                    "GTBinary": "time,state\n"+binary,
                    "GT": "peak,acc,valley,accv\n10:30:00.020,12,10:30:00.040,8",
                    "main_GT": "peak,acc,valley,accv\n10:30:00.050,12,10:30:00.060,8",
                }.items():
                    archive.writestr(f"{parent}/session@{field}.csv", payload)
            trial, = citius_trials(path)
            self.assertEqual((trial.participant, trial.expected), ("user9", 1))
            np.testing.assert_allclose(trial.contacts, [.02], atol=1e-8)
            self.assertEqual(trial.activity[-1], 1)

    def test_cambridge_text_layout_maps_annotated_acceleration_indices(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)/"cambridge.zip"
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("groundtruth_WD.txt", "p1.1 handheld     2 9\n")
                readings = "\n".join(f"{i*20000000} {sensor} 0 0 {9.81 if sensor==1 else 0}"
                                     for i in range(10) for sensor in (1, 2))
                archive.writestr("p1.1_f_28_165_handheld.dat", readings)
            trial, = cambridge_trials(path)
            self.assertEqual(trial.participant, "p1")
            self.assertIsNone(trial.contacts)
            self.assertIsNone(trial.expected)
            np.testing.assert_equal(trial.activity, [0, 0, 1, 1, 1, 1, 1, 1, 1, 0])

    def test_way_zero_and_unknown_and_exact_duplicate(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            header = {"schemaVersion": 2, "startNanos": 1, "endNanos": 20000001,
                      "actualSteps": 0, "label": "Stationary", "device": {}}
            two = [["accelerometer", stamp, None, None, 0, 0, 9.81] for stamp in (1, 20000001)]
            payload = "".join(json.dumps(row)+"\n" for row in [header, *two])
            (root/"actual.jsonl").write_text(payload, encoding="utf-8")
            (root/"copy.jsonl").write_text(payload, encoding="utf-8")
            header["actualSteps"] = None
            (root/"unknown.jsonl").write_text("".join(json.dumps(row)+"\n"
                                                   for row in [header, *two]), encoding="utf-8")
            results = list(way_trials([(root, False)]))
            self.assertEqual([trial.expected for trial, *_ in results], [0, None])
            # Class labels and counts cannot supply supervised event timestamps.
            self.assertIsNone(task_windows(results[0][0], event=True).y)

    def test_transfer_keeps_recording_groups_and_rejects_reexports(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            old, new = root/"old", root/"new"
            old.mkdir()
            new.mkdir()

            def write(folder, name, value, label="Stationary"):
                header = {"schemaVersion": 2, "startNanos": 1, "endNanos": 40000001,
                          "actualSteps": 0, "label": label, "device": {}}
                samples = [["accelerometer", t, None, None, 0, 0, value]
                           for t in (1, 20000001, 40000001)]
                (folder/name).write_text("".join(json.dumps(x)+"\n" for x in [header, *samples]),
                                         encoding="utf-8")

            write(old, "known.jsonl", 9.8)
            write(new, "heldout.jsonl", 9.81)
            candidates, test = way_split([(old, False), (new, True)])
            self.assertEqual([t.key for t in candidates], ["known.jsonl"])
            self.assertEqual([t.key for t in test], ["heldout.jsonl"])
            write(new, "reexport.jsonl", 9.8, label="Amended note")
            with self.assertRaisesRegex(ValueError, "Re-exported motion"):
                way_split([(old, False), (new, True)])

    def test_context_matches_archived_windows_and_ignores_future_input(self):
        rng = np.random.default_rng(2)
        signals = rng.normal(size=(100, 4)).astype(np.float32)
        axes = rng.normal(size=(100, 3)).astype(np.float32)
        trial = Trial("scene", "participant", "hand", np.arange(100)*.02, signals,
                      np.zeros((100, 2)), contacts=np.array([.7, 1.4]), gyro_vectors=axes)
        before = context_windows(trial)
        archived = task_windows(trial, event=True)
        np.testing.assert_array_equal(before.x, archived.x)
        np.testing.assert_array_equal(before.target, archived.y)
        first = before.end < 42
        signals[42:] *= 2
        axes[42:] *= 3
        after = context_windows(trial)
        np.testing.assert_array_equal(revision4_features(before.x[first], before.omega[first]),
                                      revision4_features(after.x[first], after.omega[first]))

    def test_one_reference_and_pose_gate_use_separate_event_timestamps(self):
        time = np.arange(250)*.02
        angles = np.tile([45, 36], (250, 1))
        trial = Trial("long", "participant", "hand", time, np.ones((250, 4), dtype=np.float32),
                      angles, activity=np.ones(250), contacts=np.array([1.0, 3.0]),
                      expected=2, gyro_vectors=np.ones((250, 3), dtype=np.float32))
        cuts = one_reference_excerpts([trial])
        self.assertEqual(len(cuts), 2)
        first = context_windows(cuts[0])
        probabilities = [np.full(len(first.end), .89)]
        plain, = score_batches([first], probabilities, .45)
        gated, = score_batches([first], probabilities, .45, Posture())
        self.assertEqual(plain["detected"], 1)
        self.assertEqual(gated["detected"], 0)
        self.assertEqual(gated["pose_rejected_events"], 1)
        self.assertEqual(pose_coverage([trial], Posture())["outside"], 250)

    def test_hybrid_orientation_transport_preserves_linear_motion(self):
        up = np.array([[0., 0., 1.], [0., 0., 1.]])
        moved = np.array([[0., 1., 0.], [0., 0., -1.]])
        a = np.array([[1., 0., 2.], [1., 0., 2.]])
        transformed = rotate_between(a, up, moved)
        np.testing.assert_allclose((transformed*moved).sum(axis=1), [2., 2.])
        np.testing.assert_allclose(np.linalg.norm(transformed, axis=1), np.linalg.norm(a, axis=1))
        zero = np.zeros_like(a)
        imu = np.concatenate((transformed, moved, zero), axis=1)[None]
        np.testing.assert_allclose(channels(imu)[0, :, 1], [2., 2.])

    def test_wrist_fit_retains_unexplained_translation_in_tail(self):
        omega = np.zeros((1, 48, 3))
        omega[0, :, 0] = 4*np.sin(np.arange(48)*.17)
        alpha = np.diff(omega, axis=1, prepend=omega[:, :1])*50
        lever = np.array([0., .045, .04])
        rotation = np.cross(alpha, lever) + np.cross(omega, np.cross(omega, lever))
        up = np.broadcast_to([0., 0., 1.], omega.shape)
        pure = np.concatenate((rotation, up, omega), axis=-1)
        residual, prediction = wrist_residual(pure)
        self.assertGreater(np.linalg.norm(prediction), 2*np.linalg.norm(residual))
        combined = pure.copy()
        combined[0, 36:, 0] += 1.1
        translated, _ = wrist_residual(combined)
        np.testing.assert_allclose(translated[0, :, 0], 1.1)

    def test_streaming_ring_rejects_gaps_without_future_samples(self):
        rng = np.random.default_rng(3)
        x = rng.normal(size=(260, 9)).astype(np.float32)
        x[[8, 178], 0] = np.nan
        ring = MotionRing(48, 9, 8, 2)
        found = [(i, result.copy()) for i, row in enumerate(x) if (result := ring.add(row)) is not None]
        batch, ends = past_windows(x, 48, 2, minimum=8)
        np.testing.assert_array_equal(ends, [i for i, _ in found])
        np.testing.assert_array_equal(batch, [v for _, v in found])

    def test_oxford_uses_timed_shoe_reference_column(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp)/"user1_hand_fixture.csv"
            rows = [[1000000000+i*20000000, 0, 0, G, 50+i, int(i >= 8), 60+i]
                    for i in range(20)]
            np.savetxt(file, rows, delimiter=",")
            trial, = oxford_handheld(Path(tmp))
            np.testing.assert_allclose(trial.contacts, [.16])
            self.assertFalse(trial.acquisition["gyro_available"])
            batch = motion_windows(trial)
            self.assertTrue((event_targets(trial, batch.ends) == 1).any())
            trial.posture[:, 1] = 90
            np.testing.assert_allclose(soft_posture(batch, Posture()), .75)


if __name__ == "__main__":
    unittest.main()
