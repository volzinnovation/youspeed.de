"""Reproduce the paired c7/end-limit diagnostic on the frozen R07 teacher packet."""

import argparse
from collections import Counter, defaultdict
import csv
import io
import json
from pathlib import Path
import tempfile

from . import predict_panoramax_reclassification as pilot

ABSTAIN = "unresolved"
SOURCE_SNAPSHOT = (
    Path(__file__).resolve().parents[2]
    / "shared/survey/reference-routes/baselines/r07/b003/inputs/panoramax-corpus-current.jsonl"
)


def native_label(code):
    if code == "DE:282":
        return "no:end"
    if code and code.startswith("DE:278-"):
        return "maxspeed:end"
    return code


def registered_face(binding, lead, source):
    box = binding["face"]["pixel_box"]
    dims = binding["asset_dimensions"]
    geometry = source["geometry"]
    shape = source["feature"]["shape"]
    identities = ("picture_id", "annotation_id", "source_id")
    pilot.require(
        all(binding[key] == lead[key] == source[key] for key in identities)
        and source["feature"]["id"] == binding["annotation_id"],
        "Source face identity mismatch",
    )
    pilot.require(
        binding["status"] == "verified"
        and binding["annotation_shape_verified"] is True
        and binding["variant"] == "hd"
        and binding["exif_orientation"] == 1
        and dims == binding["registered_dimensions"] == binding["current_registered_dimensions"]
        and dims == geometry["registered_dimensions"]
        and binding["scale_xy"] == [1, 1]
        and geometry["transform"] == "registered-raster-identity"
        and box == binding["original_box"] == geometry["original_box"],
        "Registration mismatch",
    )
    x, y, right, bottom = box
    pilot.require(
        all(type(v) is int for v in box) and 0 <= x < right <= dims[0] and 0 <= y < bottom <= dims[1],
        "Invalid native face box",
    )
    ring = shape["coordinates"][0]
    corners = {(x, y), (right, y), (right, bottom), (x, bottom)}
    pilot.require(
        shape["type"] == "Polygon"
        and len(shape["coordinates"]) == 1
        and len(ring) == 5
        and ring[0] == ring[-1]
        and {tuple(p) for p in ring} == corners
        and all(a[0] == b[0] or a[1] == b[1] for a, b in zip(ring, ring[1:])),
        "Registered polygon does not equal the native rectangular face",
    )
    pilot.require(
        lead["source_evidence"]["shape"] == shape and lead["source_evidence"]["registered_geometry"] == geometry,
        "Lead refers to another geometry",
    )
    width, height = right - x, bottom - y
    pilot.require(binding["face"]["dimensions"] == [width, height], "Face size differs from registered rectangle")
    return [0, 0, width, height]


def keyed(rows, key):
    rows = list(rows)
    indexed = {r[key]: r for r in rows}
    pilot.require(len(indexed) == len(rows) and rows, "Empty or duplicate " + key)
    return indexed


def load_packet(directory, source_path, teacher_path):
    parent = directory.parent
    manifest_bytes = (directory / "manifest.json").read_bytes()
    manifest = json.loads(manifest_bytes)
    parent_bytes = pilot.file_bytes(
        parent / "manifest.json", 1_000_000, manifest["parent_handoff_manifest_sha256"]
    )
    handoff = json.loads(parent_bytes)
    pilot.require(
        manifest["schema"] == "inspector-private-blind-field-review-v1"
        and manifest["source_snapshot_sha256"] == handoff["source"]["sha256"],
        "Wrong packet snapshot",
    )
    source_bytes = pilot.file_bytes(source_path, 200_000_000, manifest["source_snapshot_sha256"])
    source_lines = source_bytes.splitlines(keepends=True)
    metadata = {}
    for folder, filename, files in (
        (parent, "leads.jsonl", handoff["files"]),
        (directory, "bindings.jsonl", manifest["files"]),
    ):
        data = pilot.file_bytes(folder / filename, 2_000_000, files[filename]["sha256"])
        metadata[filename] = keyed(map(json.loads, data.splitlines()), "lead_id")
    leads, bindings = metadata["leads.jsonl"], metadata["bindings.jsonl"]
    teacher_bytes = teacher_path.read_bytes()
    references = keyed(csv.DictReader(io.StringIO(teacher_bytes.decode())), "face")
    pilot.require(
        set(leads) == set(bindings) and set(references) == set(keyed(bindings.values(), "id")),
        "Incomplete lead, binding or reference membership",
    )
    rows = []
    for binding in sorted(bindings.values(), key=lambda b: b["id"]):
        lead = leads[binding["lead_id"]]
        number = lead["source_row_number"]
        pilot.require(type(number) is int and 1 <= number <= len(source_lines), "Invalid frozen source row number")
        line = source_lines[number - 1]
        pilot.require(pilot.sha(line) == lead["source_row_sha256"], "Source-row digest mismatch")
        native_box = registered_face(binding, lead, json.loads(line))
        ref = references[binding["id"]]
        face = binding["face"]
        pilot.require(
            binding["annotation_id"] == ref["annotation_id"]
            and binding["stac_url"] == ref["public_stac_item"]
            and binding["asset_sha256"] == ref["hd_sha256"]
            and face["pixel_box"] == json.loads(ref["registered_xyxy"])
            and face["sha256"] == ref["crop_png_sha256"] == manifest["files"][face["file"]]["sha256"]
            and ref["human_approved"] == ref["training_eligible"] == "false",
            "Teacher reference does not bind to this provisional face",
        )
        rows.append((binding, lead, ref, native_box))
    receipt = {
        "source_snapshot_sha256": pilot.sha(source_bytes),
        "handoff_manifest_sha256": pilot.sha(parent_bytes),
        "binding_manifest_sha256": pilot.sha(manifest_bytes),
        "bindings_sha256": manifest["files"]["bindings.jsonl"]["sha256"],
        "leads_sha256": handoff["files"]["leads.jsonl"]["sha256"],
        "teacher_reference_sha256": pilot.sha(teacher_bytes),
    }
    return rows, receipt


def predict_row(directory, row, predict, catalogue, specialist_codes):
    binding, lead, ref, native_box = row
    face = binding["face"]
    source = lead["provider_label"]
    record = {
        "crop_id": lead["lead_id"],
        "source_label": source,
        "crop_sha256": face["sha256"],
        "source_fingerprint": lead["source_row_sha256"],
        "render_key": binding["asset_sha256"],
        "face_box_xyxy": native_box,
        "path": face["file"],
    }
    pixels = pilot.face_pixels(directory, record)
    pilot.require(
        list(pixels.size) == face["dimensions"] and list(pixels.size) == native_box[2:],
        "Decoded face differs from registered dimensions",
    )
    base, head = predict(pixels, True, force_specialist=True)
    pilot.require(head and head[0] in specialist_codes, "Missing end-limit head output")
    accepted_source = pilot.end_limit_source(source) and pilot.supported_source(
        source, {e["code"] for e in catalogue["entries"]}
    )
    routed = pilot.route_to_end_specialist(accepted_source, base)
    decision = (
        pilot.classify(record, base, head if routed else None, catalogue)
        if accepted_source
        else {"code": None, "reason": "source_not_admitted", "scope": "uncertain"}
    )
    ref_code = ref["teacher_proposed_code"] or None
    pilot.require(ref_code is None or ref_code in specialist_codes, "Teacher reference outside end-limit family")
    return {
        "face": binding["id"],
        "source_id": binding["source_id"],
        "lead_id": lead["lead_id"],
        "picture_id": binding["picture_id"],
        "annotation_id": binding["annotation_id"],
        "sequence_id": binding["source_collection"],
        "provider_label": source,
        "hd_sha256": binding["asset_sha256"],
        "face_png_sha256": face["sha256"],
        "registered_xyxy": face["pixel_box"],
        "source_row_sha256": lead["source_row_sha256"],
        "incumbent": {"label": base[0], "score": base[1], "margin": base[2]},
        "specialist_forced": {"code": head[0], "score": head[1], "margin": head[2]},
        "staged": {
            "source_admitted": accepted_source,
            "routed": routed,
            "code": decision["code"],
            "reason": decision["reason"],
            "scope": decision["scope"],
        },
        "teacher_reference": ref_code,
        "incumbent_exposure_in_packet": lead["incumbent_exposure"],
        "candidate_exposure_in_packet": lead["candidate_exposure"],
        "physical_group_in_packet": lead["physical_group"],
        "evaluation_partition_in_packet": lead["evaluation_partition"],
        "human_reviewed": False,
        "training_eligible": False,
    }


def bind_exposure(rows, audit):
    indexed = keyed(audit, "id")
    pilot.require(set(indexed) == {r["face"] for r in rows}, "Incomplete training exposure audit")
    for row in rows:
        audited = indexed[row["face"]]
        pilot.require(
            all(audited[k] == row[k] for k in ("picture_id", "annotation_id", "sequence_id")),
            "Training exposure audit identity mismatch",
        )
        matches = audited["known_matches"]
        pilot.require(
            isinstance(matches.get("s1_direct_train"), list) and isinstance(matches.get("c6_training"), list),
            "Missing training lineage evidence",
        )
        row["training_lineage_matches"] = matches
        row["training_lineage_status"] = "exposed" if any(matches.values()) else "unverified"


def compare(pairs):
    matrix = defaultdict(Counter)
    for truth, output in pairs:
        matrix[truth][output or ABSTAIN] += 1
    counts = [sum(row.values()) for row in matrix.values()]
    return {
        "scorable": sum(counts),
        "matched": sum(row[code] for code, row in matrix.items()),
        "abstained": sum(row[ABSTAIN] for row in matrix.values()),
        "confusion": dict(matrix),
    }


def summarize(rows, codes):
    scored = [r for r in rows if r["teacher_reference"] is not None]

    def score(predict, collapse=False):
        return compare(
            ((native_label(r["teacher_reference"]) if collapse else r["teacher_reference"]), predict(r))
            for r in scored
        )

    return {
        "observations": len(rows),
        "training_lineage": Counter(r.get("training_lineage_status", "unverified") for r in rows),
        "sequences": len({r["sequence_id"] for r in rows}),
        "unresolved_teacher": len(rows) - len(scored),
        "teacher_counts": Counter(r["teacher_reference"] for r in scored),
        "incumbent_raw_counts": Counter(r["incumbent"]["label"] for r in rows),
        "source_admitted": sum(r["staged"]["source_admitted"] for r in rows),
        "routed_to_specialist": sum(r["staged"]["routed"] for r in rows),
        "staged_exact_proposals": sum(r["staged"]["code"] is not None for r in rows),
        "staged_reasons": Counter(r["staged"]["reason"] for r in rows),
        "teacher_coverage_per_output": {c: sum(r["teacher_reference"] == c for r in scored) for c in codes},
        "incumbent_coarse": score(lambda r: r["incumbent"]["label"], collapse=True),
        "incumbent_printed": score(lambda r: "DE:282" if r["incumbent"]["label"] == "no:end" else None),
        "forced_printed": score(lambda r: r["specialist_forced"]["code"]),
        "forced_coarse": score(lambda r: native_label(r["specialist_forced"]["code"]), collapse=True),
        "staged_printed": score(lambda r: r["staged"]["code"]),
        "staged_coarse_with_incumbent_fallback": score(
            lambda r: native_label(r["staged"]["code"]) or r["incumbent"]["label"], collapse=True
        ),
        "strict_independent_holdout": {
            "qualified_rows": 0,
            "accuracy": None,
            "reason": "Teacher-only references; no frozen independently reviewed field partition.",
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("packet", "teacher-reference", "inspector", "weights", "specialist", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--exposure-audit", type=Path, required=True)
    parser.add_argument("--exposure-sha256", required=True, help="Frozen SHA-256 from the separate lineage audit")
    parser.add_argument("--source-snapshot", type=Path, default=SOURCE_SNAPSHOT)
    args = parser.parse_args()
    directory, inspector = args.packet.resolve(), args.inspector.resolve()
    rows, evidence = load_packet(directory, args.source_snapshot, args.teacher_reference)
    model = pilot.model_info(inspector, args.specialist)
    catalogue = pilot.catalogue(inspector)
    codes = json.loads(
        pilot.file_bytes(args.specialist / "classes.json", 100_000, model["specialist_classes_sha256"])
    )
    labels = catalogue["output_labels"][pilot.C7]
    predict = pilot.load_predictor(inspector, args.weights, args.specialist, labels)
    predictions = [predict_row(directory, row, predict, catalogue, codes) for row in rows]
    exposure = pilot.file_bytes(args.exposure_audit, 2_000_000, args.exposure_sha256)
    bind_exposure(predictions, json.loads(exposure))
    evidence["training_lineage_audit_sha256"] = pilot.sha(exposure)
    pilot.require(not args.output.exists(), "Use a new private output directory")
    args.output.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        stage = Path(tmp) / "results"
        stage.mkdir(mode=0o700)
        pilot.write_json(
            stage / "predictions.json",
            {
                "schema": "r07-end-limit-paired-predictions-v1",
                "models": model,
                "evidence": evidence,
                "rows": predictions,
            },
        )
        report = {
            "schema": "r07-end-limit-paired-evaluation-v1",
            "models": model,
            "evidence": evidence,
            "predictions_sha256": pilot.sha((stage / "predictions.json").read_bytes()),
            "incumbent_class_count": len(labels),
            "incumbent_has_no_end": "no:end" in labels,
            "gate": {"min_score": pilot.MIN_SCORE, "min_margin": pilot.MIN_MARGIN},
            "comparison": summarize(predictions, codes),
        }
        pilot.write_json(stage / "evaluation.json", report)
        stage.rename(args.output)
    print(
        json.dumps(
            {
                k: report["comparison"][k]
                for k in ("observations", "sequences", "unresolved_teacher", "staged_exact_proposals")
            }
        )
    )


if __name__ == "__main__":
    main()
