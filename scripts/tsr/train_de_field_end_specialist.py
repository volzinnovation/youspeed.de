#!/usr/bin/env python3
"""Fit the frozen German field end-sign experiment and reload it for paired evaluation."""

import argparse
from collections import Counter, defaultdict
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import tempfile

import numpy as np
from PIL import Image
import torch
from torch import nn
from torch.nn import functional as F

if __package__:
    from . import predict_panoramax_reclassification as incumbent
else:
    import predict_panoramax_reclassification as incumbent

REJECT = "outside_end_family"
SIZE = 48
SYNTHETIC_MANIFESTS = [
    "f4c3741442869191f48941ed26aebcace662baef82727c12913ff769f2e7ed68",
    "7a111d310c591376d7194ec350c15b62b0635063a99a5333d0987f7204b649d5",
]
EPOCHS = 12
BATCH = 96
DRAWS_PER_CLASS = 640
SEED = 2026120320
GATE = dict(
    min_score=0.90,
    min_margin=0.30,
    min_native_side=24,
    base_veto_score=incumbent.MIN_SCORE,
    base_veto_margin=incumbent.MIN_MARGIN,
    base_pass_labels=["maxspeed:end", "no:end", "bad"],
)
require = incumbent.require


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def pixels(face):
    image = face.convert("RGB").resize((SIZE, SIZE), Image.Resampling.BILINEAR)
    return torch.from_numpy(np.array(image)).permute(2, 0, 1)


class EndSignNet(nn.Module):
    """Preserve digit positions using a spatial readout over four convolutional blocks."""

    def __init__(self, outputs):
        super().__init__()
        layers = []
        channels = 4
        for width, stride in [(20, 2), (32, 1), (48, 2), (64, 2)]:
            layers.extend(
                [
                    nn.Conv2d(channels, width, 3, stride, 1, bias=False),
                    nn.BatchNorm2d(width),
                    nn.ReLU(),
                ]
            )
            channels = width
        self.features = nn.Sequential(*layers)
        self.head = nn.Sequential(
            nn.AdaptiveAvgPool2d((4, 4)),
            nn.Flatten(),
            nn.Linear(64 * 16, 96),
            nn.ReLU(),
            nn.Dropout(0.15),
            nn.Linear(96, outputs),
        )

    def forward(self, rgb):
        luminance = 0.299 * rgb[:, 0:1] + 0.587 * rgb[:, 1:2] + 0.114 * rgb[:, 2:3]
        center = luminance[:, :, 6:-6, 6:-6]
        normalized = (luminance - center.mean((2, 3), keepdim=True)) / center.std(
            (2, 3), keepdim=True
        ).clamp_min(0.04)
        x = torch.cat((rgb * 2 - 1, normalized.clamp(-3, 3) / 3), dim=1)
        return self.head(self.features(x))


def augment(images, rng):
    """Vary camera pose, visibility, color and sampling without reflecting the printed text."""
    n = len(images)

    def draw(low, high, shape):
        return torch.from_numpy(rng.uniform(low, high, shape).astype("float32"))

    angle = draw(-0.12, 0.12, n)
    scale = draw(0.89, 1.10, n)
    matrix = torch.zeros(n, 2, 3)
    matrix[:, 0, 0] = torch.cos(angle) * scale
    matrix[:, 1, 1] = torch.cos(angle) * scale * draw(0.93, 1.07, n)
    matrix[:, 0, 1] = -torch.sin(angle) + draw(-0.05, 0.05, n)
    matrix[:, 1, 0] = torch.sin(angle)
    matrix[:, :, 2] = draw(-0.07, 0.07, (n, 2))
    grid = F.affine_grid(matrix, images.shape, align_corners=False)
    images = F.grid_sample(images, grid, padding_mode="border", align_corners=False)
    side = int(rng.integers(16, 42))
    coarse = F.interpolate(
        images, (side, side), mode="bilinear", align_corners=False, antialias=True
    )
    coarse = F.interpolate(coarse, (SIZE, SIZE), mode="bilinear", align_corners=False)
    factor = draw(0, 1, (n, 1, 1, 1))
    images = torch.lerp(images, coarse, factor)
    gain = draw(0.27, 1.35, (n, 1, 1, 1)) * draw(0.85, 1.15, (n, 3, 1, 1))
    haze = draw(0, 0.24, (n, 1, 1, 1))
    noise = torch.randn_like(images) * draw(0, 0.036, (n, 1, 1, 1))
    return (
        gain * images.clamp_min(0.001).pow(draw(0.65, 1.65, (n, 1, 1, 1)))
        + haze
        + noise
    ).clamp(0, 1)


def load_training(intake, synthetic, codes):
    rows = []
    tensors = []
    seen = set()
    require(
        [digest(p) for p in synthetic] == SYNTHETIC_MANIFESTS,
        "Expected the frozen target renders and the control renders, in that order",
    )
    for path in synthetic:
        manifest = json.loads(path.read_bytes())
        require(
            manifest["schema"] == "streetshots-vzkat-synthetic-v1",
            "Unexpected synthetic source",
        )
        for r in manifest["samples"]:
            if path == synthetic[0] and r["code"] not in codes:
                continue
            require(
                r["training_only"] and not r["evaluation_eligible"] and r["synthetic"],
                "Invalid synthetic record",
            )
            raw = incumbent.file_bytes(path.parent / r["path"], 8_000_000, r["sha256"])
            if r["sha256"] in seen:
                raise ValueError("Repeated training crop")
            seen.add(r["sha256"])
            with Image.open(BytesIO(raw)) as im:
                crop = im.crop(tuple(r["parameters"]["box_xyxy"]))
                tensors.append(pixels(crop))
            rows.append(dict(code=r["code"], group=r["group_id"], real=False))
    for line in intake.read_text().splitlines():
        r = json.loads(line)
        require(
            r["split"] == "train"
            and r["group_id"]
            and r["sequence_id"]
            and r["picture_id"],
            "Expected a grouped training row",
        )
        require(
            r["role"] == ("target" if r["code"] in codes else "control"),
            "Unexpected training role",
        )
        rights = r["rights"]
        require(
            r["training_eligible"] is True
            and rights.get("purpose") == "internal_classifier_training"
            and rights.get("public_redistribution") is False
            and rights.get("license"),
            "Field record lacks internal-training permission",
        )
        source = Path(r["path"])
        if not source.is_absolute():
            source = intake.parent / source
        raw = incumbent.file_bytes(source, 8_000_000, r["sha256"])
        require(r["sha256"] not in seen, "Repeated training face")
        seen.add(r["sha256"])
        with Image.open(BytesIO(raw)) as im:
            require(
                im.format == "PNG" and im.getexif().get(274, 1) == 1,
                "Expected registered training face",
            )
            tensors.append(pixels(im))
        rows.append(dict(code=r["code"], group=r["group_id"], real=True))
    return rows, torch.stack(tensors)


def class_draws(rows, labels, rng):
    """Include each synthetic image once. Sample real sites evenly within each target/control output."""
    synthetic = defaultdict(list)
    field = defaultdict(lambda: defaultdict(list))
    for i, row in enumerate(rows):
        out = row["code"] if row["code"] in labels[:-1] else REJECT
        if row["real"]:
            field[out][row["group"]].append(i)
        else:
            synthetic[out].append(i)
    choices = []
    for label in labels:
        fixed = synthetic[label]
        require(
            0 < len(fixed) <= DRAWS_PER_CLASS,
            "Unexpected number of base renders for " + label,
        )
        choices.extend(fixed)
        count = DRAWS_PER_CLASS - len(fixed)
        groups = list(field[label].values())
        if groups:
            # Cycle through all groups before choosing the next augmented copy from any site.
            for j in np.resize(rng.permutation(len(groups)), count):
                choices.append(int(rng.choice(groups[j])))
        else:
            choices.extend(rng.choice(fixed, count).tolist())
    rng.shuffle(choices)
    return choices


def decision(raw, base, size):
    label, score, margin = raw
    base_label, base_score, base_margin = base
    veto = (
        base_label not in GATE["base_pass_labels"]
        and base_score >= GATE["base_veto_score"]
        and base_margin >= GATE["base_veto_margin"]
    )
    if min(size) < GATE["min_native_side"]:
        reason = "insufficient_native_resolution"
    elif veto:
        reason = "confident_base_non_end"
    elif label == REJECT:
        reason = "field_specialist_outside_family"
    elif score < GATE["min_score"] or margin < GATE["min_margin"]:
        reason = "uncertain_field_specialist"
    else:
        reason = "accepted_field_specialist"
    return dict(
        code=label if reason == "accepted_field_specialist" else None,
        reason=reason,
        raw_code=label,
        score=score,
        margin=margin,
        base_veto=veto,
    )


def load_candidate(directory):
    directory = Path(directory)
    receipt = json.loads((directory / "candidate.json").read_bytes())
    require(
        receipt["schema"] == "de-field-end-specialist-v1"
        and receipt["gate"] == GATE
        and receipt["recipe_sha256"] == digest(Path(__file__)),
        "Candidate interpretation differs",
    )
    labels = receipt["labels"]
    require(
        len(labels) == len(set(labels)) == 16 and labels[-1] == REJECT,
        "Invalid printed output order",
    )
    state = torch.load(
        BytesIO(
            incumbent.file_bytes(
                directory / "weights.pt", 10_000_000, receipt["weights_sha256"]
            )
        ),
        map_location="cpu",
        weights_only=True,
    )
    torch.set_num_threads(1)
    net = EndSignNet(len(labels)).eval()
    net.load_state_dict(state)

    @torch.inference_mode()
    def predict(face, base):
        value = net(pixels(face).unsqueeze(0).float().div_(255))
        return decision(
            incumbent.rank(labels, value[0].softmax(0).tolist()), base, face.size
        )

    return predict


def intake_receipt(path):
    manifest_path = path.parent / "manifest.json"
    manifest = json.loads(manifest_path.read_bytes())
    require(
        manifest["schema"] == "streetshots-end20-field-intake-v1"
        and manifest["train_sha256"] == digest(path)
        and manifest["reserved_sha256"] == digest(path.parent / "reserved.jsonl")
        and manifest["authorization_sha256"]
        == digest(path.parent / "authorization.json"),
        "Native training rows, reservations or permission differ from the frozen intake",
    )
    return digest(manifest_path)


def fit(args):
    require(not args.output.exists(), "Use a fresh candidate directory")
    for path, expected in [
        (args.intake, args.intake_sha256),
        (args.seal, args.seal_sha256),
    ]:
        require(
            digest(path) == expected, "Input differs from frozen inputs: " + path.name
        )
    native_manifest_sha = intake_receipt(args.intake)
    torch.set_num_threads(4)
    torch.manual_seed(SEED)
    torch.use_deterministic_algorithms(True)
    rng = np.random.default_rng(SEED)
    catalogue = incumbent.catalogue(args.inspector)
    codes = [
        r["code"]
        for r in catalogue["entries"]
        if r["code"] == "DE:282"
        or (r["code"].startswith("DE:278-") and r["code"].split("-")[1].isdigit())
    ]
    require(len(codes) == 15, "Expected the 15 published printed outputs")
    labels = codes + [REJECT]
    rows, data = load_training(args.intake, args.synthetic, codes)
    target = torch.tensor(
        [labels.index(r["code"] if r["code"] in codes else REJECT) for r in rows]
    )
    net = EndSignNet(len(labels)).train()
    optimizer = torch.optim.AdamW(net.parameters(), lr=0.0012, weight_decay=0.003)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(
        optimizer, T_max=EPOCHS, eta_min=0.00012
    )
    training_log = []
    hist = Counter()
    seen = set()
    for epoch in range(EPOCHS):
        ids = class_draws(rows, labels, rng)
        seen.update(ids)
        hist.update(rows[i]["code"] for i in ids)
        total_loss, correct = 0.0, 0
        for offset in range(0, len(ids), BATCH):
            idx = ids[offset : offset + BATCH]
            batch = augment(data[idx].float().div_(255), rng)
            optimizer.zero_grad(set_to_none=True)
            out = net(batch)
            loss = F.cross_entropy(out, target[idx], label_smoothing=0.018)
            loss.backward()
            optimizer.step()
            total_loss += loss.item() * len(idx)
            correct += (out.argmax(1) == target[idx]).sum().item()
        scheduler.step()
        training_log.append(
            dict(
                epoch=epoch + 1,
                loss=total_loss / len(ids),
                correct=correct,
                draws=len(ids),
            )
        )
        print(json.dumps(training_log[-1]), flush=True)
    require(
        set(range(len(rows))) == seen,
        "Some admitted training observations were never sampled",
    )
    args.output.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        stage = Path(tmp) / "checkpoint"
        stage.mkdir(mode=0o700)
        torch.save(net.eval().state_dict(), stage / "weights.pt")
        field = [r for r in rows if r["real"]]
        info = dict(
            schema="de-field-end-specialist-v1",
            recipe_sha256=digest(Path(__file__)),
            weights_sha256=digest(stage / "weights.pt"),
            labels=labels,
            gate=GATE,
            seed=SEED,
            torch_version=str(torch.__version__),
            training_only=True,
            base_checkpoint_sha256=incumbent.C7,
            catalogue_sha256=incumbent.CATALOGUE,
            ontology_sha256=catalogue["ontology_sha256"],
            native_rows_sha256=digest(args.intake),
            native_intake_manifest_sha256=native_manifest_sha,
            physical_partition_seal_sha256=digest(args.seal),
            synthetic_manifest_sha256=[digest(p) for p in args.synthetic],
            synthetic_counts=dict(Counter(r["code"] for r in rows if not r["real"])),
            real_counts=dict(Counter(r["code"] for r in field)),
            real_groups_per_code={
                c: len({r["group"] for r in field if r["code"] == c})
                for c in sorted({r["code"] for r in field})
            },
            optimizer="AdamW",
            epochs=EPOCHS,
            batch=BATCH,
            draws_per_label=DRAWS_PER_CLASS,
            draws_per_printed_code=dict(hist),
            training_log=training_log,
        )
        incumbent.write_json(stage / "candidate.json", info)
        restored = load_candidate(stage)
        probe = Image.fromarray(data[0].permute(1, 2, 0).numpy())
        with torch.inference_mode():
            original = incumbent.rank(
                labels, net(data[:1].float().div_(255))[0].softmax(0).tolist()
            )
        actual = restored(probe, ("maxspeed:end", 1.0, 1.0))
        require(
            actual["raw_code"] == original[0]
            and abs(actual["score"] - original[1]) < 1e-6,
            "Reload differs from training graph",
        )
        stage.rename(args.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("intake", "seal", "inspector", "output"):
        parser.add_argument("--" + key, required=True, type=Path)
    parser.add_argument("--synthetic", action="append", type=Path, required=True)
    parser.add_argument("--intake-sha256", required=True)
    parser.add_argument("--seal-sha256", required=True)
    fit(parser.parse_args())
