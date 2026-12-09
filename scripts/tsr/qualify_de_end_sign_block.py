"""Evaluate the locked #20 specialist on a new, independently adjudicated site block."""

import argparse
from io import BytesIO
import json
from pathlib import Path
import tempfile

from PIL import Image

from . import predict_panoramax_reclassification as model
from . import qualify_de_field_end_specialist as previous
from .train_de_field_end_specialist import load_candidate

TARGETS = {"DE:282", "DE:278-70", "DE:278-80"}
PRIOR_EVALUATION = "99df9f91a8c9735d3bb28ae039379819e59336672d5a29495c3de6319c375c51"
BLOCK_PROTOCOL = "82a001e637a92f2fc5028b6d71f76c0b43cd824cf7a16a160136e68799c37c32"


def class_decisions(rows, history, codes, rules):
    # Prior sites may veto a wrong proposal. Only the new block supplies fresh sites.
    old = [dict(r, role="regression") for r in history]
    decisions = previous.decide([*rows, *old], codes, rules)
    for code, result in decisions.items():
        if code not in TARGETS:
            result["decision"] = "hold"
            result["reasons"].append("outside_requested_classes")
    return decisions


def sealed_faces(cases, root):
    model.require(
        cases and len({r["id"] for r in cases}) == len(cases),
        "No cases or duplicate evidence identity",
    )
    for case in cases:
        model.require(
            case["role"] in {"fresh", "diagnostic", "ambiguous"},
            "Invalid exposure disposition",
        )
        if case["role"] == "fresh":
            model.require(
                all(
                    case.get(k)
                    for k in ("truth", "group", "route", "source_url", "coordinates")
                ),
                "Fresh case lacks site, route, independently established truth or provenance",
            )
        raw = model.file_bytes(root / case["path"], 32_000_000, case["sha256"])
        with Image.open(BytesIO(raw)) as im:
            face = im.convert("RGB")
        model.require(
            list(face.size) == case["size"]
            and model.sha(face.tobytes()) == case["rgb_sha256"],
            "Adjudicated face pixels changed",
        )
        row = {
            k: case[k]
            for k in ("id", "truth", "group", "route", "cohort", "role", "source_url")
        }
        yield row, face


def evaluate(issue20, inspector, weights, seal_path, expected_sha, output):
    seal = json.loads(model.file_bytes(seal_path, 8_000_000, expected_sha))
    protocol = json.loads(
        model.file_bytes(seal_path.parent / "protocol.json", 32_000, BLOCK_PROTOCOL)
    )
    model.require(
        seal["protocol_sha256"] == BLOCK_PROTOCOL
        and set(protocol["targets"]) == TARGETS,
        "Independent field protocol changed",
    )
    prior = json.loads(
        model.file_bytes(
            issue20 / "qualification/evaluation.json", 2_000_000, PRIOR_EVALUATION
        )
    )
    old_rows = json.loads(
        model.file_bytes(
            issue20 / "qualification/predictions.json",
            8_000_000,
            prior["predictions_sha256"],
        )
    )
    model.require(
        prior["new_weights_sha256"] == protocol["weights"]
        and prior["protocol_sha256"] == previous.PROTOCOL_SHA,
        "Original qualification changed",
    )
    rules = json.loads(
        model.file_bytes(issue20 / "protocol.json", 16_000, previous.PROTOCOL_SHA)
    )["acceptance"]
    candidate = issue20 / "candidate"
    model.file_bytes(
        candidate / "candidate.json", 1_000_000, prior["new_checkpoint_manifest_sha256"]
    )
    catalog = model.catalogue(inspector)
    specialist = issue20.parent / "end-limit-specialist-c7"
    model.require(
        model.model_info(inspector, specialist)["checkpoint_sha256"]
        == prior["first_checkpoint_sha256"],
        "First specialist changed",
    )
    codes = sorted(prior["decisions"])
    first = model.load_predictor(
        inspector, weights, specialist, catalog["output_labels"][model.C7]
    )
    new = load_candidate(candidate)
    rows = [
        previous.score_face(row, face, catalog, first, new)
        for row, face in sealed_faces(seal["cases"], seal_path.parent)
    ]
    report = {
        k: prior[k]
        for k in (
            "schema",
            "physical_partition_sha256",
            "base_checkpoint_sha256",
            "first_checkpoint_sha256",
            "new_checkpoint_manifest_sha256",
            "new_weights_sha256",
            "protocol_sha256",
        )
    }
    report.update(
        prior_evaluation_sha256=PRIOR_EVALUATION,
        fresh_partition_sha256=expected_sha,
        fresh_protocol_sha256=BLOCK_PROTOCOL,
        rows=len(rows),
        cohorts=previous.summarize(rows, codes),
        fresh_only=previous.summarize([r for r in rows if r["role"] == "fresh"], codes),
        decisions=class_decisions(rows, old_rows, codes, rules),
    )
    model.require(not output.exists(), "Use a fresh evaluation directory")
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "scores"
        stage.mkdir(mode=0o700)
        model.write_json(stage / "predictions.json", rows)
        report["predictions_sha256"] = model.sha(
            (stage / "predictions.json").read_bytes()
        )
        model.write_json(stage / "evaluation.json", report)
        stage.rename(output)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("issue20", "inspector", "weights", "seal", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--seal-sha256", required=True)
    args = parser.parse_args()
    result = evaluate(
        args.issue20,
        args.inspector,
        args.weights,
        args.seal,
        args.seal_sha256,
        args.output,
    )
    print(json.dumps({c: result["decisions"][c] for c in sorted(TARGETS)}, indent=2))
