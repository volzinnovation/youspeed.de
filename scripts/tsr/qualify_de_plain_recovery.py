"""Score a single frozen plain-sign recovery candidate on new sites and earlier field evidence."""

import argparse
import json
from pathlib import Path
import tempfile

from . import predict_panoramax_reclassification as model
from . import qualify_de_end_sign_block as block
from . import qualify_de_field_end_specialist as field
from .train_de_field_end_specialist import load_candidate as load_parent

PROTOCOL = "b040cd0b6048d02566158acc2394ec6a2871e35f9675601eb1151931e680979b"
PRIOR_REPORT = "d5d945682adc1c790fe6a381abff05721161efbd3dde569c442257aed8b2556a"


def read_bound(path, digest, maximum=8_000_000):
    return json.loads(model.file_bytes(path, maximum, digest))


def old_references(issue, digest):
    report = read_bound(issue / "qualification/evaluation.json", digest)
    rows = read_bound(
        issue / "qualification/predictions.json", report["predictions_sha256"]
    )
    return report, {(r["cohort"], r["id"]): r for r in rows}


def old_faces(issue, partition, core):
    seal = read_bound(issue / "partition.json", partition)
    for name, digest in seal["files"].items():
        model.require(
            field.final.archive_hash(issue / name) == digest,
            f"Earlier evaluation file changed: {name}",
        )
    for cohort, path in seal["evaluation_manifests"].items():
        yield from field.manifest_faces(issue / path, cohort)
    yield from field.benchmark_faces(issue.parent / "gtsrb-final", core)


def score(
    cases,
    region,
    catalog,
    first,
    parent,
    candidate,
    reference=None,
    *,
    include_parent_scores=False,
):
    rows = []
    for row, face in cases:
        b, h = first(face, True)
        parent_result = parent(face, b, h)
        result = candidate(face, b, h)
        scored = field.describe_face(row, face, catalog, b, h, result)
        scored.update(
            block=region,
            parent=parent_result["code"],
            parent_reason=parent_result["reason"],
        )
        if include_parent_scores:
            scored.update(
                raw_parent=parent_result["raw_code"],
                parent_score=parent_result["score"],
                parent_margin=parent_result["margin"],
            )
            if "numbered_views" in result:
                scored["numbered_views"] = result["numbered_views"]
        if reference is not None:
            ref = reference[(row["cohort"], row["id"])]
            model.require(
                (
                    scored["rgb_sha256"],
                    scored["truth"],
                    scored["first"],
                    scored["parent"],
                )
                == (ref["rgb_sha256"], ref["truth"], ref["first"], ref["new"]),
                "Historical pixels, identities or baseline decisions changed",
            )
        rows.append(scored)
    ids = {(r["cohort"], r["id"]) for r in rows}
    model.require(
        len(ids) == len(rows) and (reference is None or ids == set(reference)),
        "Incomplete or repeated evaluation rows",
    )
    return rows


def compare(rows, code):
    positives = [r for r in rows if r["role"] == "fresh" and r["truth"] == code]
    return {p: field.correct_groups(positives, p) for p in ("first", "parent", "new")}


def decisions(fresh, prior21, history, codes, rules):
    result = block.class_decisions(fresh, [*prior21, *history], codes, rules)
    for code in block.TARGETS:
        d = result[code]
        current = compare(fresh, code)
        prior = compare(prior21, code)
        d.update(current_sites=current, regression21_sites=prior)
        if current["new"] < current["parent"]:
            d["reasons"].append("lost_new_sites_vs_field_model")
        if code == "DE:282" and prior["new"] <= prior["parent"]:
            d["reasons"].append("plain_coverage_not_recovered_on_21")
        if code != "DE:282" and prior["new"] < prior["parent"]:
            d["reasons"].append("lost_numbered_sites_on_21")
        if d["reasons"]:
            d["decision"] = "hold"
    return result


def evaluate(issue22, inspector, weights, core, seal_sha, candidate_sha, output):
    from .train_de_plain_recovery import load_candidate

    issue20, issue21 = (issue22.parent / i for i in ("issue20", "issue21"))
    seal = read_bound(issue22 / "partition.json", seal_sha)
    read_bound(issue22 / "protocol.json", PROTOCOL)
    model.require(
        seal["protocol_sha256"] == PROTOCOL, "Field qualification protocol changed"
    )
    card = read_bound(issue22 / "candidate/candidate.json", candidate_sha)
    model.require(
        card["physical_partition_seal_sha256"] == seal["training_partition_sha256"]
        and card["schema"] == "de-plain-recovery-v1",
        "Candidate training partition changed",
    )
    model.require(
        card["independent_partition_sha256"] == seal["holdout_manifest_sha256"],
        "Candidate was fitted against a different reserved field block",
    )
    read_bound(issue22 / "holdout/manifest.json", seal["holdout_manifest_sha256"])
    read_bound(issue22 / "diagnostics/review.json", seal["diagnostic_review_sha256"])
    a, old20 = old_references(issue20, block.PRIOR_EVALUATION)
    b, old21 = old_references(issue21, PRIOR_REPORT)
    model.require(
        card["parent_manifest_sha256"] == b["new_checkpoint_manifest_sha256"]
        and card["first_checkpoint_sha256"] == b["first_checkpoint_sha256"],
        "Incompatible baseline checkpoints",
    )
    parentdir = issue20 / "candidate"
    read_bound(parentdir / "candidate.json", card["parent_manifest_sha256"])
    field_parent = load_parent(parentdir)

    def parent(face, base, head):
        return field_parent(face, base)

    new = load_candidate(issue22 / "candidate", parentdir)
    catalog = model.catalogue(inspector)
    specialist = issue20.parent / "end-limit-specialist-c7"
    model.require(
        model.model_info(inspector, specialist)["checkpoint_sha256"]
        == card["first_checkpoint_sha256"],
        "First specialist changed",
    )
    first = model.load_predictor(
        inspector, weights, specialist, catalog["output_labels"][model.C7]
    )
    rules = read_bound(issue20 / "protocol.json", field.PROTOCOL_SHA)["acceptance"]
    codes = sorted(a["decisions"])
    prior_seal = read_bound(issue21 / "partition.json", b["fresh_partition_sha256"])
    fresh = score(
        block.sealed_faces(seal["cases"], issue22),
        "issue22",
        catalog,
        first,
        parent,
        new,
    )
    prior21 = score(
        block.sealed_faces(prior_seal["cases"], issue21),
        "issue21",
        catalog,
        first,
        parent,
        new,
        old21,
    )
    prior20 = score(
        old_faces(issue20, a["physical_partition_sha256"], core),
        "issue20",
        catalog,
        first,
        parent,
        new,
        old20,
    )
    # Extra readings retain separate provenance and never change the frozen #21 truth.
    resolved = seal.get("diagnostic_resolutions", {})
    supplement = []
    for r in prior21:
        if r["id"] in resolved:
            model.require(
                r["truth"] is None, "Supplement can only resolve unknown truth"
            )
            supplement.append(
                dict(
                    r, truth=resolved[r["id"]], role="diagnostic", cohort="supplement21"
                )
            )
    model.require(len(supplement) == len(resolved), "Unmatched diagnostic resolution")
    report = dict(
        schema="de-printed-end-qualification-v1",
        protocol_sha256=PROTOCOL,
        physical_partition_sha256=card["physical_partition_seal_sha256"],
        fresh_partition_sha256=seal_sha,
        prior_evaluation_sha256=PRIOR_REPORT,
        parent_manifest_sha256=card["parent_manifest_sha256"],
        base_checkpoint_sha256=model.C7,
        first_checkpoint_sha256=card["first_checkpoint_sha256"],
        new_checkpoint_manifest_sha256=candidate_sha,
        new_weights_sha256=card["weights_sha256"],
        block_sizes=dict(
            new=len(fresh),
            prior21=len(prior21),
            prior20=len(prior20),
            supplement=len(supplement),
        ),
        fresh_only=field.summarize([r for r in fresh if r["role"] == "fresh"], codes),
        decisions=decisions(fresh, prior21, [*prior20, *supplement], codes, rules),
    )
    model.require(not output.exists(), "Use a fresh evaluation directory")
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "scores"
        stage.mkdir(mode=0o700)
        model.write_json(
            stage / "predictions.json", [*fresh, *prior21, *prior20, *supplement]
        )
        report["predictions_sha256"] = field.final.archive_hash(
            stage / "predictions.json"
        )
        model.write_json(stage / "evaluation.json", report)
        stage.rename(output)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("issue22", "inspector", "weights", "core", "output"):
        parser.add_argument("--" + key, required=True, type=Path)
    parser.add_argument("--seal-sha256", required=True)
    parser.add_argument("--candidate-sha256", required=True)
    args = parser.parse_args()
    report = evaluate(
        args.issue22,
        args.inspector,
        args.weights,
        args.core,
        args.seal_sha256,
        args.candidate_sha256,
        args.output,
    )
    print(
        json.dumps({c: report["decisions"][c] for c in sorted(block.TARGETS)}, indent=2)
    )
