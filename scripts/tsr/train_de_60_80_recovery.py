"""Train a field verifier for the 60 and 80 German speed-limit endings on top of the frozen #22 model."""

import argparse
from collections import Counter, defaultdict
from io import BytesIO
import json
from pathlib import Path
import tempfile

import numpy as np
from PIL import Image
import torch
from torch.nn import functional as F

from . import predict_panoramax_reclassification as model
from . import train_de_field_end_specialist as field

from . import train_de_plain_recovery as plain

PAIR = ("DE:278-60", "DE:278-80")
LABELS = (plain.OTHER, *PAIR)
PARENT_MANIFEST = "20b83558e75e624420982589f1425cdfc9166ddeb08c8a298d02ca77dc613e0c"
SEED = 2026120423
EPOCHS = 32
BATCH = 96
BATCHES_PER_EPOCH = 16


def may_recover(parent, base, first_head, size):
    return (
        parent["code"] is None
        and not parent["base_veto"]
        and min(size) >= field.GATE["min_native_side"]
        and model.route_to_end_specialist(True, base)
        and (
            parent["raw_code"] in PAIR
            or (first_head is not None and first_head[0] in PAIR)
        )
    )


def recovery_decision(parent, views):
    """Report each verifier view and preserve the original abstention unless all views qualify."""
    detail = dict(parent, numbered_views=views)
    label = views[0][0]
    if label not in PAIR or any(r[0] != label for r in views):
        return detail
    score = min(r[1] for r in views)
    margin = min(r[2] for r in views)
    if score < field.GATE["min_score"] or margin < field.GATE["min_margin"]:
        return detail
    return dict(
        detail,
        parent_raw_code=parent["raw_code"],
        code=label,
        raw_code=label,
        reason="confirmed_numbered_end",
        score=score,
        margin=margin,
    )


def weight_state(path, expected):
    return torch.load(
        BytesIO(model.file_bytes(path, 10_000_000, expected)),
        map_location="cpu",
        weights_only=True,
    )


def shifted_views(face):
    image = field.pixels(face).unsqueeze(0).float().div_(255)
    width = image.shape[-1]
    padded = F.pad(image, (2, 2, 0, 0), mode="replicate")
    return torch.cat((image, padded[..., :width], padded[..., -width:]))


def load_candidate(directory, parent_directory, field_directory):
    directory, parent_directory = Path(directory), Path(parent_directory)
    card = json.loads(model.file_bytes(directory / "candidate.json", 1_000_000))
    parent = json.loads(
        model.file_bytes(
            parent_directory / "candidate.json", 1_000_000, PARENT_MANIFEST
        )
    )
    model.require(
        card["schema"] == "de-60-80-recovery-v1"
        and card["recipe_sha256"] == field.digest(Path(__file__))
        and card["gate"] == field.GATE
        and card["labels"] == parent["labels"]
        and card["verifier_labels"] == list(LABELS)
        and card["parent_manifest_sha256"] == PARENT_MANIFEST
        and card["field_manifest_sha256"]
        == parent["parent_manifest_sha256"]
        == plain.PARENT_MANIFEST
        and card["first_checkpoint_sha256"]
        == parent["first_checkpoint_sha256"]
        == plain.FIRST_CHECKPOINT
        and card["base_checkpoint_sha256"]
        == parent["base_checkpoint_sha256"]
        == model.C7
        and card["catalogue_sha256"] == parent["catalogue_sha256"] == model.CATALOGUE
        and card["ontology_sha256"] == parent["ontology_sha256"],
        "Numbered recovery differs from its frozen dependencies",
    )
    old = plain.load_candidate(parent_directory, field_directory)
    net = field.EndSignNet(len(LABELS)).eval()
    net.load_state_dict(weight_state(directory / "weights.pt", card["weights_sha256"]))

    @torch.inference_mode()
    def predict(face, base, first_head):
        prior = old(face, base, first_head)
        if not may_recover(prior, base, first_head, face.size):
            return prior
        scores = net(shifted_views(face)).softmax(1).tolist()
        return recovery_decision(prior, [model.rank(LABELS, row) for row in scores])

    return predict


def training_draws(rows, rng):
    """Balance each class and site within real and synthetic data; stratify the remaining signs."""
    pools = defaultdict(lambda: defaultdict(list))
    for i, row in enumerate(rows):
        code = row["code"]
        if code in (*PAIR, "DE:282", "DE:278-70"):
            family = code
        elif code.startswith("DE:278-"):
            family = "other_numbered"
        else:
            family = "control"
        pools[(row["real"], family)][row["group"]].append(i)
    order = []
    per_epoch = BATCH * BATCHES_PER_EPOCH
    for real, n in [(True, per_epoch * 3 // 4), (False, per_epoch // 4)]:
        for family, count in [
            (PAIR[0], n // 3),
            (PAIR[1], n // 3),
            ("DE:282", n // 12),
            ("DE:278-70", n // 12),
            ("other_numbered", n // 12),
            ("control", n // 12),
        ]:
            sites = list(pools[(real, family)].values())
            model.require(bool(sites), f"No training sites for {real} / {family}")
            for j in np.resize(rng.permutation(len(sites)), count):
                order.append(int(rng.choice(sites[j])))
    rng.shuffle(order)
    return order


def fit(args):
    seal = json.loads(model.file_bytes(args.seal, 5_000_000, args.seal_sha256))
    model.require(
        seal["schema"] == "de-numbered-training-split-v1"
        and seal["train_sha256"] == field.digest(args.intake)
        and seal["complete_site_separation"] is True
        and seal["independent_partition_sha256"] == field.digest(args.test_partition),
        "Training membership or independent test partition changed",
    )
    model.file_bytes(args.parent / "candidate.json", 1_000_000, PARENT_MANIFEST)
    old_card = json.loads(
        model.file_bytes(
            args.field / "candidate.json", 1_000_000, plain.PARENT_MANIFEST
        )
    )
    model.require(old_card["labels"][-1] == field.REJECT, "Missing reject output")
    rows, data = field.load_training(
        args.intake, args.synthetic, old_card["labels"][:-1]
    )
    target = torch.tensor(
        [LABELS.index(r["code"]) if r["code"] in PAIR else 0 for r in rows]
    )
    torch.manual_seed(SEED)
    torch.set_num_threads(4)
    torch.use_deterministic_algorithms(True)
    rng = np.random.default_rng(SEED)
    source = weight_state(args.field / "weights.pt", old_card["weights_sha256"])
    net = field.EndSignNet(len(LABELS))
    selected = [old_card["labels"].index(code) for code in PAIR]
    other = [i for i in range(len(old_card["labels"])) if i not in selected]
    for key in ("head.5.weight", "head.5.bias"):
        source[key] = torch.stack(
            (source[key][other].mean(0), *(source[key][i] for i in selected))
        )
    net.load_state_dict(source)
    opt = torch.optim.AdamW(net.parameters(), lr=0.0007, weight_decay=0.004)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(opt, EPOCHS, eta_min=0.00003)
    stats = []
    seen = set()
    counts = Counter()
    for ep in range(EPOCHS):
        ids = training_draws(rows, rng)
        seen.update(ids)
        counts.update(rows[i]["code"] for i in ids)
        total = correct = 0
        for start in range(0, len(ids), BATCH):
            ix = ids[start : start + BATCH]
            batch = field.augment(data[ix].float().div_(255), rng)
            logits = net(batch)
            loss = F.cross_entropy(logits, target[ix], label_smoothing=0.012)
            opt.zero_grad(set_to_none=True)
            loss.backward()
            opt.step()
            total += float(loss.item()) * len(ix)
            correct += int((logits.argmax(1) == target[ix]).sum())
        scheduler.step()
        stats.append(
            dict(epoch=ep + 1, loss=total / len(ids), correct=correct, draws=len(ids))
        )
    model.require(not args.output.exists(), "Use an empty output destination")
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        stage = Path(tmp) / "candidate"
        stage.mkdir(mode=0o700)
        torch.save(net.eval().state_dict(), stage / "weights.pt")
        real = [r for r in rows if r["real"]]
        card = dict(
            schema="de-60-80-recovery-v1",
            recipe_sha256=field.digest(Path(__file__)),
            gate=field.GATE,
            base_checkpoint_sha256=model.C7,
            catalogue_sha256=model.CATALOGUE,
            ontology_sha256=old_card["ontology_sha256"],
            first_checkpoint_sha256=plain.FIRST_CHECKPOINT,
            field_manifest_sha256=plain.PARENT_MANIFEST,
            parent_manifest_sha256=PARENT_MANIFEST,
            labels=old_card["labels"],
            verifier_labels=list(LABELS),
            weights_sha256=field.digest(stage / "weights.pt"),
            physical_partition_seal_sha256=args.seal_sha256,
            independent_partition_sha256=seal["independent_partition_sha256"],
            intake_sha256=field.digest(args.intake),
            synthetic_manifest_sha256=[field.digest(p) for p in args.synthetic],
            real_counts=dict(Counter(r["code"] for r in real)),
            real_site_count=len({r["group"] for r in real}),
            real_crops_sampled=len({i for i in seen if rows[i]["real"]}),
            synthetic_crops_sampled=len({i for i in seen if not rows[i]["real"]}),
            optimizer="AdamW",
            seed=SEED,
            epochs=EPOCHS,
            batch=BATCH,
            draws_by_code=dict(counts),
            epoch_stats=stats,
        )
        model.write_json(stage / "candidate.json", card)
        restored = load_candidate(stage, args.parent, args.field)
        # Compare actual saved verifier logits on all learned weights and the composed public entry point.
        reread = field.EndSignNet(len(LABELS)).eval()
        reread.load_state_dict(
            torch.load(stage / "weights.pt", map_location="cpu", weights_only=True)
        )
        sample = data[:5].float().div_(255)
        with torch.inference_mode():
            model.require(
                torch.equal(net(sample), reread(sample)),
                "Stored weights changed verifier output",
            )
        probe = Image.fromarray(data[0].permute(1, 2, 0).numpy())
        model.require(
            "code" in restored(probe, ("maxspeed:end", 1.0, 1.0), (PAIR[0], 1.0, 1.0)),
            "Stored recovery path failed",
        )
        stage.rename(args.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("seal", "intake", "field", "parent", "test-partition", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--seal-sha256", required=True)
    parser.add_argument("--synthetic", action="append", type=Path, required=True)
    fit(parser.parse_args())
