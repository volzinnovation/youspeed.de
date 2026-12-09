#!/usr/bin/env python3
"""Build a read-only Analytics preview from a frozen field specialist and its per-class qualification."""

import argparse
import json
from pathlib import Path

if not __package__:  # Support the direct script entry point, including its nested models.
    import sys

    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    __package__ = "scripts.tsr"

from . import predict_panoramax_reclassification as model
from . import train_de_field_end_specialist as field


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
    if card.get("schema") in {"de-plain-recovery-v1", "de-60-80-recovery-v1"}:
        model.require(
            report.get("parent_manifest_sha256") == card["parent_manifest_sha256"]
            and report.get("first_checkpoint_sha256")
            == card["first_checkpoint_sha256"],
            "Recovery qualification has different reference models",
        )
        identity.update(
            parent_manifest_sha256=card["parent_manifest_sha256"],
            first_checkpoint_sha256=card["first_checkpoint_sha256"],
        )
        if card["schema"] == "de-60-80-recovery-v1":
            model.require(
                report.get("field_manifest_sha256") == card["field_manifest_sha256"],
                "Numbered recovery qualification has a different field specialist",
            )
            identity["field_manifest_sha256"] = card["field_manifest_sha256"]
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
    if "numbered_views" in raw:
        result["numbered_views"] = raw["numbered_views"]
    return result


def predict(
    inspector,
    candidate,
    weights,
    info,
    allowed,
    inventory,
    output,
    *,
    parent_candidate=None,
    first_specialist=None,
    field_candidate=None,
):
    catalog = model.catalogue(inspector)
    rows, sha = model.frozen_inventory(inventory, info["checkpoint_sha256"], catalog)
    model.require(
        (field_candidate is not None) == ("field_manifest_sha256" in info),
        "Supply the original field specialist for the numbered recovery checkpoint",
    )
    if "parent_manifest_sha256" in info:
        model.require(
            parent_candidate is not None and first_specialist is not None,
            "The recovery model requires its parent and first specialist",
        )
        model.file_bytes(
            parent_candidate / "candidate.json",
            1_000_000,
            info["parent_manifest_sha256"],
        )
        model.require(
            model.model_info(inspector, first_specialist)["checkpoint_sha256"]
            == info["first_checkpoint_sha256"],
            "First specialist differs from the qualified checkpoint",
        )
        if field_candidate is None:
            from .train_de_plain_recovery import load_candidate as load_recovery

            predict_face = load_recovery(candidate, parent_candidate)
        else:
            from .train_de_60_80_recovery import load_candidate as load_numbered
            model.file_bytes(
                field_candidate / "candidate.json",
                1_000_000,
                info["field_manifest_sha256"],
            )
            predict_face = load_numbered(candidate, parent_candidate, field_candidate)
    else:
        model.require(
            parent_candidate is None and first_specialist is None,
            "Unexpected recovery models for this checkpoint",
        )
        parent = field.load_candidate(candidate)

        def predict_face(face, base, head):
            return parent(face, base)

    incumbent = model.load_predictor(
        inspector, weights, first_specialist, catalog["output_labels"][model.C7]
    )
    proposals = []
    for row in rows:
        model.require(
            model.end_limit_source(row["source_label"]), "End-sign-only preview"
        )
        face = model.face_pixels(inventory.parent.resolve(), row)
        base, head = incumbent(face, True)
        proposals.append(proposal(row, predict_face(face, base, head), base, allowed))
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
    parser.add_argument("--parent-candidate", type=Path)
    parser.add_argument("--first-specialist", type=Path)
    parser.add_argument("--field-candidate", type=Path)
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
            parent_candidate=args.parent_candidate,
            first_specialist=args.first_specialist,
            field_candidate=args.field_candidate,
        )
    print(json.dumps(dict(model=info, review_only_classes=allowed), indent=2))
