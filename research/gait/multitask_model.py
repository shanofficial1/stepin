"""Independent walking and handling heads, with a learned step correction."""

from pathlib import Path
import copy
import time

import numpy as np
import psutil
import torch
from torch import nn

from hybrid_motion import physical_features


class MultitaskHybrid(nn.Module):
    def __init__(self, backbone, features):
        super().__init__()
        self.backbone = copy.deepcopy(backbone.module)
        self.register_buffer("physical_center", torch.zeros(features))
        self.register_buffer("physical_scale", torch.ones(features))
        self.physical = nn.Sequential(nn.Linear(features, 12), nn.ReLU())
        self.walking = nn.Linear(48, 1)
        self.handling = nn.Linear(60, 1)
        self.event_correction = nn.Sequential(nn.Linear(62, 16), nn.ReLU(), nn.Linear(16, 1))
        nn.init.zeros_(self.event_correction[-1].weight)
        nn.init.zeros_(self.event_correction[-1].bias)

    def forward(self, x, features, reliability):
        imu = self.backbone
        hidden = imu.layers(((x-imu.mean)/imu.scale).transpose(1, 2))
        vector = torch.cat((hidden.mean(dim=2), hidden[:, :, -10:].mean(dim=2)), dim=1)
        original = imu.head(vector)
        physics = self.physical((features-self.physical_center)/self.physical_scale)
        joint = torch.cat((vector, physics*reliability[:, None]), dim=1)
        walk = self.walking(vector)
        handle = self.handling(joint)
        context = torch.cat((joint, walk.sigmoid(), handle.sigmoid()), dim=1)
        step = original[:, 1:2]-original[:, :1]+self.event_correction(context)
        return torch.cat((step, walk, handle), dim=1)


def tensor_inputs(motion, has_gyro, reliability=None):
    """Bound intermediate feature memory to a fixed batch."""
    parts = [physical_features(motion[start:start+320], has_gyro[start:start+320])
             for start in range(0, len(motion), 320)]
    x = np.concatenate([p[0] for p in parts])
    aux = np.concatenate([p[1] for p in parts])
    factors = np.ones(len(x), dtype=np.float32) if reliability is None else reliability.astype(np.float32)
    return tuple(torch.from_numpy(array) for array in (x, aux, factors))


def predict(model, inputs):
    model.eval()
    with torch.inference_mode():
        output = [model(*part).sigmoid() for part in zip(*(x.split(384) for x in inputs))]
        return torch.cat(output).numpy()


def train(model, inputs, labels, validation, evaluate, *, epochs, seed, multitask=True):
    model.physical_center.copy_(inputs[1].mean(dim=0))
    model.physical_scale.copy_(inputs[1].std(dim=0, unbiased=False).clamp_min(.04))
    labels = torch.from_numpy(labels)
    mask = labels >= 0
    targets = labels.clamp_min(0)
    positive = (targets*mask).sum(dim=0).clamp_min(1)
    negative = (mask.sum(dim=0)-positive).clamp_min(1)
    pos_weight = (negative/positive).sqrt()
    loss_fn = nn.BCEWithLogitsLoss(reduction="none", pos_weight=pos_weight)
    weights = torch.tensor([1., .35, .30] if multitask else [1., 0., 0.])
    optimizer = torch.optim.AdamW(model.parameters(), lr=.0012, weight_decay=.0001)
    rng = torch.Generator().manual_seed(seed)
    best = None
    history = []
    for _ in range(epochs):
        model.train()
        for batch in torch.randperm(len(labels), generator=rng).split(384):
            optimizer.zero_grad()
            output = model(*(part[batch] for part in inputs))
            losses = loss_fn(output, targets[batch])*mask[batch]
            error = ((losses.sum(dim=0)/mask[batch].sum(dim=0).clamp_min(1))*weights).sum()
            error.backward()
            optimizer.step()
        f1, threshold = evaluate(predict(model, validation)[:, 0])
        history.append({"threshold": threshold, "event_f1": f1})
        if best is None or f1 > best[0]:
            best = (f1, threshold, copy.deepcopy(model.state_dict()))
    if best is None:
        raise ValueError("No trained checkpoint")
    model.load_state_dict(best[2])
    return best[1], history


def packed_int8(model, path: Path):
    """Per-output-channel int8 weights. Restore float tensors once for inference."""
    packed, restored = {}, {}
    for name, weight in model.state_dict().items():
        if name.endswith("weight") and weight.ndim >= 2:
            dims = tuple(range(1, weight.ndim))
            scale = weight.abs().amax(dim=dims, keepdim=True).clamp_min(1e-8)/127
            integer = (weight/scale).round().clamp(-127, 127).to(torch.int8)
            packed[name] = (integer, scale)
            restored[name] = integer.to(torch.float32)*scale
        else:
            packed[name] = weight
            restored[name] = weight
    torch.save(packed, path)
    copy_model = copy.deepcopy(model)
    copy_model.load_state_dict(restored)
    return copy_model


def profile_model(model, sample, has_gyro, path):
    sample = sample[:1]
    has_gyro = has_gyro[:1]
    predict(model, tensor_inputs(sample, has_gyro))
    process = psutil.Process()
    base_rss = process.memory_info().rss
    times, rss = [], []
    for _ in range(45):
        start = time.perf_counter_ns()
        predict(model, tensor_inputs(sample, has_gyro))
        times.append((time.perf_counter_ns()-start)*1e-6)
        rss.append(process.memory_info().rss)
    torch.save(model.state_dict(), path)
    return {"artifact_bytes": path.stat().st_size,
            "tensor_bytes": sum(v.nbytes for v in model.state_dict().values()),
            "window_bytes": sample.nbytes+has_gyro.nbytes,
            "median_ms": float(np.median(times)), "p95_ms": float(np.percentile(times, 95)),
            "warmed_process_rss_bytes": base_rss,
            "sampled_peak_rss_delta_bytes": max(0, max(rss)-base_rss)}


class MotionRing:
    """Bounded mirrored ring for contiguous trailing input on a foreground stream."""
    def __init__(self, width, channels, minimum, hop):
        self.width, self.minimum, self.hop = width, minimum, hop
        self.storage = np.empty((2*width, channels), dtype=np.float32)
        self.prefix = np.empty((width, channels), dtype=np.float32)
        self.cursor = self.length = 0
        self.index = -1

    def add(self, row):
        self.index += 1
        if not np.isfinite(row).all():
            self.length = self.cursor = 0
            return None
        self.storage[self.cursor] = self.storage[self.cursor+self.width] = row
        self.cursor = (self.cursor+1) % self.width
        self.length = min(self.width, self.length+1)
        if self.index % self.hop or self.length < self.minimum:
            return None
        end = self.cursor+self.width
        samples = self.storage[end-self.length:end]
        if self.length == self.width:
            return samples
        pad = self.width-self.length
        self.prefix[:pad] = samples[0]
        self.prefix[pad:] = samples
        return self.prefix
