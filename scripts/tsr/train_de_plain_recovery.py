"""Fit and reload a two-class verifier for blank German end signs, on top of the locked #20 model."""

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

PLAIN = "DE:282"
OTHER = "other_printed_face"
PARENT_MANIFEST = "6a629a9fa851d4f26461a51c5c1a949b005e60a45587e3e2390f3a38fd0c97f3"
FIRST_CHECKPOINT = "ded44119c97770dda34af0aaf1419122920f91d106c71402c4bc1132208881b6"
SEED = 2026120322
EPOCHS = 24
BATCH = 96
BATCHES_PER_EPOCH = 16


def may_recover(parent, base, first_head, size):
    return (
        parent["code"] is None
        and not parent["base_veto"]
        and min(size) >= field.GATE["min_native_side"]
        and model.route_to_end_specialist(True, base)
        and first_head is not None
        and first_head[0] == PLAIN
        and first_head[1] >= field.GATE["min_score"]
        and first_head[2] >= field.GATE["min_margin"]
    )


def recovery_decision(parent, first_head, verifier):
    label, score, margin = verifier
    detail = dict(verifier_label=label, verifier_score=score, verifier_margin=margin)
    if (
        label == PLAIN
        and score >= field.GATE["min_score"]
        and margin >= field.GATE["min_margin"]
    ):
        return dict(
            parent,
            **detail,
            code=PLAIN,
            raw_code=PLAIN,
            reason="confirmed_plain_end",
            score=min(first_head[1], score),
            margin=min(first_head[2], margin),
        )
    return dict(parent, **detail)


def load_candidate(directory, parent_directory):
    directory = Path(directory)
    parent_directory = Path(parent_directory)
    card = json.loads(model.file_bytes(directory / "candidate.json", 1_000_000))
    parent = json.loads(
        model.file_bytes(
            parent_directory / "candidate.json", 1_000_000, PARENT_MANIFEST
        )
    )
    model.require(
        card["schema"] == "de-plain-recovery-v1"
        and card["recipe_sha256"] == field.digest(Path(__file__))
        and card["gate"] == field.GATE
        and card["labels"] == parent["labels"]
        and card["verifier_labels"] == [OTHER, PLAIN]
        and card["parent_manifest_sha256"] == PARENT_MANIFEST
        and card["first_checkpoint_sha256"] == FIRST_CHECKPOINT
        and card["base_checkpoint_sha256"]
        == parent["base_checkpoint_sha256"]
        == model.C7
        and card["catalogue_sha256"] == parent["catalogue_sha256"] == model.CATALOGUE
        and card["ontology_sha256"] == parent["ontology_sha256"],
        "Plain recovery differs from its frozen dependencies",
    )
    old = field.load_candidate(parent_directory)
    net = field.EndSignNet(2).eval()
    net.load_state_dict(
        torch.load(
            BytesIO(
                model.file_bytes(
                    directory / "weights.pt", 10_000_000, card["weights_sha256"]
                )
            ),
            map_location="cpu",
            weights_only=True,
        )
    )

    @torch.inference_mode()
    def predict(face, base, first_head):
        prior = old(face, base)
        if not may_recover(prior, base, first_head, face.size):
            return prior
        scores = (
            net(field.pixels(face).unsqueeze(0).float().div_(255))[0]
            .softmax(0)
            .tolist()
        )
        return recovery_decision(
            prior, first_head, model.rank(card["verifier_labels"], scores)
        )

    return predict


def training_draws(rows, rng):
    """Balance each class, real/synthetic acquisition and sites within the negative subfamilies."""
    pools = defaultdict(lambda: defaultdict(list))
    for i, r in enumerate(rows):
        if r["code"] == PLAIN:
            family = "plain"
        elif r["code"] in ("DE:278-70", "DE:278-80"):
            family = r["code"]
        elif r["code"].startswith("DE:278-"):
            family = "other_numbered"
        else:
            family = "control"
        pools[(r["real"], family)][r["group"]].append(i)
    order = []
    per_epoch = BATCH * BATCHES_PER_EPOCH
    for real, n in [(True, per_epoch * 3 // 4), (False, per_epoch // 4)]:
        for family, count in [
            ("plain", n // 2),
            ("DE:278-70", n // 8),
            ("DE:278-80", n // 8),
            ("other_numbered", n // 8),
            ("control", n // 8),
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
        seal["schema"] == "de-plain-training-split-v1"
        and seal["train_sha256"] == field.digest(args.intake)
        and seal["complete_site_separation"] is True
        and seal["independent_partition_sha256"] == field.digest(args.test_partition),
        "Training membership or independent test partition changed",
    )
    old_card = json.loads(
        model.file_bytes(args.parent / "candidate.json", 1_000_000, PARENT_MANIFEST)
    )
    model.require(old_card["labels"][-1] == field.REJECT, "Missing reject output")
    rows, data = field.load_training(
        args.intake, args.synthetic, old_card["labels"][:-1]
    )
    target = torch.tensor([int(r["code"] == PLAIN) for r in rows])
    torch.manual_seed(SEED)
    torch.set_num_threads(4)
    torch.use_deterministic_algorithms(True)
    rng = np.random.default_rng(SEED)
    source = torch.load(
        BytesIO(
            model.file_bytes(
                args.parent / "weights.pt", 10_000_000, old_card["weights_sha256"]
            )
        ),
        map_location="cpu",
        weights_only=True,
    )
    net = field.EndSignNet(2)
    # The original features and spatial readout already represent both stripes and digits.
    # Initialize the binary plain logit from its previous class and the alternative from the other outputs.
    plain = old_card["labels"].index(PLAIN)
    others = [i for i in range(len(old_card["labels"])) if i != plain]
    for key in ("head.5.weight", "head.5.bias"):
        source[key] = torch.stack((source[key][others].mean(0), source[key][plain]))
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
            schema="de-plain-recovery-v1",
            recipe_sha256=field.digest(Path(__file__)),
            gate=field.GATE,
            base_checkpoint_sha256=model.C7,
            catalogue_sha256=model.CATALOGUE,
            ontology_sha256=old_card["ontology_sha256"],
            first_checkpoint_sha256=FIRST_CHECKPOINT,
            parent_manifest_sha256=PARENT_MANIFEST,
            labels=old_card["labels"],
            verifier_labels=[OTHER, PLAIN],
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
        restored = load_candidate(stage, args.parent)
        # Compare actual saved verifier logits on all learned weights and the composed public entry point.
        reread = field.EndSignNet(2).eval()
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
            "code" in restored(probe, ("maxspeed:end", 1.0, 1.0), (PLAIN, 1.0, 1.0)),
            "Stored recovery path failed",
        )
        stage.rename(args.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("seal", "intake", "parent", "test-partition", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--seal-sha256", required=True)
    parser.add_argument("--synthetic", action="append", type=Path, required=True)
    fit(parser.parse_args())
