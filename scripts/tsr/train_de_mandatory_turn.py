"""Fit an offline left/right verifier to unmirrored, independently reviewed German sign faces."""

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
from . import train_de_60_80_recovery as numbered
from . import train_de_field_end_specialist as field

TARGETS = {"DE:209-10": "arrow_turn_left", "DE:209": "arrow_turn_right"}
LABELS = ["other_printed_face", *TARGETS]
GATE = {"min_score": 0.95, "min_margin": 0.35, "min_native_side": 24}
SEED = 2026120419
EPOCHS = 32
BATCH = 96
DRAWS_PER_CLASS = 512


def decide(base, views):
    """The verifier may propose a canonical turn only on crops routed by the incumbent."""
    output = dict(
        base_label=base[0],
        label=base[0],
        code=None,
        score=None,
        margin=None,
        verifier_views=views,
        reason="unverified_mandatory_turn",
    )
    if base[0] not in TARGETS.values():
        return dict(output, reason="outside_mandatory_turn_labels")
    if not views:
        return dict(output, reason="insufficient_native_resolution")
    model.require(len(views) == 3, "Expected the three registered views")
    first = views[0][0]
    if any(v[0] != first for v in views):
        return dict(output, reason="disagreeing_views")
    output.update(score=min(v[1] for v in views), margin=min(v[2] for v in views))
    if first not in TARGETS:
        return dict(output, reason="other_printed_face")
    if output["score"] < GATE["min_score"] or output["margin"] < GATE["min_margin"]:
        return dict(output, reason="uncertain_views")
    return dict(
        output, label=TARGETS[first], code=first, reason="confirmed_mandatory_turn"
    )


def load_candidate(directory):
    directory = Path(directory)
    meta = json.loads(model.file_bytes(directory / "candidate.json", 1_000_000))
    model.require(
        meta["schema"] == "de-mandatory-turn-verifier-v1"
        and meta["recipe_sha256"] == field.digest(Path(__file__))
        and meta["base_checkpoint_sha256"] == model.C7
        and meta["catalogue_sha256"] == model.CATALOGUE
        and meta["labels"] == LABELS
        and meta["targets"] == TARGETS
        and meta["gate"] == GATE
        and meta["network_recipe_sha256"] == field.digest(Path(field.__file__))
        and meta["views_recipe_sha256"] == field.digest(Path(numbered.__file__)),
        "Mandatory-turn verifier dependency mismatch",
    )
    net = field.EndSignNet(len(LABELS)).eval()
    net.load_state_dict(
        numbered.weight_state(directory / "weights.pt", meta["weights_sha256"])
    )

    @torch.inference_mode()
    def predict(face, base):
        views = []
        if base[0] in TARGETS.values() and min(face.size) >= GATE["min_native_side"]:
            probabilities = net(numbered.shifted_views(face)).softmax(1).tolist()
            views = [model.rank(LABELS, row) for row in probabilities]
        return decide(base, views)

    return predict


def load_training(intake):
    rows = [json.loads(line) for line in intake.read_text().splitlines()]
    tensors = []
    ids, groups, routes, crops = set(), set(), set(), set()
    for r in rows:
        model.require(
            r["code"] in LABELS
            and r["split"] == "train"
            and r["training_eligible"] is True
            and r["unreflected"] is True
            and r["visual_readings"]
            == [{"DE:209": "R", "DE:209-10": "L", LABELS[0]: "O"}[r["code"]]] * 2,
            "Unverified training label",
        )
        model.require(
            r["source"] in ("gtsign", "mapillary")
            and (
                r["source"] != "gtsign" or r["publisher_train_exclusive_frame"] is True
            )
            and r["rights"]["purpose"] == "internal_classifier_training"
            and r["rights"]["license"] == "CC-BY-SA-4.0"
            and r["rights"]["public_redistribution"] is False,
            "Unverified training source",
        )
        for value, s in (
            (r["picture_id"], ids),
            (r["group_id"], groups),
            (r["sequence_id"], routes),
            (r["sha256_rgb"], crops),
        ):
            model.require(
                value and value not in s, "Shared image, route, training site or face"
            )
            s.add(value)
        path = Path(r["path"])
        with Image.open(
            BytesIO(model.file_bytes(intake.parent / path, 8_000_000, r["sha256"]))
        ) as im:
            model.require(
                im.format == "PNG"
                and im.getexif().get(274, 1) == 1
                and list(im.size) == r["native_size"]
                and min(im.size) >= GATE["min_native_side"]
                and model.sha(im.convert("RGB").tobytes()) == r["sha256_rgb"],
                "Invalid native training crop",
            )
            tensors.append(field.pixels(im))
    return rows, torch.stack(tensors)


def fit(args):
    from .inventory_gtsign import require_training_receipt

    seal = json.loads(model.file_bytes(args.seal, 5_000_000, args.seal_sha256))
    model.require(
        seal["schema"] == "de-mandatory-turn-training-split-v1"
        and seal["train_sha256"] == field.digest(args.intake)
        and seal["complete_site_separation"] is True
        and seal["independent_partition_sha256"] == field.digest(args.test_partition),
        "Training or test group seal changed",
    )
    catalogue = json.loads(model.file_bytes(args.catalogue, 8_000_000, model.CATALOGUE))
    choices = catalogue["exact_matches"][model.C7]
    model.require(
        all(choices.get(code) == label for code, label in TARGETS.items()),
        "Core class routing differs",
    )
    rows, data = load_training(args.intake)
    source_receipt = require_training_receipt(
        args.gtsign_receipt,
        args.intake,
        rows,
        reserved_partition_sha256=seal["independent_partition_sha256"],
    )
    model.require(
        source_receipt == args.gtsign_receipt_sha256, "GTSIGN intake receipt changed"
    )
    indices = defaultdict(list)
    for i, r in enumerate(rows):
        indices[r["code"]].append(i)
    model.require(
        all(len(indices[c]) >= 5 for c in LABELS),
        "Insufficient independent training sites",
    )
    model.require(not args.output.exists(), "Use an empty output destination")
    torch.manual_seed(SEED)
    torch.set_num_threads(4)
    torch.use_deterministic_algorithms(True)
    rng = np.random.default_rng(SEED)
    target = torch.tensor([LABELS.index(r["code"]) for r in rows])
    net = field.EndSignNet(len(LABELS))
    opt = torch.optim.AdamW(net.parameters(), lr=0.001, weight_decay=0.004)
    decay = torch.optim.lr_scheduler.CosineAnnealingLR(opt, EPOCHS, eta_min=0.00003)
    stats = []
    seen = set()
    for ep in range(EPOCHS):
        # Each site has exactly one native image. Cycle every site within a class before repeating it.
        order = np.concatenate(
            [np.resize(rng.permutation(indices[c]), DRAWS_PER_CLASS) for c in LABELS]
        )
        rng.shuffle(order)
        seen.update(order.tolist())
        total = correct = 0
        for start in range(0, len(order), BATCH):
            ix = order[start : start + BATCH]
            batch = field.augment(data[ix].float().div_(255), rng)
            logits = net(batch)
            loss = F.cross_entropy(logits, target[ix], label_smoothing=0.012)
            opt.zero_grad(set_to_none=True)
            loss.backward()
            opt.step()
            total += float(loss.item()) * len(ix)
            correct += int((logits.argmax(1) == target[ix]).sum())
        decay.step()
        stats.append(
            dict(
                epoch=ep + 1, loss=total / len(order), correct=correct, draws=len(order)
            )
        )
    model.require(len(seen) == len(rows), "A training site was never drawn")
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        stage = Path(tmp) / "candidate"
        stage.mkdir(mode=0o700)
        torch.save(net.eval().state_dict(), stage / "weights.pt")
        meta = dict(
            schema="de-mandatory-turn-verifier-v1",
            recipe_sha256=field.digest(Path(__file__)),
            network_recipe_sha256=field.digest(Path(field.__file__)),
            views_recipe_sha256=field.digest(Path(numbered.__file__)),
            catalogue_sha256=model.CATALOGUE,
            ontology_sha256=catalogue["ontology_sha256"],
            base_checkpoint_sha256=model.C7,
            physical_partition_seal_sha256=args.seal_sha256,
            independent_partition_sha256=seal["independent_partition_sha256"],
            intake_sha256=seal["train_sha256"],
            gtsign_intake_receipt_sha256=source_receipt,
            weights_sha256=field.digest(stage / "weights.pt"),
            seed=SEED,
            epochs=EPOCHS,
            batch=BATCH,
            real_crops_sampled=len(seen),
            real_site_count=len(rows),
            real_counts={c: len(ix) for c, ix in indices.items()},
            real_sources=dict(Counter(r["source"] for r in rows)),
            synthetic_crops_sampled=0,
            labels=LABELS,
            targets=TARGETS,
            gate=GATE,
            epoch_stats=stats,
        )
        model.write_json(stage / "candidate.json", meta)
        restored = load_candidate(stage)
        for i in [indices[c][0] for c in LABELS]:
            with (
                Image.open(args.intake.parent / rows[i]["path"]) as probe,
                torch.inference_mode(),
            ):
                views = [
                    model.rank(LABELS, v)
                    for v in net(numbered.shifted_views(probe)).softmax(1).tolist()
                ]
                base = ("arrow_turn_left", 0.9, 0.6)
                model.require(
                    restored(probe, base) == decide(base, views),
                    "Reloaded verifier differs",
                )
        stage.rename(args.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in (
        "seal",
        "intake",
        "test-partition",
        "catalogue",
        "gtsign-receipt",
        "output",
    ):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--seal-sha256", required=True)
    parser.add_argument("--gtsign-receipt-sha256", required=True)
    fit(parser.parse_args())
