"""Small causal 1D CNN and a matched dilated variant."""

import copy
from pathlib import Path

import numpy as np
import torch
from torch import nn


class CausalConv(nn.Module):
    def __init__(self, channels_in, channels_out, dilation):
        super().__init__()
        self.left_padding = 4*dilation
        self.conv = nn.Conv1d(channels_in, channels_out, 5, dilation=dilation)

    def forward(self, signal):
        return self.conv(nn.functional.pad(signal, (self.left_padding, 0)))


class GaitCNN(nn.Module):
    def __init__(self, channels, classes, *, dilated=False, event=False):
        super().__init__()
        self.event = event
        self.register_buffer("mean", torch.zeros(1, 1, channels))
        self.register_buffer("scale", torch.ones(1, 1, channels))
        self.layers = nn.Sequential(
            CausalConv(channels, 16, 1), nn.ReLU(),
            CausalConv(16, 24, 2 if dilated else 1), nn.ReLU(),
            CausalConv(24, 24, 4 if dilated else 1), nn.ReLU(),
        )
        self.head = nn.Linear(48, classes)

    def forward(self, windows):
        hidden = self.layers(((windows-self.mean)/self.scale).transpose(1, 2))
        local = hidden[:, :, -10:].mean(dim=2) if self.event else hidden.amax(dim=2)
        return self.head(torch.cat((hidden.mean(dim=2), local), dim=1))


class NeuralModel:
    def __init__(self, channels, classes, variant, event, seed):
        torch.manual_seed(seed)
        torch.set_num_threads(min(4, torch.get_num_threads()))
        torch.use_deterministic_algorithms(True)
        self.module = GaitCNN(channels, classes, dilated=variant == "tcn", event=event)
        self.seed = seed

    def train(self, x, y, valid, epochs, *, normalize=True, learning_rate=.002):
        x, y = torch.from_numpy(x), torch.from_numpy(y.astype(np.int64))
        if normalize:
            self.module.mean[:] = x.mean(dim=(0, 1))
            self.module.scale[:] = x.std(dim=(0, 1), unbiased=False).clamp_min(.002)
        n_classes = self.module.head.out_features
        counts = torch.bincount(y, minlength=n_classes).float()
        if not torch.all(counts > 0):
            raise ValueError("CNN training split is missing a class")
        weight = (counts.sum()/counts).sqrt()
        loss = nn.CrossEntropyLoss(weight=weight/weight.mean())
        optimizer = torch.optim.AdamW(self.module.parameters(), lr=learning_rate)
        rng = torch.Generator().manual_seed(self.seed)
        x_val, y_val = valid
        best_score, best = float("inf"), None
        for _ in range(epochs):
            self.module.train()
            for selection in torch.randperm(len(y), generator=rng).split(192):
                optimizer.zero_grad()
                error = loss(self.module(x[selection]), y[selection])
                error.backward()
                optimizer.step()
            p = self.predict(x_val)
            score = -np.log(p[np.arange(len(y_val)), y_val].clip(1e-6)).mean()
            if score < best_score:
                best_score, best = score, copy.deepcopy(self.module.state_dict())
        if best is None:
            raise ValueError("Training must complete an epoch")
        self.module.load_state_dict(best)
        return self

    def predict(self, windows):
        self.module.eval()
        with torch.inference_mode():
            return torch.cat([
                self.module(batch).softmax(dim=1)
                for batch in torch.from_numpy(windows).split(384)
            ]).numpy()

    def save(self, path: Path):
        torch.save(self.module.state_dict(), path)
        tensors = list(self.module.parameters()) + list(self.module.buffers())
        return {"artifact_bytes": path.stat().st_size,
                "parameter_count": sum(v.numel() for v in self.module.parameters()),
                "model_payload_bytes": sum(v.numel()*v.element_size() for v in tensors)}
