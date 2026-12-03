#!/usr/bin/env python3
"""Build a read-only Analytics preview from a frozen field specialist and its per-class qualification."""

import argparse
import json
from pathlib import Path

if __package__:
    from . import predict_panoramax_reclassification as model
    from . import train_de_field_end_specialist as field
else:
    import predict_panoramax_reclassification as model
    import train_de_field_end_specialist as field


def preview_model(inspector, candidate, qualification, expected_qualification_sha):
    catalog = model.catalogue(inspector)
    card_bytes = model.file_bytes(candidate / "candidate.json", 1_000_000)
    card = json.loads(card_bytes)
    report = json.loads(
        model.file_bytes(qualification, 2_000_000, expected_qualification_sha)
    )
    labels = {
        entry["code"]
        for entry in catalog["entries"]
        if entry["code"].startswith("DE:278-") or entry["code"] == "DE:282"
    }
    decisions = report["decisions"]
    model.require(
        report["schema"] == "de-printed-end-qualification-v1"
        and report["new_checkpoint_manifest_sha256"] == model.sha(card_bytes)
        and report["new_weights_sha256"] == card["weights_sha256"]
        and report["physical_partition_sha256"]
        == card["physical_partition_seal_sha256"]
        and report["base_checkpoint_sha256"]
        == card["base_checkpoint_sha256"]
        == model.C7
        and card["catalogue_sha256"] == model.CATALOGUE
        and card["ontology_sha256"] == catalog["ontology_sha256"]
        and set(card["labels"]) == labels | {field.REJECT}
        and len(card["labels"]) == len(labels) + 1
        and set(decisions) == labels
        and all(
            v["decision"] in {"hold", "review_only_preview"} for v in decisions.values()
        ),
        "Qualification differs from the frozen model or printed outputs",
    )
    identity = dict(
        schema="de-field-end-preview-identity-v1",
        base_checkpoint_sha256=model.C7,
        candidate_manifest_sha256=model.sha(card_bytes),
        specialist_weights_sha256=card["weights_sha256"],
        catalogue_sha256=model.CATALOGUE,
        ontology_sha256=card["ontology_sha256"],
        qualification_sha256=expected_qualification_sha,
    )
    identity["checkpoint_sha256"] = model.sha(model.canon(identity))
    allow = sorted(
        code for code in labels if decisions[code]["decision"] == "review_only_preview"
    )
    return identity, allow


def proposal(row, raw, base, allowed):
    accepted = raw["code"]
    qualified = accepted in allowed
    result = {
        k: row[k]
        for k in ("crop_id", "crop_sha256", "render_key", "source_fingerprint")
    }
    result.update(
        code=accepted if qualified else None,
        scope="exact" if qualified else "uncertain",
        reason="withheld_by_field_qualification"
        if accepted and not qualified
        else raw["reason"],
        model_label=raw["raw_code"],
        score=raw["score"],
        margin=raw["margin"],
        raw_candidate_code=accepted,
        raw_candidate_reason=raw["reason"],
        base_label=base[0],
        base_score=base[1],
        base_margin=base[2],
    )
    return result


def predict(inspector, candidate, weights, info, allowed, inventory, output):
    catalog = model.catalogue(inspector)
    rows, sha = model.frozen_inventory(inventory, info["checkpoint_sha256"], catalog)
    incumbent = model.load_predictor(
        inspector, weights, None, catalog["output_labels"][model.C7]
    )
    predict_face = field.load_candidate(candidate)
    proposals = []
    for row in rows:
        model.require(
            model.end_limit_source(row["source_label"]), "End-sign-only preview"
        )
        face = model.face_pixels(inventory.parent.resolve(), row)
        base, _ = incumbent(face, True)
        proposals.append(proposal(row, predict_face(face, base), base, allowed))
    doc = dict(
        schema="panoramax-reclassification-predictions-v1",
        input_sha256=sha,
        checkpoint_sha256=info["checkpoint_sha256"],
        model=info,
        policy=dict(staging_only=True, review_only_classes=allowed),
        rows=proposals,
    )
    model.write_json(output, doc)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("inspector", "candidate", "qualification"):
        parser.add_argument("--" + name, required=True, type=Path)
    parser.add_argument("--qualification-sha256", required=True)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("model-info")
    run = commands.add_parser("predict")
    for name in ("weights", "inventory", "output"):
        run.add_argument("--" + name, required=True, type=Path)
    args = parser.parse_args()
    info, allowed = preview_model(
        args.inspector, args.candidate, args.qualification, args.qualification_sha256
    )
    if args.command == "predict":
        predict(
            args.inspector,
            args.candidate,
            args.weights,
            info,
            allowed,
            args.inventory,
            args.output,
        )
    print(json.dumps(dict(model=info, review_only_classes=allowed), indent=2))
