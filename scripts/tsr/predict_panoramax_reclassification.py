#!/usr/bin/env python3
"""Offline, pixel-bound Panoramax grade/end-limit predictions for a staging review."""

import argparse
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import sys
import tempfile
from uuid import NAMESPACE_URL, uuid5

from PIL import Image, ImageOps

C7 = "48e18d9ec39220b5b408502dd99b23b316da59ea00457a9a93a58350a6b4b89c"
CATALOGUE = "3aeefeb94a56ae04806e08902ddd596ce1370161af1b4739fba717c6fbb94aee"
SHA = re.compile(r"[0-9a-f]{64}")
FAMILY_LABELS = {"hazard:incline", "hazard:decline", "maxspeed:end"}
FAMILY_CODE = re.compile(r"DE:(?:108|110|278)(?:-[0-9]{1,3})?|DE:282")
LEGACY_NUMBER = re.compile(r"(DE:(?:108|110|278))\[([0-9]{1,3})\]")
MAX_ROWS = 100
MIN_SCORE, MIN_MARGIN = 0.70, 0.15


def require(test, message):
    if not test:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def canon(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()


def file_bytes(path, maximum, expected=None):
    require(path.is_file() and path.stat().st_size <= maximum, "Missing or oversized local file: " + path.name)
    data = path.read_bytes()
    if expected is not None:
        require(
            isinstance(expected, str) and SHA.fullmatch(expected) and sha(data) == expected,
            "Content SHA-256 mismatch: " + path.name,
        )
    return data


def write_json(path, value):
    data = (json.dumps(value, ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False) + "\n").encode()
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        try:
            f.write(data)
            f.flush()
            os.link(f.name, path)
        finally:
            os.unlink(f.name)


def catalogue(inspector):
    return json.loads(file_bytes(inspector / "shared/tsr/sign-mappings/vzkat-de.json", 8_000_000, CATALOGUE))


def model_info(inspector, specialist=None):
    catalog = catalogue(inspector)
    info = {
        "base_checkpoint_sha256": C7,
        "catalogue_sha256": CATALOGUE,
        "ontology_sha256": catalog["ontology_sha256"],
    }
    if specialist:
        data = file_bytes(specialist / "specialist.json", 1_000_000)
        meta = json.loads(data)
        require(
            meta.get("schema") == "inspector-vzkat-specialist-v1"
            and meta.get("base_checkpoint_sha256") == C7
            and meta.get("ontology_sha256") == info["ontology_sha256"]
            and meta.get("source_label") == "maxspeed:end"
            and all(
                isinstance(meta.get(k), str) and SHA.fullmatch(meta[k])
                for k in ("head_sha256", "class_index_sha256")
            )
            and meta.get("field_validated") is False
            and meta.get("training_only") is True,
            "Invalid staging specialist",
        )
        codes = json.loads(file_bytes(specialist / "classes.json", 100_000, meta["class_index_sha256"]))
        file_bytes(specialist / "head.pt", 30_000_000, meta["head_sha256"])
        printed = {entry["code"] for entry in catalog["entries"]}
        require(
            codes == meta.get("codes")
            and 2 <= len(codes) == len(set(codes))
            and all(code in printed and (code.startswith("DE:278-") or code == "DE:282") for code in codes),
            "Specialist classes are outside the printed end-limit family",
        )
        info.update(
            specialist_manifest_sha256=sha(data),
            specialist_head_sha256=meta["head_sha256"],
            specialist_classes_sha256=meta["class_index_sha256"],
            specialist_class_count=len(codes),
        )
    # For the two-stage pipeline this binds both trained components and their ordered outputs.
    info["checkpoint_sha256"] = sha(canon(info)) if specialist else C7
    return info


def face_pixels(root, row):
    rel = Path(row["path"])
    path = (root / rel).resolve()
    require(
        not rel.is_absolute() and path.is_relative_to(root), "Crop path must stay in the frozen local inventory"
    )
    data = file_bytes(path, 8_000_000, row["crop_sha256"])
    with Image.open(io.BytesIO(data)) as im:
        require(
            im.format == "PNG" and im.width * im.height <= 32_000_000 and im.getexif().get(274, 1) == 1,
            "Expected registered native PNG orientation and dimensions",
        )
        box = row["face_box_xyxy"]
        require(
            isinstance(box, list)
            and len(box) == 4
            and all(type(n) is int for n in box)
            and 0 <= box[0] < box[2] <= im.width
            and 0 <= box[1] < box[3] <= im.height,
            "Invalid registered sign face",
        )
        return im.convert("RGB").crop(tuple(box))


def rank(labels, probabilities):
    require(
        len(labels) == len(probabilities) >= 2 and all(math.isfinite(x) and 0 <= x <= 1 for x in probabilities),
        "Invalid classifier probability vector",
    )
    order = sorted(range(len(labels)), key=lambda i: -probabilities[i])
    return (
        labels[order[0]],
        float(probabilities[order[0]]),
        float(probabilities[order[0]] - probabilities[order[1]]),
    )


def route_to_end_specialist(end_source, base):
    label, score, margin = base
    return end_source and label == "maxspeed:end" and score >= MIN_SCORE and margin >= MIN_MARGIN


def load_predictor(inspector, weights, specialist, labels):
    # Reuse the production-fixture recipe and its pinned component verification.
    import numpy as np
    import torch

    sys.path.insert(0, str(inspector))
    from scripts.inspector.train_vzkat_classifier import load_backbone
    from scripts.inspector.train_vzkat_specialist import load_specialist

    torch.set_num_threads(1)
    model, _, size = load_backbone(C7, weights, labels)
    expert, codes = None, None
    if specialist:
        expert, codes, expert_size = load_specialist(specialist, weights)
        require(expert_size == size, "Mismatched family specialist preprocessing")

    def predict(face, end_source, *, force_specialist=False):
        rgb = face.resize((size, size), Image.Resampling.BILINEAR)
        tensor = torch.from_numpy(np.array(rgb)).permute(2, 0, 1).float().div_(255).unsqueeze(0)
        with torch.inference_mode():
            base = rank(labels, model(tensor).softmax(1)[0].tolist())
            family = None
            if expert and (force_specialist or route_to_end_specialist(end_source, base)):
                family = rank(codes, expert(tensor).softmax(1)[0].tolist())
        return base, family

    return predict


def supported_source(source, catalogue_codes):
    if source in FAMILY_LABELS:
        return True
    legacy = LEGACY_NUMBER.fullmatch(source)
    if legacy:
        source = f"{legacy[1]}-{legacy[2]}"
    return bool(FAMILY_CODE.fullmatch(source) and source in catalogue_codes)


def end_limit_source(source):
    return source == "maxspeed:end" or source.startswith(("DE:278", "DE:282"))


def classify(row, base, expert, catalog):
    source = row["source_label"]
    end = end_limit_source(source)
    label, score, margin = base
    result = {k: row[k] for k in ("crop_id", "crop_sha256", "source_fingerprint", "render_key")}
    result.update(
        model_label=label,
        score=score,
        scope="uncertain",
        code=None,
        reason="outside_source_family",
        base_label=label,
        base_score=score,
        base_margin=margin,
    )
    if score < MIN_SCORE or margin < MIN_MARGIN:
        result["reason"] = "low_base_confidence"
        return result
    expected = {"maxspeed:end"} if end else {"hazard:incline", "hazard:decline"}
    if label not in expected:
        return result
    if expert and end and label == "maxspeed:end":
        code, expert_score, expert_margin = expert
        require(
            (code == "DE:282" or code.startswith("DE:278-"))
            and any(e["code"] == code for e in catalog["entries"]),
            "Unknown specialist printed output",
        )
        result.update(
            specialist_code=code,
            specialist_score=expert_score,
            specialist_margin=expert_margin,
            score=min(score, expert_score),
        )
        if expert_score >= MIN_SCORE and expert_margin >= MIN_MARGIN:
            result.update(scope="exact", code=code, reason="explicit_specialist_printed_output")
        else:
            result["reason"] = "low_specialist_confidence"
        return result
    exact = [code for code, output in catalog["exact_matches"][C7].items() if output == label]
    if len(exact) == 1:
        result.update(scope="exact", code=exact[0], reason="checkpoint_exact_printed_output")
    else:
        result["candidate_codes"] = sorted(
            {
                code
                for alias in catalog["aliases"]
                if alias["source"] == "annotation" and alias["value"] == label
                for code in alias["codes"]
            }
        )
        result["reason"] = "family_output_without_exact_printed_code"
    return result


def frozen_inventory(path, checkpoint_sha256, catalog):
    raw = file_bytes(path, 2_000_000)
    inventory = json.loads(raw)
    require(
        inventory.get("schema") == "panoramax-reclassification-input-v1"
        and inventory.get("checkpoint_sha256") == checkpoint_sha256,
        "Checkpoint differs from frozen inventory",
    )
    rows = inventory.get("rows")
    require(isinstance(rows, list) and 1 <= len(rows) <= MAX_ROWS, "Expected 1–100 frozen crops")
    printed = {entry["code"] for entry in catalog["entries"]}
    ids, faces = [], set()
    for r in rows:
        require(
            isinstance(r, dict)
            and all(
                isinstance(r.get(k), str) and r[k].strip()
                for k in ("source_id", "picture_id", "annotation_id", "crop_id", "path", "source_label")
            )
            and all(SHA.fullmatch(str(r.get(k, ""))) for k in ("source_fingerprint", "render_key", "crop_sha256"))
            and supported_source(r["source_label"], printed),
            "Missing or invalid frozen crop binding",
        )
        ids.append(r["crop_id"])
        identity = (r["source_id"], r["picture_id"], r["annotation_id"])
        require(identity not in faces, "Duplicate source face")
        faces.add(identity)
    require(ids == sorted(set(ids)), "Frozen crop IDs must be unique and sorted")
    return rows, sha(raw)


def predict_file(path, output, info, catalog, predict):
    rows, input_sha = frozen_inventory(path, info["checkpoint_sha256"], catalog)
    decisions = []
    for r in rows:
        end = end_limit_source(r["source_label"])
        base, expert = predict(face_pixels(path.parent.resolve(), r), end)
        decisions.append(classify(r, base, expert, catalog))
    receipt = {
        "schema": "panoramax-reclassification-predictions-v1",
        "input_sha256": input_sha,
        "checkpoint_sha256": info["checkpoint_sha256"],
        "model": info,
        "policy": {
            "min_score": MIN_SCORE,
            "min_margin": MIN_MARGIN,
            "staging_only": True,
            "field_qualified": False,
        },
        "rows": decisions,
    }
    write_json(output, receipt)
    return receipt


def fixture(directory, inspector, info):
    directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    images = directory / "images"
    images.mkdir()
    entries = {r["code"]: r for r in catalogue(inspector)["entries"]}
    rows = []
    for code in ("DE:108-10", "DE:110-10", "DE:278-30", "DE:278-50", "DE:278-70", "DE:278-80", "DE:282"):
        item = entries[code]
        art = (inspector / "shared" / item["png"]).read_bytes()
        with Image.open(io.BytesIO(art)) as im:
            sign = ImageOps.contain(im.convert("RGBA"), (136, 136), Image.Resampling.LANCZOS)
        frame = Image.new("RGB", (176, 184), (220, 220, 220))
        x, y = (frame.width - sign.width) // 2, 12
        frame.paste(sign, (x, y), sign)

        def uid(purpose):
            return str(
                uuid5(NAMESPACE_URL, f"https://example.invalid/fixture/reclassification-v1/{code}/{purpose}")
            )

        path = images / (uid("crop") + ".png")
        frame.save(path, format="PNG")
        fp = sha(
            canon(
                {
                    "source": "catalogue-artwork-fixture",
                    "artwork_sha256": sha(art),
                    "box": [x, y, x + sign.width, y + sign.height],
                }
            )
        )
        rows.append(
            {
                "source_id": "catalogue-fixture",
                "picture_id": uid("picture"),
                "annotation_id": uid("annotation"),
                "crop_id": uid("crop"),
                "source_fingerprint": fp,
                "render_key": sha(canon(["fixture-png-v1", fp])),
                "crop_sha256": sha(path.read_bytes()),
                "path": str(path.relative_to(directory)),
                "source_label": "hazard:incline" if code.startswith(("DE:108", "DE:110")) else "maxspeed:end",
                "face_box_xyxy": [x, y, x + sign.width, y + sign.height],
                "fixture_reference_code": code,
            }
        )
    write_json(
        directory / "input.json",
        {
            "schema": "panoramax-reclassification-input-v1",
            "checkpoint_sha256": info["checkpoint_sha256"],
            "fixture_kind": "catalogue artwork; no field or human observations",
            "rows": sorted(rows, key=lambda r: r["crop_id"]),
        },
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--inspector",
        type=Path,
        required=True,
        help="Checked-out Inspector with the Core catalogue and verified model loaders",
    )
    parser.add_argument("--specialist", type=Path, help="Optional local synthetic-only maxspeed:end head")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("model-info")
    f = commands.add_parser("fixture")
    f.add_argument("directory", type=Path)
    p = commands.add_parser("predict")
    p.add_argument("--weights", type=Path, required=True)
    p.add_argument("inventory", type=Path)
    p.add_argument("output", type=Path)
    args = parser.parse_args()
    inspector = args.inspector.resolve()
    info = model_info(inspector, args.specialist)
    if args.command == "model-info":
        print(json.dumps(info, sort_keys=True))
        return
    if args.command == "fixture":
        fixture(args.directory, inspector, info)
        return
    catalog = catalogue(inspector)
    predict = load_predictor(inspector, args.weights, args.specialist, catalog["output_labels"][C7])
    result = predict_file(args.inventory, args.output, info, catalog, predict)
    print(
        json.dumps(
            {
                "input_sha256": result["input_sha256"],
                "checkpoint_sha256": info["checkpoint_sha256"],
                "exact": sum(r["scope"] == "exact" for r in result["rows"]),
                "rows": len(result["rows"]),
            }
        )
    )


if __name__ == "__main__":
    main()
