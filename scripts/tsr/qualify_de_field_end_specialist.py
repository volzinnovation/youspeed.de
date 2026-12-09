#!/usr/bin/env python3
"""Compare three frozen classifiers on the same native field faces and decide by printed class."""

import argparse
from collections import Counter, defaultdict
import csv
from io import BytesIO
import json
from pathlib import Path
import tempfile
from zipfile import ZipFile

from PIL import Image

from . import evaluate_gtsrb_end_limits as final
from . import evaluate_gtsrb_end_tracks as tracks
from . import predict_panoramax_reclassification as model
from .train_de_field_end_specialist import load_candidate

ABSTAIN = "abstain"
PROTOCOL_SHA = "4938d4d1582840de8a0505ba570b1c8a6bbfb6b3c7f312f5d30fa93ce1639db6"
DISPOSITION_SHA = "273e8bf19b8ddfdd03a364a9601569474d8565cbe97237ae5fbbab063f5110aa"


def manifest_faces(path, cohort):
    with path.open(encoding="utf-8") as f:
        rows = (
            list(csv.DictReader(f))
            if path.suffix == ".csv"
            else [json.loads(line) for line in f]
        )
    for r in rows:
        photo = (path.parent / r["path"]).resolve()
        raw = model.file_bytes(photo, 32_000_000, r["sha256"])
        with Image.open(BytesIO(raw)) as im:
            face = im.convert("RGB")
        role = r["status"] if cohort == "commons" else "reserved"
        yield (
            dict(
                id=r["id"],
                truth=r["code"] or None,
                group=r["group_id"] if cohort == "december" else r["physical_group"],
                route=r["sequence_id"] if cohort == "december" else r["route_group"],
                role=role,
                cohort=cohort,
                png_sha256=r["sha256"],
            ),
            face,
        )


def benchmark_faces(root, core):
    with ZipFile(root / "GTSRB_Final_Test_Images.zip") as photos:
        for r in json.loads((root / "locked/predictions.json").read_bytes()):
            raw = photos.read("GTSRB/Final_Test/Images/" + r["file"])
            model.require(
                model.sha(raw) == r["ppm_sha256"], "Publisher final-test source drift"
            )
            with Image.open(BytesIO(raw)) as im:
                face = im.convert("RGB").crop(tuple(r["roi_xyxy"]))
            model.require(
                model.sha(face.tobytes()) == r["rgb_face_sha256"],
                "Changed final-test ROI",
            )
            yield (
                dict(
                    id=r["file"],
                    truth=r["printed_code"],
                    group=None,
                    route=None,
                    cohort="gtsrb-final",
                    role="regression",
                    prior_reference=r["candidate_code"],
                ),
                face,
            )
    for r, face in tracks.publisher_faces(
        root / "GTSRB_Final_Training_Images.zip", tracks.assessment_classes(core)
    ):
        yield (
            dict(
                id=r["member"],
                truth=r["printed_code"],
                group=r["track"],
                route=None,
                cohort="gtsrb-tracks",
                role="regression",
            ),
            face,
        )


def outcome(row, prediction):
    code = row[prediction]
    if not code:
        return ABSTAIN
    return "correct" if code == row["truth"] else "wrong"


def correct_groups(rows, predictor):
    sites = defaultdict(set)
    for r in rows:
        sites[r["group"]].add(outcome(r, predictor))
    return sum("correct" in votes and "wrong" not in votes for votes in sites.values())


def decide(rows, codes, rules):
    fresh = [r for r in rows if r["role"] == "fresh" and r["truth"]]
    result = {}
    for code in codes:
        target = [r for r in fresh if r["truth"] == code]
        n = len({r["group"] for r in target})
        opposite = {
            r["group"]
            for r in fresh
            if r["truth"] in codes and (r["truth"] == "DE:282") != (code == "DE:282")
        }
        controls = {r["group"] for r in fresh if r["truth"] not in codes}
        correct = correct_groups(target, "new")
        prior = correct_groups(target, "first")
        wrong = Counter(
            r["cohort"]
            for r in rows
            if r["truth"]
            and r["new"]
            and r["truth"] != r["new"]
            and code in (r["truth"], r["new"])
        )
        reasons = []
        if n < rules["min_fresh_positive_sites"]:
            reasons.append("insufficient_positive_sites")
        if len(opposite) < rules["min_fresh_opposite_sites"]:
            reasons.append("insufficient_opposite_sites")
        if len(controls) < rules["min_fresh_control_sites"]:
            reasons.append("insufficient_control_sites")
        if not n or correct / n < rules["min_fresh_correct_site_recall"]:
            reasons.append("low_site_recall")
        if correct < prior:
            reasons.append("fewer_correct_sites_than_first_specialist")
        if sum(wrong.values()) > rules["max_wrong_accepted_touching_class"]:
            reasons.append("wrong_accepted_class")
        result[code] = dict(
            decision="hold" if reasons else "review_only_preview",
            reasons=reasons,
            positive_sites=n,
            opposite_sites=len(opposite),
            control_sites=len(controls),
            first_correct_sites=prior,
            new_correct_sites=correct,
            wrong_by_cohort=dict(wrong),
        )
    return result


def summarize(rows, codes, predictors=("incumbent", "first", "new")):
    output = {}
    for cohort in sorted({r["cohort"] for r in rows}):
        subset = [r for r in rows if r["cohort"] == cohort and r["truth"]]
        summary = {}
        for predictor in predictors:
            confusion = defaultdict(Counter)
            harmful = defaultdict(set)
            into_unlimited = into_numbered = non_end_proposals = 0
            counts = Counter(correct=0, wrong=0, abstain=0)
            for r in subset:
                truth, code = r["truth"], r[predictor]
                confusion[truth][code or ABSTAIN] += 1
                if truth in codes:
                    counts[outcome(r, predictor)] += 1
                    if code and code != truth and r["group"]:
                        harmful[truth].add(r["group"])
                    into_unlimited += bool(code == "DE:282" and truth != code)
                    into_numbered += bool(truth == "DE:282" and code and code != truth)
                elif code:
                    non_end_proposals += 1
            summary[predictor] = dict(
                target_faces=counts,
                numbered_vs_unlimited=dict(
                    correct=counts["correct"]
                    + counts["wrong"]
                    - into_unlimited
                    - into_numbered,
                    wrong=into_unlimited + into_numbered,
                    abstained=counts["abstain"],
                ),
                numbered_to_DE282=into_unlimited,
                DE282_to_numbered=into_numbered,
                wrong_control_proposals=non_end_proposals,
                confusion=confusion,
                known_sites_with_wrong_proposal={c: len(s) for c, s in harmful.items()},
            )
        output[cohort] = dict(
            faces=len(subset),
            known_site_count=len({r["group"] for r in subset if r["group"]}),
            models=summary,
        )
    return output


def score_face(row, face, incumbent, first, new):
    base, head = first(face, True)
    return describe_face(row, face, incumbent, base, head, new(face, base))


def describe_face(row, face, incumbent, base, head, c):
    ident = model.sha(face.tobytes())
    binding = dict(
        crop_id=row["id"],
        crop_sha256=ident,
        source_fingerprint=ident,
        render_key=ident,
        source_label="maxspeed:end",
    )
    a = model.classify(binding, base, None, incumbent)
    b = model.classify(binding, base, head, incumbent)
    if "prior_reference" in row:
        model.require(
            row.pop("prior_reference") == b["code"],
            "Frozen baseline did not reproduce",
        )
    return dict(
        **row,
        native_size=face.size,
        rgb_sha256=ident,
        base_label=base[0],
        base_score=base[1],
        incumbent=a["code"],
        first=b["code"],
        new=c["code"],
        new_reason=c["reason"],
        raw_new=c["raw_code"],
        new_score=c["score"],
        new_margin=c["margin"],
    )


def evaluate(issue, core, inspector, weights, output):
    seal_path = issue / "partition.json"
    seal = json.loads(seal_path.read_bytes())
    for name, digest in seal["files"].items():
        model.require(
            final.archive_hash(issue / name) == digest, f"Partition drift: {name}"
        )
    model.require(
        final.archive_hash(issue / "protocol.json") == PROTOCOL_SHA,
        "Decision protocol drift",
    )
    incumbent = model.catalogue(inspector)
    specialist = issue.parent / "end-limit-specialist-c7"
    codes = json.loads((specialist / "classes.json").read_bytes())
    candidate_dir = issue / "candidate"
    card = json.loads((candidate_dir / "candidate.json").read_bytes())
    model.require(
        card["physical_partition_seal_sha256"] == final.archive_hash(seal_path),
        "Candidate used another partition",
    )
    first = model.load_predictor(
        inspector, weights, specialist, incumbent["output_labels"][model.C7]
    )
    new = load_candidate(candidate_dir)

    # A post-membership provenance audit may only demote a site to diagnostic.
    # It must have been frozen before the candidate is scored.
    exposure_path = issue / "holdout/commons/pre-score-disposition.json"
    provenance = json.loads(model.file_bytes(exposure_path, 64_000, DISPOSITION_SHA))
    model.require(
        provenance["partition_sha256"] == final.archive_hash(seal_path),
        "Site disposition belongs to another partition",
    )
    demoted = set(provenance["diagnostic_ids"])

    def cases():
        for cohort, path in seal["evaluation_manifests"].items():
            yield from manifest_faces(issue / path, cohort)
        yield from benchmark_faces(issue.parent / "gtsrb-final", core)

    rows = []
    for row, face in cases():
        if row["cohort"] == "commons" and row["id"] in demoted:
            row["role"] = "ancestry_uncertain"
        rows.append(score_face(row, face, incumbent, first, new))
    ids = {(r["cohort"], r["id"]) for r in rows}
    model.require(len(ids) == len(rows), "Duplicate field identity")
    rules = json.loads((issue / "protocol.json").read_bytes())["acceptance"]
    report = dict(
        schema="de-printed-end-qualification-v1",
        rows=len(rows),
        protocol_sha256=PROTOCOL_SHA,
        physical_partition_sha256=final.archive_hash(seal_path),
        base_checkpoint_sha256=model.C7,
        first_checkpoint_sha256=model.model_info(inspector, specialist)[
            "checkpoint_sha256"
        ],
        new_weights_sha256=card["weights_sha256"],
        new_checkpoint_manifest_sha256=final.archive_hash(
            candidate_dir / "candidate.json"
        ),
        site_disposition_sha256=final.archive_hash(exposure_path),
        fresh_only=summarize([r for r in rows if r["role"] == "fresh"], codes),
        cohorts=summarize(rows, codes),
        decisions=decide(rows, codes, rules),
    )
    model.require(not output.exists(), "Use a fresh evaluation directory")
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "scores"
        stage.mkdir(mode=0o700)
        model.write_json(stage / "predictions.json", rows)
        report["predictions_sha256"] = final.archive_hash(stage / "predictions.json")
        model.write_json(stage / "evaluation.json", report)
        stage.rename(output)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("issue", "core", "inspector", "weights", "output"):
        parser.add_argument("--" + key, type=Path, required=True)
    report = evaluate(**{k: p.resolve() for k, p in vars(parser.parse_args()).items()})
    print(json.dumps({c: r["decision"] for c, r in report["decisions"].items()}))
