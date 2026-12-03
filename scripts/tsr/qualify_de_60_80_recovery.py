"""Compare the locked numbered-end recovery model with #22 on disjoint native field signs."""

import argparse
from collections import defaultdict
import json
from pathlib import Path
import tempfile

from . import predict_panoramax_reclassification as model
from . import qualify_de_end_sign_block as block
from . import qualify_de_field_end_specialist as field
from . import qualify_de_plain_recovery as plain
from .prepare_end_limit_field_intake import distance

PROTOCOL = "64ed381e2665e9e5e3df9fc78883212a3de7b98e07e6d37797db2922022251dd"
PRIOR_REPORT = "6acfee63f30b47550491e982553ffc2b9532389969e05cedfa8c8ca5bc57007b"
FOLLOWUP = "c4829be3e7dfc93531f897504b285f05275beb6f3da3b9808ae650c380a185d0"
PAIR = {"DE:278-60": "DE:278-80", "DE:278-80": "DE:278-60"}
TARGETS = block.TARGETS | PAIR.keys()


def partition(issue, train_sha, holdout_sha):
    """Bind the final training and test manifests to the same reserved physical sites."""
    split = plain.read_bound(issue / "intake/split.json", train_sha)
    test = plain.read_bound(issue / "holdout/manifest.json", holdout_sha)
    plain.read_bound(issue / "protocol.json", PROTOCOL)
    model.require(
        split["independent_partition_sha256"] == holdout_sha
        and split["complete_site_separation"] is True,
        "Independent training split changed",
    )
    training = [
        json.loads(line)
        for line in model.file_bytes(
            issue / "intake/train.jsonl", 16_000_000, split["train_sha256"]
        ).splitlines()
    ]

    def locations(row):
        return [p for p in (row["coordinates"], row.get("camera_coordinates")) if p]

    points = [p for r in training for p in locations(r)]
    cases = []
    nearest = float("inf")
    for r in test:
        model.require(
            not any(
                r["image_id"] == t["picture_id"]
                or r["route"] == t["sequence_id"]
                or r["rgb_sha256"] == t["sha256_rgb"]
                for t in training
            ),
            "Shared field image, route or crop in training and testing",
        )
        for p in locations(r):
            nearest = min(nearest, min(distance(p, fit) for fit in points))
        model.require(locations(r) and nearest > 250, "Training and test sites overlap")
        path = (issue / "holdout" / r["path"]).resolve().relative_to(issue.resolve())
        model.require(
            bool(r.get("code")) == (r["status"] in {"fresh", "diagnostic"}),
            "Field truth and adjudication status disagree",
        )
        for other in cases:
            if (
                r["image_id"] == other["image_id"]
                or r["rgb_sha256"] == other["rgb_sha256"]
                or distance(r["coordinates"], other["coordinates"]) <= 250
            ):
                model.require(
                    r["group"] == other["group"], "Repeated site credited separately"
                )
        cases.append(
            dict(
                id=r["id"],
                truth=r.get("code"),
                cohort=r["source_panel"],
                role=r["status"],
                group=r["group"],
                route=r["route"],
                path=str(path),
                size=r["native_size"],
                sha256=r["sha256"],
                rgb_sha256=r["rgb_sha256"],
                coordinates=r["coordinates"],
                source_url=r["source_url"],
                image_id=r["image_id"],
            )
        )
    # Verify the original crop bytes and dimensions before sealing, as well as on every replay.
    for _ in block.sealed_faces(cases, issue):
        pass
    result = dict(
        schema="de-numbered-end-site-block-v1",
        protocol_sha256=PROTOCOL,
        training_partition_sha256=train_sha,
        training_ledger_sha256=split["train_sha256"],
        holdout_manifest_sha256=holdout_sha,
        nearest_train_test_m=round(nearest),
        cases=cases,
    )
    model.write_json(issue / "partition.json", result)


def decisions(fresh, historical, codes, rules):
    regression = [dict(r, role="regression") for r in historical]
    outcome = field.decide([*fresh, *regression], codes, rules)
    for code, verdict in outcome.items():
        reasons = verdict["reasons"]
        if code not in TARGETS:
            reasons.append("outside_requested_classes")
        else:
            comparison = plain.compare(fresh, code)
            verdict["fresh_correct_sites"] = comparison
            verdict["prior_correct_sites"] = {
                name: plain.compare([r for r in historical if r["block"] == name], code)
                for name in ("issue22", "issue21")
            }
            if comparison["new"] < comparison["parent"]:
                reasons.append("lost_fresh_coverage_vs_22")
            if any(
                c["new"] < c["parent"] for c in verdict["prior_correct_sites"].values()
            ):
                reasons.append("lost_prior_site_coverage_vs_22")
            if code in PAIR:
                opposite = {
                    r["group"]
                    for r in fresh
                    if r["role"] == "fresh" and r["truth"] == PAIR[code]
                }
                verdict["other_speed_sites"] = len(opposite)
                if len(opposite) < rules["min_fresh_opposite_sites"]:
                    reasons.append("insufficient_60_80_comparison_sites")
        verdict["decision"] = "hold" if reasons else "review_only_preview"
    return outcome


def previous_panels(root, core, prior):
    ref = plain.read_bound(
        root / "issue22/qualification/predictions.json", prior["predictions_sha256"]
    )
    refs = defaultdict(dict)
    for r in ref:
        key = (r["cohort"], r["id"])
        model.require(key not in refs[r["block"]], "Duplicate previous prediction")
        refs[r["block"]][key] = r
    # Supplemental readings concern existing pixels, never another independent test face.
    supplemental = {r["id"]: r["truth"] for r in ref if r["cohort"] == "supplement21"}
    for identifier in supplemental:
        del refs["issue21"][("supplement21", identifier)]
    followup = plain.read_bound(
        root / "issue22/diagnostics/followup/receipt.json", FOLLOWUP
    )
    g026 = next(r for r in followup["records"] if r["case"] == "g026")
    supplemental["gtsign-g026"] = g026["postseal_code"]
    report21 = plain.read_bound(
        root / "issue21/qualification/evaluation.json", prior["prior_evaluation_sha256"]
    )
    report20 = plain.read_bound(
        root / "issue20/qualification/evaluation.json", block.PRIOR_EVALUATION
    )
    panels = {}
    for name, report in (("issue22", prior), ("issue21", report21)):
        directory = root / name
        seal = plain.read_bound(
            directory / "partition.json", report["fresh_partition_sha256"]
        )
        panels[name] = block.sealed_faces(seal["cases"], directory)
    panels["issue20"] = plain.old_faces(
        root / "issue20", report20["physical_partition_sha256"], core
    )
    return panels, refs, supplemental


def evaluate(issue, inspector, core, weights, seal_sha, candidate_sha, output):
    from . import train_de_60_80_recovery as numbered
    from .train_de_plain_recovery import load_candidate as load_plain

    root = issue.parent
    seal = plain.read_bound(issue / "partition.json", seal_sha)
    protocol = plain.read_bound(issue / "protocol.json", PROTOCOL)
    model.require(
        seal["protocol_sha256"] == PROTOCOL and set(protocol["targets"]) == TARGETS,
        "Field protocol changed",
    )
    card = plain.read_bound(issue / "candidate/candidate.json", candidate_sha)
    prior = plain.read_bound(
        root / "issue22/qualification/evaluation.json", PRIOR_REPORT
    )
    model.require(
        card["schema"] == "de-60-80-recovery-v1"
        and card["physical_partition_seal_sha256"] == seal["training_partition_sha256"]
        and card["intake_sha256"] == seal["training_ledger_sha256"]
        and card["independent_partition_sha256"] == seal["holdout_manifest_sha256"]
        and card["parent_manifest_sha256"] == prior["new_checkpoint_manifest_sha256"]
        and card["field_manifest_sha256"] == prior["parent_manifest_sha256"]
        and card["first_checkpoint_sha256"] == prior["first_checkpoint_sha256"],
        "Numbered model differs from its sealed partition or reference models",
    )
    plain.read_bound(issue / "holdout/manifest.json", seal["holdout_manifest_sha256"])
    plain.read_bound(issue / "intake/split.json", seal["training_partition_sha256"])
    field_dir, parent_dir = root / "issue20/candidate", root / "issue22/candidate"
    specialist = root / "end-limit-specialist-c7"
    model.require(
        model.model_info(inspector, specialist)["checkpoint_sha256"]
        == card["first_checkpoint_sha256"],
        "First specialist changed",
    )
    catalog = model.catalogue(inspector)
    first = model.load_predictor(
        inspector, weights, specialist, catalog["output_labels"][model.C7]
    )
    parent = load_plain(parent_dir, field_dir)
    candidate = numbered.load_candidate(issue / "candidate", parent_dir, field_dir)
    panels, references, supplemental = previous_panels(root, core, prior)
    scores = {}
    for name, cases in {
        "issue23": block.sealed_faces(seal["cases"], issue),
        **panels,
    }.items():
        scores[name] = plain.score(
            cases,
            name,
            catalog,
            first,
            parent,
            candidate,
            references.get(name),
            include_parent_scores=True,
        )
    extra = [
        dict(r, truth=supplemental[r["id"]], role="diagnostic", cohort="supplement21")
        for r in scores["issue21"]
        if r["id"] in supplemental and r["truth"] is None
    ]
    model.require(
        len(extra) == len(supplemental), "Missing independent supplemental readings"
    )
    old = [*scores["issue22"], *scores["issue21"], *scores["issue20"], *extra]
    all_rows = scores["issue23"] + old
    model.require(
        all(r["new"] == r["parent"] for r in all_rows if r["parent"] is not None),
        "Recovery displaced an accepted #22 code",
    )
    rules = plain.read_bound(root / "issue20/protocol.json", field.PROTOCOL_SHA)[
        "acceptance"
    ]
    codes = sorted(prior["decisions"])
    report = dict(
        schema="de-printed-end-qualification-v1",
        protocol_sha256=PROTOCOL,
        physical_partition_sha256=seal["training_partition_sha256"],
        fresh_partition_sha256=seal_sha,
        prior_evaluation_sha256=PRIOR_REPORT,
        parent_manifest_sha256=card["parent_manifest_sha256"],
        field_manifest_sha256=card["field_manifest_sha256"],
        first_checkpoint_sha256=card["first_checkpoint_sha256"],
        base_checkpoint_sha256=model.C7,
        new_checkpoint_manifest_sha256=candidate_sha,
        new_weights_sha256=card["weights_sha256"],
        block_sizes={k: len(v) for k, v in scores.items()},
        supplemental_rows=len(extra),
        decisions=decisions(scores["issue23"], old, codes, rules),
        fresh_only=field.summarize(
            [r for r in scores["issue23"] if r["role"] == "fresh"],
            codes,
            predictors=("first", "parent", "new"),
        ),
    )
    model.require(not output.exists(), "Use a fresh evaluation directory")
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "scores"
        stage.mkdir(mode=0o700)
        model.write_json(stage / "predictions.json", all_rows)
        report["predictions_sha256"] = field.final.archive_hash(
            stage / "predictions.json"
        )
        model.write_json(stage / "evaluation.json", report)
        stage.rename(output)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--issue", type=Path, required=True)
    commands = parser.add_subparsers(dest="command", required=True)
    freeze = commands.add_parser("seal")
    freeze.add_argument("--train-sha256", required=True)
    freeze.add_argument("--holdout-sha256", required=True)
    score = commands.add_parser("score")
    for name in ("inspector", "core", "weights", "output"):
        score.add_argument("--" + name, type=Path, required=True)
    score.add_argument("--seal-sha256", required=True)
    score.add_argument("--candidate-sha256", required=True)
    args = parser.parse_args()
    if args.command == "seal":
        partition(args.issue, args.train_sha256, args.holdout_sha256)
        print(field.final.archive_hash(args.issue / "partition.json"))
    else:
        result = evaluate(
            args.issue,
            args.inspector,
            args.core,
            args.weights,
            args.seal_sha256,
            args.candidate_sha256,
            args.output,
        )
        print(
            json.dumps({c: result["decisions"][c] for c in sorted(TARGETS)}, indent=2)
        )
