"""Inventory the pinned GTSIGN-220 archive and screen the native turn-training intake."""

import argparse
from collections import Counter, defaultdict
import csv
import hashlib
from io import BytesIO
import json
from pathlib import Path
import tempfile
from zipfile import ZipFile

from PIL import Image

from . import predict_panoramax_reclassification as model
from .evaluate_gtsrb_end_limits import archive_hash

ARCHIVE = "10b2ed017a2b8de2c972e710391d240a32b5fd2778dbad9a5bf7479026844803"
CROSSWALK = "3da0d9c2a6fd42ad4c2d80330b272a90ed5a381ec3dab03ec59bac5ae215cd1b"
SPLITS = {
    "train": "ab7e333d1109de06d4abb73c00d39fbafc48832cafd6c3f8283a0d4d547e24f9",
    "val": "bd8c428d297bdb0bf6a856e1eeff5783953f6b018f049a223f07034696dfcadc",
    "test": "896e833371f03411db1f37b5e1de6633967acc759a92071d0753cdeea0158b96",
}
TURN_READINGS = {"DE:209-10": "L", "DE:209": "R", "other_printed_face": "O"}
REVIEWABLE = {"needs_visual_class", "needs_site_and_face_review"}


def memberships(metadata):
    result = {}
    for split, digest in SPLITS.items():
        path = metadata / "splits" / (split + ".txt")
        model.require(archive_hash(path) == digest, "Publisher split list changed")
        with path.open(encoding="utf-8-sig") as file:
            for entry in csv.DictReader(file):
                member = entry["image_path"]
                model.require(member not in result, "Publisher repeats a split-list path")
                result[member] = split
    return result


def frame_groups(frames, duplicate_frames):
    """Join source photos transitively when any pair of their crops has identical bytes."""
    parents = {frame: frame for frame in frames}

    def root(frame):
        while frame != parents[frame]:
            parents[frame] = parents[parents[frame]]
            frame = parents[frame]
        return frame

    for ids in duplicate_frames.values():
        if len(ids) > 1:
            first = min(ids)
            for other in ids:
                a, b = sorted((root(first), root(other)))
                parents[b] = a
    return {frame: root(frame) for frame in frames}


def screen(archive, paths, classes, reserved):
    rows = []
    frames = defaultdict(set)
    duplicates = defaultdict(set)
    with ZipFile(archive) as source:
        entries = [name.removeprefix("GTSIGN-220/") for name in source.namelist()
                   if name.startswith("GTSIGN-220/") and name.lower().endswith(".jpg")]
        members = set(entries)
        model.require(len(members) == len(entries), "Duplicate ZIP member name")
        for name in sorted(set(paths) | members):
            folder, basename = name.split("/")
            image_id = basename.split("_", 1)[0]
            model.require(folder.isdigit() and image_id.isdigit() and int(folder) in classes,
                          f"Invalid GTSIGN member {name}")
            split = paths.get(name)
            frames[image_id].add(split)
            digest = None
            if name in members:
                digest = hashlib.sha256(source.read("GTSIGN-220/" + name)).hexdigest()
                duplicates[digest].add(image_id)
            mapping = classes[int(folder)]
            rows.append(dict(member=name, publisher_id=int(folder), picture_id=image_id,
                             publisher_split=split, publisher_sha256=digest, mapping_scope=mapping["scope"],
                             printed_codes=mapping["printed_codes"]))
    groups = frame_groups(frames, duplicates)
    protected = {groups[f] for f in reserved if f in groups}
    held = {groups[f] for f, splits in frames.items() if splits & {"val", "test", None}}
    held.update(groups[r["picture_id"]] for r in rows if r["publisher_sha256"] is None)
    for row in rows:
        group = groups[row["picture_id"]]
        scope = row["mapping_scope"]
        if row["publisher_split"] is None or row["publisher_sha256"] is None:
            action = "archive_split_mismatch"
        elif group in protected:
            action = "reserved_evaluation_frame"
        elif group in held:
            action = "reserved_publisher_group"
        elif scope in ("partial", "unresolved"):
            action = "needs_mapping"
        elif scope == "alternatives":
            action = "needs_visual_class"
        else:
            action = "needs_site_and_face_review"
        row.update(frame_group=group, disposition=action)
    return rows, frames


def reservations(paths):
    reserved = set()
    bindings = []
    for path in paths:
        if path.suffix == ".jsonl":
            cases = [json.loads(line) for line in path.read_bytes().splitlines()]
        else:
            doc = json.loads(path.read_bytes())
            cases = doc if isinstance(doc, list) else doc["cases"]
        frame_ids = set()
        for row in cases:
            value = row.get("image_id") or row.get("picture_id")
            model.require(bool(value), "Reserved case lacks its image identity")
            if str(value).isdigit():
                frame_ids.add(str(value))
        reserved.update(frame_ids)
        bindings.append(dict(file=path.name, sha256=archive_hash(path), rows=len(cases),
                             numeric_frame_ids=len(frame_ids)))
    return reserved, bindings


def verified_turn_members(inventory, ledger):
    """Check the receiving workflow's decisions against actual archive bytes and grouping."""
    by_member = {r["member"]: r for r in inventory}
    admitted = {}
    groups = set()
    for row in ledger:
        if row["source"] != "gtsign":
            continue
        member = row["publisher_path"].removeprefix("GTSIGN-220/")
        entry = by_member.get(member)
        model.require(entry is not None and entry["disposition"] in REVIEWABLE,
                      f"Reserved, missing or unmapped training member {member}")
        model.require(row["source_class"] == entry["publisher_id"]
                      and str(row["picture_id"]) == entry["picture_id"]
                      and row["native_source_sha256"] == entry["publisher_sha256"],
                      f"Training source identity differs from archive for {member}")
        code = row["code"]
        model.require(code in TURN_READINGS and row.get("visual_readings") == [TURN_READINGS[code]] * 2,
                      f"Independent visual decisions missing or inconsistent for {member}")
        model.require(code == "other_printed_face" or code in entry["printed_codes"],
                      f"Printed turn target outside mapped alternatives for {member}")
        model.require(row.get("training_eligible") is True and row.get("split") == "train"
                      and row.get("unreflected") is True and row.get("coordinates")
                      and row.get("sequence_id") and row.get("group_id"),
                      f"Native training eligibility or physical grouping missing for {member}")
        model.require(entry["frame_group"] not in groups, f"Repeated training frame or bytes for {member}")
        groups.add(entry["frame_group"])
        admitted[member] = code
    return admitted


def verify_native_turn_crops(archive, ledger, directory):
    """Match the exact unmirrored training pixels to the advertised native publisher JPEG."""
    with ZipFile(archive) as source:
        for row in ledger:
            if row["source"] != "gtsign":
                continue
            member = row["publisher_path"].removeprefix("GTSIGN-220/")
            with Image.open(BytesIO(source.read("GTSIGN-220/" + member))) as parent:
                left, top, right, bottom = row["bbox"]
                model.require(list(parent.size) == row["source_size"]
                              and 0 <= left < right <= parent.width and 0 <= top < bottom <= parent.height,
                              f"Invalid native geometry for {member}")
                expected = parent.convert("RGB").crop((left, top, right, bottom))
            crop = directory / row["path"]
            model.require(archive_hash(crop) == row["sha256"], f"Training crop changed for {member}")
            with Image.open(crop) as actual:
                model.require(actual.size == expected.size and list(actual.size) == row["native_size"]
                              and actual.convert("RGB").tobytes() == expected.tobytes()
                              and model.sha(expected.tobytes()) == row["sha256_rgb"],
                              f"Training pixels differ from the publisher region for {member}")


def require_training_receipt(path, intake, rows, *, reserved_partition_sha256):
    """Bind the final intake and its exact evaluation partition to the audited member list."""
    receipt = json.loads(model.file_bytes(path, 2_000_000))
    model.require(receipt["schema"] == "gtsign-training-inventory-v1"
                  and receipt["archive_sha256"] == ARCHIVE and receipt["crosswalk_sha256"] == CROSSWALK
                  and receipt["publisher_splits"] == SPLITS
                  and receipt.get("training_ledger_sha256") == archive_hash(intake)
                  and reserved_partition_sha256 in {b["sha256"] for b in receipt["reservations"]},
                  "GTSIGN inventory is not bound to this training/evaluation split")
    crops = path.parent / "crops.jsonl"
    model.require(archive_hash(crops) == receipt["crops_sha256"], "GTSIGN inventory rows changed")
    wanted = {r["publisher_path"].removeprefix("GTSIGN-220/") for r in rows if r["source"] == "gtsign"}
    with crops.open() as file:
        entries = [r for line in file if (r := json.loads(line))["member"] in wanted]
    admitted = verified_turn_members(entries, rows)
    model.require(len(admitted) == receipt["reviewed_training_rows"]
                  and model.sha(model.canon(admitted)) == receipt["reviewed_members_sha256"],
                  "Reviewed GTSIGN members differ from this intake")
    return archive_hash(path)


def run(args):
    model.require(archive_hash(args.archive) == ARCHIVE, "Publisher archive changed")
    mapping = json.loads(model.file_bytes(args.crosswalk, 500_000, CROSSWALK))
    model.require(archive_hash(args.metadata / "class_descriptions_and_stvo.csv") == mapping["publisher_table_sha256"],
                  "Publisher class table differs from the OpenSign Core projection")
    classes = {r["publisher_id"]: r for r in mapping["classes"]}
    model.require(set(classes) == set(range(220)), "Incomplete GTSIGN vocabulary")
    paths = memberships(args.metadata)
    reserved, bindings = reservations(args.reserve)
    rows, frames = screen(args.archive, paths, classes, reserved)
    counts = defaultdict(Counter)
    image_hashes = Counter()
    for row in rows:
        counts[row["publisher_id"]][row["disposition"]] += 1
        if row["publisher_sha256"]:
            image_hashes[row["publisher_sha256"]] += 1
    summary = dict(schema="gtsign-training-inventory-v1", source=mapping["source"],
                   revision=mapping["publisher_revision"], archive_sha256=ARCHIVE, crosswalk_sha256=CROSSWALK,
                   publisher_table_sha256=mapping["publisher_table_sha256"], ontology_sha256=mapping["ontology_sha256"],
                   publisher_splits=SPLITS, reservations=bindings, reserved_numeric_frames=len(reserved),
                   matched_reserved_frames=len(reserved & frames.keys()), split_entries=len(paths),
                   split_counts=Counter(paths.values()), archived_jpegs=sum(image_hashes.values()),
                   unique_jpeg_hashes=len(image_hashes), repeated_jpeg_hashes=sum(n > 1 for n in image_hashes.values()),
                   union_members=len(rows), source_frames=len(frames),
                   frames_across_publisher_splits=sum(len(splits - {None}) > 1 for splits in frames.values()),
                   scopes=Counter(r["scope"] for r in classes.values()),
                   crop_mapping_scopes=Counter(r["mapping_scope"] for r in rows),
                   dispositions=Counter(r["disposition"] for r in rows), publisher_class_dispositions=counts,
                   archive_only=[r["member"] for r in rows if r["publisher_split"] is None],
                   index_only=[r["member"] for r in rows if r["publisher_sha256"] is None])
    if args.train:
        ledger = [json.loads(line) for line in args.train.read_bytes().splitlines()]
        admitted = verified_turn_members(rows, ledger)
        verify_native_turn_crops(args.archive, ledger, args.train.parent)
        summary.update(reviewed_training_rows=len(admitted), reviewed_members_sha256=model.sha(model.canon(admitted)),
                       training_ledger_sha256=archive_hash(args.train))
    model.require(not args.output.exists(), "Use a fresh output directory")
    args.output.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        stage = Path(tmp) / "inventory"
        stage.mkdir(mode=0o700)
        with (stage / "crops.jsonl").open("xb") as file:
            for row in rows:
                file.write(model.canon(row) + b"\n")
        summary["crops_sha256"] = archive_hash(stage / "crops.jsonl")
        model.write_json(stage / "receipt.json", summary)
        stage.rename(args.output)
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("archive", "metadata", "crosswalk", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--reserve", type=Path, action="append", required=True,
                        help="A held evaluation manifest with image_id/picture_id rows (JSON cases/list or JSONL)")
    parser.add_argument("--train", type=Path, help="Final native mandatory-turn training intake (JSONL)")
    result = run(parser.parse_args())
    print(json.dumps({k: v for k, v in result.items() if k != "publisher_class_dispositions"}, indent=2))
