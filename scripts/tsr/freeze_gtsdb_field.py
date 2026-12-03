#!/usr/bin/env python3
"""Materialize publisher-verified field faces for an evaluation-only Bochum regional block."""

import argparse
from collections import Counter
import csv
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from PIL import Image

if __package__:
    from .evaluate_gtsrb_end_limits import CROSSWALK, DIGESTS, archive_hash
else:
    from evaluate_gtsrb_end_limits import CROSSWALK, DIGESTS, archive_hash


ARCHIVE_SHA256 = "45faf2894b9fc455d14ecaa7942e976992b55ca54ee7184a2fbaf2cfef9e4c7b"
GT_SHA256 = "43e91e93cf8c5d8e2391b6faf81b6e3c7800445f3a872beeff7cbde5f832cc3e"
ARCHIVE_URL = "https://sid.erda.dk/public/archives/ff17dc924eba88d5d01a807357d6614c/FullIJCNN2013.zip"
SOURCE_GROUP = "GTSDB-Bochum-2010"
MEMBERS = "FullIJCNN2013/"
FIELDS = (
    "id",
    "path",
    "sha256",
    "code",
    "physical_group",
    "route_group",
    "source",
    "scene",
    "scene_sha256",
    "publisher_member",
    "publisher_ppm_sha256",
    "roi_xyxy",
    "gtsdb_class_id",
    "cohort",
    "group_basis",
)


def materialize(archive, core, stage):
    if (
        archive_hash(archive) != ARCHIVE_SHA256
        or archive_hash(core / CROSSWALK) != DIGESTS[CROSSWALK]
    ):
        raise ValueError(
            "GTSDB archive or Core crosswalk does not match the frozen source"
        )
    with (core / CROSSWALK).open(newline="") as stream:
        codes = {
            int(r["gtsrb_class_id"]): r["vzkat_code"]
            for r in csv.DictReader(stream)
            if int(r["gtsrb_class_id"]) in (6, 32, 41, 42)
        }
    counts = Counter()
    sources = {}
    seen = set()
    rows = []
    (stage / "faces").mkdir()
    with ZipFile(archive) as images:
        truth = images.read(MEMBERS + "gt.txt")
        if sha256(truth).hexdigest() != GT_SHA256:
            raise ValueError("Ground truth differs from frozen full archive")
        readme = images.read(MEMBERS + "ReadMe.txt").decode("ascii")
        speeds = re.findall(r"^(\d+) = speed limit (\d+) \(prohibitory\)", readme, re.M)
        if len(speeds) != 8:
            raise ValueError("Unexpected publisher posted-speed vocabulary")
        codes.update({int(class_id): "DE:274-" + speed for class_id, speed in speeds})
        for row in csv.reader(truth.decode("ascii").splitlines(), delimiter=";"):
            name, *coords, class_id = row
            cls = int(class_id)
            if cls not in codes:
                continue
            if (name, tuple(coords)) in seen:
                raise ValueError("Duplicate ground truth rectangle")
            seen.add((name, tuple(coords)))
            # The separately supplied sign sections include both bounding pixels. Original columns/rows start at one.
            left, top, right, bottom = map(int, coords)
            box = (left - 1, top - 1, right, bottom)
            raw = images.read(MEMBERS + name)
            with Image.open(BytesIO(raw)) as image:
                if image.size != (1360, 800):
                    raise ValueError("Unexpected scene dimensions")
                face = image.crop(box).convert("RGB")
            member = f"{cls:02d}/{counts[cls]:05d}.ppm"
            counts[cls] += 1
            cutout = images.read(MEMBERS + member)
            with Image.open(BytesIO(cutout)) as ref:
                if (
                    ref.size != face.size
                    or ref.convert("RGB").tobytes() != face.tobytes()
                ):
                    raise ValueError(
                        f"{name} {box} differs from publisher crop {member}"
                    )
            ident = f"gtsdb-{name[:5]}-{cls:02d}-{left}-{top}"
            path = Path("faces") / (ident + ".png")
            face.save(stage / path)
            rows.append(
                dict(
                    id=ident,
                    path=str(path),
                    sha256=archive_hash(stage / path),
                    code=codes[cls],
                    physical_group=ident,
                    route_group=SOURCE_GROUP,
                    source="GTSDB",
                    scene=name,
                    scene_sha256=sha256(raw).hexdigest(),
                    publisher_member=member,
                    publisher_ppm_sha256=sha256(cutout).hexdigest(),
                    roi_xyxy=json.dumps(box, separators=(",", ":")),
                    gtsdb_class_id=cls,
                    cohort="publisher_source_overlap_diagnostic",
                    group_basis="physical face in full scene; publisher reports one duplicate instance dataset-wide",
                )
            )
            sources[name] = sha256(raw).hexdigest()
    with (stage / "manifest.csv").open("x", encoding="utf-8", newline="") as sink:
        writer = csv.DictWriter(sink, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    # The approach and exit gantry at frames 616 and 879 are the same location.
    # Co-located faces on opposite shoulders count as one station in site metrics.
    with (stage / "site_groups.csv").open("x", encoding="utf-8", newline="") as sink:
        writer = csv.DictWriter(
            sink, fieldnames=("id", "site_group", "scene", "group_basis")
        )
        writer.writeheader()
        for row in rows:
            scene = row["scene"][:5]
            station = "00616" if scene == "00879" else scene
            basis = (
                "same exit approach in two frames"
                if station == "00616"
                else "one station per camera scene"
            )
            writer.writerow(
                dict(
                    id=row["id"],
                    site_group="gtsdb-approach-" + station,
                    scene=row["scene"],
                    group_basis=basis,
                )
            )
    receipt = dict(
        schema="gtsdb-frozen-field-v1",
        source=ARCHIVE_URL,
        archive_sha256=ARCHIVE_SHA256,
        annotation_sha256=GT_SHA256,
        crosswalk_sha256=DIGESTS[CROSSWALK],
        manifest_sha256=archive_hash(stage / "manifest.csv"),
        site_groups_sha256=archive_hash(stage / "site_groups.csv"),
        rows=len(rows),
        scenes=len(sources),
        counts={codes[k]: v for k, v in sorted(counts.items())},
        region=SOURCE_GROUP,
        training_eligible=False,
        fresh_promotion_eligible=False,
        reason="The GTSDB publisher reports shared source drives with GTSRB, used for prior development. All GTSDB splits are reserved for testing against the StreetShots fit.",
        unit="One native ROI verified against the publisher crop. Published tours have no per-image route key. One physical sign repeats in the source dataset; ROI IDs alone do not prove deduplicated installations.",
    )
    (stage / "receipt.json").write_text(
        json.dumps(receipt, indent=2, sort_keys=True) + "\n"
    )
    return receipt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("archive", "core", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    args.output.parent.mkdir(exist_ok=True, parents=True)
    if args.output.exists():
        raise ValueError("Choose a new results directory")
    with TemporaryDirectory(dir=args.output.parent) as tmp:
        stage = Path(tmp) / "gtsdb"
        stage.mkdir(mode=0o700)
        receipt = materialize(args.archive, args.core, stage)
        stage.rename(args.output)
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    main()
