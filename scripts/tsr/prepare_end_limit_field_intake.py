#!/usr/bin/env python3
"""Seal field training and reserved diagnostic crops for the German end-sign experiment."""

import argparse
from collections import Counter
import csv
from hashlib import sha256
import json
from math import asin, cos, isfinite, radians, sin, sqrt
from pathlib import Path
import tempfile

from PIL import Image

if __package__:
    from . import annotation_training_intake as native
else:
    import annotation_training_intake as native


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def distance(a, b):
    lon1, lat1, lon2, lat2 = map(radians, (*a, *b))
    return 12742017.6 * asin(
        sqrt(
            sin((lat1 - lat2) / 2) ** 2
            + cos(lat1) * cos(lat2) * sin((lon1 - lon2) / 2) ** 2
        )
    )


def catalogue_locations(selection):
    # GTSDB used a car in the Bochum region. Two Commons records identify towns only.
    locations = [
        ("GTSDB/Bochum", (7.216, 51.481), 100_000),
        ("Commons/Meppen", (7.29, 52.69), 25_000),
        ("Commons/Bernau", (13.55, 52.68), 25_000),
    ]
    for page_id, (_, page) in selection.items():
        coordinates = page.get("coordinates", [])
        if coordinates:
            point = [coordinates[0]["lon"], coordinates[0]["lat"]]
        else:
            exif = (page["imageinfo"][0]).get("extmetadata", {})
            if "GPSLatitude" not in exif or "GPSLongitude" not in exif:
                continue
            point = [float(exif[k]["value"]) for k in ("GPSLongitude", "GPSLatitude")]
        locations.append(("Commons/" + page_id, point, 250))
    return locations


def site_components(rows):
    # Camera distance is a conservative grouping proxy; it is not a surveyed sign position.
    components = native._Components(len(rows))
    for i, row in enumerate(rows):
        for j, prev in enumerate(rows[:i]):
            if (
                row["picture_id"] == prev["picture_id"]
                or row["sha256_rgb"] == prev["sha256_rgb"]
                or distance(row["coordinates"], prev["coordinates"]) <= 250
            ):
                components.union(i, j)
    members = {}
    for i, row in enumerate(rows):
        members.setdefault(components.find(i), []).append(row)
    for group in members.values():
        members_key = "\n".join(sorted(r["id"] for r in group))
        group_id = "site250-" + sha256(members_key.encode()).hexdigest()[:20]
        for row in group:
            row["group_id"] = group_id


def write_json(path, value):
    path.write_text(
        json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    )


def write_rows(path, rows):
    path.write_text(
        "".join(json.dumps(r, ensure_ascii=False, sort_keys=True) + "\n" for r in rows)
    )


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify_native_intake(rows, directory):
    records = []
    objects = directory / "objects"
    objects.mkdir()
    with (directory / "reviews.csv").open("w", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(["sample_id", "label", "reviewer"])
        for row in rows:
            require(
                row["human_reviewed"],
                "Only actual human decisions enter the #9 reviewed intake",
            )
            (objects / (row["sha256"] + ".png")).write_bytes(
                Path(row["path"]).read_bytes()
            )
            records.append(
                dict(
                    crop_id=row["id"],
                    picture_id=row["picture_id"],
                    annotation_id=row["annotation_id"],
                    sequence_id=row["sequence_id"],
                    physical_group_id=row["group_id"],
                    crop_sha256=row["sha256"],
                    verified_code=row["code"],
                    rights=row["rights"],
                    source_url=row["rights"]["source_url"],
                    training_eligible=True,
                )
            )
            writer.writerow(["panoramax-" + row["id"], row["code"], row["reviewer"]])
    native.build_from_records(
        records,
        [],
        panoramax_images=objects,
        classes=sorted({r["code"] for r in rows}),
        output=directory / "native-intake",
        reviewed_csv=directory / "reviews.csv",
    )
    with (directory / "native-intake/train.csv").open() as stream:
        accepted = {
            (r["sample_id"], r["crop_sha256"], r["label"])
            for r in csv.DictReader(stream)
        }
    expected = {("panoramax-" + r["id"], r["sha256"], r["code"]) for r in rows}
    require(
        accepted == expected,
        "Native training intake did not admit exactly the approved human crops",
    )


def prepare(sources, ledger, submission, authorization, commons, output):
    grant = json.loads(authorization.read_bytes())
    review = json.loads(ledger.read_bytes())
    require(
        grant["purpose"] == "internal_classifier_training"
        and grant["public_redistribution"] is False
        and grant["training_authorized"] is True
        and grant["ledger_sha256"] == digest(ledger)
        and grant["submission_sha256"]
        == review["submission_sha256"]
        == digest(submission)
        and grant["packet_sha256"] == review["packet_sha256"],
        "Grant does not bind this exact human return",
    )
    require(
        review["training_eligible"] is False,
        "Expect immutable original review, before the separate training grant",
    )
    by_id = {r["id"]: r for r in review["rows"]}
    rows = json.loads(sources.read_bytes())
    require(len({r["id"] for r in rows}) == len(rows), "Duplicate field ID")
    for row in rows:
        path = Path(row["path"])
        require(
            row["coordinates"]
            and len(row["coordinates"]) == 2
            and all(
                isinstance(value, (int, float)) and isfinite(value)
                for value in row["coordinates"]
            )
            and abs(row["coordinates"][0]) <= 180
            and abs(row["coordinates"][1]) <= 90
            and row["sequence_id"]
            and row["picture_id"],
            "Missing route/pixel context",
        )
        if row["human_reviewed"]:
            reference = by_id.pop(row["id"])
            expected = "reserve" if reference["family"] == "site" else "train"
            require(
                row["expected_partition"] == expected
                and row["reviewer"] == review["reviewer"]
                and row["origin"] == "raphael_human_field_review",
                "Human reviewer or protected December partition differs from the verified return",
            )
            require(
                (
                    reference["reviewed_code"],
                    reference["picture_id"],
                    reference["annotation_id"],
                    reference["sequence_id"],
                    reference["face_sha256"],
                )
                == (
                    row["code"],
                    row["picture_id"],
                    row["annotation_id"],
                    row["sequence_id"],
                    row["sha256"],
                ),
                "Human decision bound to different pixels",
            )
        else:
            require(
                row["origin"]
                in (
                    "registered_panoramax_plus_native_visual_teacher",
                    "published_train_plus_native_visual_teacher",
                )
                and row["reviewer"]
                and row["expected_partition"] == "train",
                "Supplemental controls and labels require a named direct reading",
            )
        require(native._rights(row)["valid"], "Missing source licence or author")
        require(digest(path) == row["sha256"], "Changed native crop " + row["id"])
        with Image.open(path) as im:
            require(im.format == "PNG", "Expected a native PNG")
            row["sha256_rgb"] = sha256(im.convert("RGB").tobytes()).hexdigest()
        row["rights"].update(purpose=grant["purpose"], public_redistribution=False)
    require(not by_id, "Missing human field rows")
    site_components(rows)
    reserved = [r for r in rows if r["expected_partition"] == "reserve"]
    require(reserved, "A reserved set is required")
    protected_routes = {r["sequence_id"] for r in reserved}
    protected_groups = {r["group_id"] for r in reserved}
    regions = catalogue_locations(json.loads(commons.read_bytes()))
    training, exclusions = [], []
    for r in rows:
        if r["expected_partition"] == "reserve":
            r.update(split="test_diagnostic", training_eligible=False)
            continue
        reasons = [
            name
            for name, point, metres in regions
            if distance(point, r["coordinates"]) <= metres
        ]
        if r["group_id"] in protected_groups or r["sequence_id"] in protected_routes:
            reasons.append("reserved StreetShots site or sequence")
        if reasons:
            exclusions.append(dict(id=r["id"], code=r["code"], reasons=reasons))
        else:
            r.update(split="train", training_eligible=True)
            training.append(r)
    train_sha = {r["sha256_rgb"] for r in training}
    require(
        len(train_sha) == len(training)
        and not train_sha & {r["sha256_rgb"] for r in reserved},
        "Duplicate native crop, resolve explicitly before fitting",
    )
    require(training, "No training observations survived the holdout checks")
    require(not output.exists(), "Use a new private intake directory")
    output.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "intake"
        stage.mkdir(mode=0o700)
        verify_native_intake([r for r in training if r["human_reviewed"]], stage)
        write_rows(stage / "train.jsonl", training)
        write_rows(stage / "reserved.jsonl", reserved)
        write_json(stage / "excluded.json", exclusions)
        (stage / "authorization.json").write_bytes(authorization.read_bytes())
        class_rows = {}
        for row in training:
            class_rows.setdefault(row["code"], []).append(row)
        counts = {
            code: dict(
                faces=len(group),
                sites=len({r["group_id"] for r in group}),
                sequences=len({r["sequence_id"] for r in group}),
            )
            for code, group in class_rows.items()
        }
        manifest = dict(
            schema="streetshots-end20-field-intake-v1",
            source_sha256=digest(sources),
            ledger_sha256=digest(ledger),
            authorization_sha256=digest(authorization),
            commons_selection_sha256=digest(commons),
            train_sha256=digest(stage / "train.jsonl"),
            reserved_sha256=digest(stage / "reserved.jsonl"),
            excluded_sha256=digest(stage / "excluded.json"),
            training=len(training),
            reserved=len(reserved),
            excluded=len(exclusions),
            groups_by_class=counts,
            training_origin=dict(Counter(r["origin"] for r in training)),
            minimum_reserved_distance_m=min(
                distance(a["coordinates"], b["coordinates"])
                for a in training
                for b in reserved
            ),
            grouping="Transitive camera positions within 250 m and equal photos or decoded pixels are one candidate site. Reserve every route containing a December case. External exclusion distances are in catalogue_locations().",
        )
        write_json(stage / "manifest.json", manifest)
        stage.rename(output)
    return manifest


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in (
        "sources",
        "ledger",
        "submission",
        "authorization",
        "commons",
        "output",
    ):
        parser.add_argument("--" + name, required=True, type=Path)
    print(json.dumps(prepare(**vars(parser.parse_args())), indent=2))
