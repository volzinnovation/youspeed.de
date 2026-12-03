"""Qualify a frozen mandatory-turn verifier on independent field signs and GTSRB."""

import argparse
from collections import Counter
import csv
from io import BytesIO, TextIOWrapper
import json
from pathlib import Path
import tempfile
from zipfile import ZipFile

from PIL import Image, ImageOps

from . import evaluate_gtsrb_end_limits as gtsrb
from . import predict_panoramax_reclassification as model
from .qualify_de_plain_recovery import read_bound
from .train_de_mandatory_turn import TARGETS, load_candidate

PROTOCOL = "a0bd78c1dd8f91ba6e1ca75bbfe171470a015c980302fb4331c5d20365eea3d7"
HOLDOUT = "b991f331045bfae34c5d986306dd499603c8ec97b18e269d42da875b9b71acd7"
SPLIT = "2afab1ca516eae939c06fcdeb803a81843f59d7affd33c9a4bf4ca0ead1e29d1"
NATIVE_AUDIT = "1a772735ad097fe525fa46e919ec83c5c9a9192c0ef312dc023b03215e2c3ac8"
FIELD_BASELINE = "f66eea0309ac7fc8f65c1140c053c6a14165dc6635293beed60e9bd27ee46f96"
FIT_AUDIT = "3cba5b1715f5c077c2d21757cfb31e407255c4f7a836ea30f59efef7e80da865"
BENCHMARK_FAMILIES = {
    19: "curve_warning",
    20: "curve_warning",
    35: "straight_only",
    36: "straight_or_turn",
    37: "straight_or_turn",
    38: "keep_side",
    39: "keep_side",
}
CONTROLS = ("curve_warning", "straight_or_turn", "keep_side", "straight_or_immediate")


def native_field_cases(root, cases):
    for r in cases:
        for key in ("path", "source_original_path"):
            (root / r[key]).resolve().relative_to(root.resolve())
        data = model.file_bytes(root / r["path"], 16_000_000, r["sha256"])
        with Image.open(BytesIO(data)) as im:
            face = im.convert("RGB")
        original = model.file_bytes(
            root / r["source_original_path"], 128_000_000, r["source_sha256"]
        )
        with Image.open(BytesIO(original)) as im:
            if r["source_panel"] == "pano":
                im = ImageOps.exif_transpose(im)
            native = im.convert("RGB").crop(tuple(r["bbox"]))
            model.require(
                list(im.size) == r["source_native_size"]
                and native.size == face.size
                and native.tobytes() == face.tobytes(),
                "Field ROI differs from registered photograph",
            )
        model.require(
            list(face.size) == r["native_size"]
            and model.sha(face.tobytes()) == r["rgb_sha256"]
            and r["training_allowed_for_this_partition"] is False,
            "Held-out field crop changed",
        )
        yield (
            dict(
                id=r["id"],
                cohort=r["status"],
                truth=r["truth"],
                family=r["control_family"],
                group=r["group"],
                route=r["route"],
                rgb_sha256=r["rgb_sha256"],
            ),
            face,
        )


def benchmark_cases(root, core):
    for name, digest in gtsrb.DIGESTS.items():
        path = (core if name == gtsrb.CROSSWALK else root) / name
        model.require(
            gtsrb.archive_hash(path) == digest, f"Publisher input changed: {name}"
        )
    with (core / gtsrb.CROSSWALK).open() as stream:
        codes = {
            int(r["gtsrb_class_id"]): r["vzkat_code"] for r in csv.DictReader(stream)
        }
    model.require(
        {codes[33], codes[34]} == TARGETS.keys(), "Publisher turn crosswalk changed"
    )
    old = {
        r["file"]: r
        for r in read_bound(root / "evaluation/predictions.json", FIELD_BASELINE)
    }
    with (
        ZipFile(root / "GTSRB_Final_Test_GT.zip") as gt,
        ZipFile(root / "GTSRB_Final_Test_Images.zip") as photos,
    ):
        with gt.open("GT-final_test.csv") as stream:
            records = list(
                csv.DictReader(TextIOWrapper(stream, encoding="ascii"), delimiter=";")
            )
        model.require(
            len(records) == len({r["Filename"] for r in records}) == 12630
            and {int(r["ClassId"]) for r in records} == set(range(43)),
            "Incomplete GTSRB test panel",
        )
        for r in records:
            name, cls = r["Filename"], int(r["ClassId"])
            raw = photos.read("GTSRB/Final_Test/Images/" + name)
            box, face = gtsrb.publisher_roi(raw, r)
            rgb_sha = model.sha(face.tobytes())
            prior = old.pop(name, None)
            model.require(
                (prior is not None) == (cls in codes),
                "Previous GTSRB reference is incomplete",
            )
            if prior:
                model.require(
                    (model.sha(raw), rgb_sha, list(box), cls, codes[cls])
                    == (
                        prior["ppm_sha256"],
                        prior["rgb_face_sha256"],
                        prior["roi_xyxy"],
                        prior["gtsrb_class_id"],
                        prior["printed_code"],
                    ),
                    "Prior publisher face changed",
                )
            truth = codes.get(cls, "DE:209-30" if cls == 35 else "other")
            yield (
                dict(
                    id=name,
                    cohort="gtsrb",
                    truth=truth,
                    family=BENCHMARK_FAMILIES.get(cls),
                    group=None,
                    route=None,
                    publisher_class=cls,
                    rgb_sha256=rgb_sha,
                    prior_label=prior["incumbent_label"] if prior else None,
                ),
                face,
            )
    model.require(not old, "Publisher examples missing from this run")


def parity_labels(root):
    audit = read_bound(root / "audit.json", NATIVE_AUDIT)
    for name, expected in audit["hashes"].items():
        model.require(
            gtsrb.archive_hash(root / name) == expected,
            f"Historic runtime artifact changed: {name}",
        )
    native = json.loads((root / "native-parity.json").read_bytes())
    ios = json.loads((root / "coreml.json").read_bytes())
    model.require(
        len(ios) == len(native) == len({r["name"] for r in native}) == 330
        and audit["torch_checkpoint"] == model.C7,
        "Native runtime test panel changed",
    )
    for i, (a, b) in enumerate(zip(native, ios, strict=True)):
        model.require(
            b["row"] == i and a["pytorch"] == a["lite"] == b["label"],
            "Historic native turn predictions disagree",
        )
    return {r["name"]: r["pytorch"] for r in native}


def score(cases, base_predict, candidate, labels, parity):
    for row, face in cases:
        base, _ = base_predict(face, False)
        result = candidate(face, base)
        if row.get("prior_label") is not None:
            model.require(
                base[0] == row["prior_label"], "Incumbent GTSRB result changed"
            )
        if row["cohort"] == "gtsrb" and row["truth"] in TARGETS:
            model.require(
                base[0] == parity.pop(row["id"]),
                "Incumbent differs from native runtime results",
            )
        code = result["code"]
        model.require(
            result["base_label"] == base[0]
            and (code is None or (code in TARGETS and base[0] in TARGETS.values()))
            and result["label"] == (TARGETS[code] if code else base[0]),
            "Verifier changed an output outside its registered scope",
        )
        yield dict(
            **row,
            native_size=list(face.size),
            expected=labels.get(row["truth"]),
            base=base[0],
            base_score=base[1],
            base_margin=base[2],
            composed=result["label"],
            accepted=code,
            reason=result["reason"],
            views=result["verifier_views"],
        )


def group_correct(rows, key, expected):
    by_site = {}
    for r in rows:
        by_site.setdefault(r["group"], set()).add(r[key])
    return sum(
        expected in votes and votes <= {None, expected} for votes in by_site.values()
    )


def decide(rows):
    fresh = [r for r in rows if r["cohort"] == "fresh"]
    families = {name: set() for name in CONTROLS}
    for r in fresh:
        name = r["family"]
        if name in ("immediate_turn", "straight_only"):
            name = "straight_or_immediate"
        if name in families:
            families[name].add(r["group"])
    controls = {k: len(v) for k, v in families.items()}
    result = {}
    for code, label in TARGETS.items():
        other, other_label = next((k, v) for k, v in TARGETS.items() if k != code)
        positive = [r for r in fresh if r["truth"] == code]
        n = len({r["group"] for r in positive})
        opposite = len({r["group"] for r in fresh if r["truth"] == other})
        accepted = group_correct(positive, "accepted", code)
        base = group_correct(positive, "base", label)
        composed = group_correct(positive, "composed", label)
        wrong = Counter(
            r["cohort"]
            for r in rows
            if r["truth"]
            and r["accepted"]
            and r["truth"] != r["accepted"]
            and code in (r["truth"], r["accepted"])
        )
        regress = [r for r in rows if r["cohort"] == "gtsrb" and r["truth"] == code]
        reversals = {
            key: sum(r[key] == other_label for r in regress)
            for key in ("base", "composed")
        }
        checks = {
            "sufficient_positive_sites": n >= 5,
            "sufficient_opposite_sites": opposite >= 5,
            "control_family_coverage": min(controls.values()) >= 3,
            "half_sites_accepted_correctly": n > 0 and 2 * accepted >= n,
            "zero_wrong_suggestions": not wrong,
            "fresh_correct_sites_preserved": composed >= base,
            "no_increase_in_publisher_reversals": reversals["composed"]
            <= reversals["base"],
        }
        result[code] = dict(
            decision="review_only_preview" if all(checks.values()) else "hold",
            checks=checks,
            fresh_positive_sites=n,
            fresh_opposite_sites=opposite,
            fresh_accepted_correct=accepted,
            fresh_correct_base=base,
            fresh_correct_composed=composed,
            fresh_controls=controls,
            wrong_suggestions_touching_class=dict(wrong),
            publisher_reversals=reversals,
        )
    return result


def breakdown(rows):
    summary = {}
    for r in rows:
        panel = summary.setdefault(r["cohort"], {})
        count = panel.setdefault(r["family"] or r["truth"] or "unresolved", Counter())
        count["images"] += 1
        if r["expected"]:
            count["known_base_label"] += 1
            for key in ("base", "composed"):
                count[key + "_correct"] += int(r[key] == r["expected"])
        count["correct_suggestion"] += int(
            bool(r["accepted"]) and r["truth"] == r["accepted"]
        )
        count["wrong_suggestion"] += int(
            bool(r["accepted"] and r["truth"]) and r["truth"] != r["accepted"]
        )
        count["abstained"] += int(r["accepted"] is None)
        count["changed"] += int(r["base"] != r["composed"])
    return summary


def evaluate(issue, core, inspector, weights, candidate_sha, output):
    seal = read_bound(issue / "train/split.json", SPLIT)
    protocol = read_bound(issue / "protocol.json", PROTOCOL)
    cases = read_bound(issue / "holdout/manifest.json", HOLDOUT)
    card = read_bound(issue / "candidate/candidate.json", candidate_sha)
    model.file_bytes(issue / "train/intake.jsonl", 16_000_000, seal["train_sha256"])
    model.require(
        card["intake_sha256"] == seal["train_sha256"]
        and seal["complete_site_separation"] is True
        and card["physical_partition_seal_sha256"] == SPLIT
        and seal["protocol_sha256"] == PROTOCOL
        and card["independent_partition_sha256"]
        == seal["independent_partition_sha256"]
        == HOLDOUT
        and protocol["targets"] == TARGETS,
        "Candidate and evaluation partitions disagree",
    )
    receipt = read_bound(
        issue.parent / "issue24/inventory/receipt.json",
        card["gtsign_intake_receipt_sha256"],
    )
    model.require(
        receipt["training_ledger_sha256"] == card["intake_sha256"],
        "Publisher receipt and fitted examples differ",
    )
    fit_audit = read_bound(issue / "holdout/final-fit-audit.json", FIT_AUDIT)
    model.require(
        fit_audit["roster_sha256"] == seal["train_sha256"]
        and fit_audit["native_crops"] == card["real_site_count"]
        and fit_audit["nongeolocated"] == 0
        and all(
            fit_audit[k] == []
            for k in ("site_hits", "near_pixels", "identifier_or_exact_hits")
        ),
        "Fit audit incomplete or overlaps the held-out panel",
    )
    catalog = model.catalogue(inspector)
    labels = catalog["exact_matches"][model.C7]
    model.require(
        all(labels[k] == v for k, v in TARGETS.items())
        and card["ontology_sha256"] == catalog["ontology_sha256"],
        "Candidate no longer matches Core directions",
    )
    predictor = model.load_predictor(
        inspector, weights, None, catalog["output_labels"][model.C7]
    )
    candidate = load_candidate(issue / "candidate")
    parity = parity_labels(issue.parent / "directional-review/mandatory-turn")
    rows = list(
        score(
            native_field_cases(issue / "holdout", cases),
            predictor,
            candidate,
            labels,
            parity,
        )
    )
    rows.extend(
        score(
            benchmark_cases(issue.parent / "gtsrb-final", core),
            predictor,
            candidate,
            labels,
            parity,
        )
    )
    model.require(
        not parity and len({(r["cohort"], r["id"]) for r in rows}) == len(rows),
        "Incomplete evaluation",
    )
    summary = dict(
        schema="de-mandatory-turn-qualification-v1",
        protocol_sha256=PROTOCOL,
        holdout_sha256=HOLDOUT,
        split_sha256=SPLIT,
        candidate_sha256=candidate_sha,
        weights_sha256=card["weights_sha256"],
        base_sha256=model.C7,
        catalogue_sha256=model.CATALOGUE,
        ontology_sha256=card["ontology_sha256"],
        final_fit_audit_sha256=FIT_AUDIT,
        gtsign_receipt_sha256=card["gtsign_intake_receipt_sha256"],
        native_audit_sha256=NATIVE_AUDIT,
        prior_field_predictions_sha256=FIELD_BASELINE,
        source_archives=gtsrb.DIGESTS,
        native_runtime_parity=330,
        prior_field_parity=2790,
        training_sites=card["real_site_count"],
        counts=Counter(r["cohort"] for r in rows),
        decisions=decide(rows),
        by_family=breakdown(rows),
        reasons=Counter(r["reason"] for r in rows),
    )
    model.require(not output.exists(), "Use a new result directory")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "result"
        stage.mkdir(mode=0o700)
        model.write_json(stage / "predictions.json", rows)
        summary["predictions_sha256"] = gtsrb.archive_hash(stage / "predictions.json")
        model.write_json(stage / "evaluation.json", summary)
        stage.rename(output)
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("issue", "core", "inspector", "weights", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--candidate-sha", required=True)
    print(json.dumps(evaluate(**vars(parser.parse_args()))["decisions"], indent=2))
