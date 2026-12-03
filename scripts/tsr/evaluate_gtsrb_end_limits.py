#!/usr/bin/env python3
"""Compare the locked German sign models on the published GTSRB final-test crops."""

import argparse
from collections import Counter, defaultdict
import csv
from hashlib import sha256
from io import BytesIO, TextIOWrapper
import json
from pathlib import Path
import tempfile
from zipfile import ZipFile

from PIL import Image, ImageDraw

if __package__:
    from . import predict_panoramax_reclassification as model
else:
    import predict_panoramax_reclassification as model

ARCHIVE = "https://sid.erda.dk/public/archives/daaeac0d7ce1152aea9b61d9f1e19370/"
CROSSWALK = "sign-mappings/sources/gtsrb-final-field-classes.csv"
DIGESTS = {
    "GTSRB_Final_Test_GT.zip": "f94e5a7614d75845c74c04ddb26b8796b9e483f43541dd95dd5b726504e16d6d",
    "GTSRB_Final_Test_Images.zip": "48ba6fab7e877eb64eaf8de99035b0aaecfbc279bee23e35deca4ac1d0a837fa",
    CROSSWALK: "72dc8c2b4f48d9893271392b93b3088d7691ebddc72868035ec6515d51fff898",
}


def archive_hash(path):
    digest = sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def publisher_roi(data, r):
    name = r["Filename"]
    with Image.open(BytesIO(data)) as frame:
        w, h = frame.size
        model.require(
            (w, h) == (int(r["Width"]), int(r["Height"])),
            f"Invalid dimensions: {name}",
        )
        # The published ROI coordinates describe the first and last sign pixels.
        x1, y1, x2, y2 = (
            int(r["Roi." + axis]) for axis in ("X1", "Y1", "X2", "Y2")
        )
        model.require(
            0 <= x1 <= x2 < w and 0 <= y1 <= y2 < h, f"Invalid sign ROI: {name}"
        )
        box = (x1, y1, x2 + 1, y2 + 1)
        face = frame.convert("RGB").crop(box)
    return box, face


def review_examples(rows, archives, stage):
    """Show every false all-restrictions end or false admission from a control class,
    plus the highest-confidence reversal for each of the two mandatory turns."""
    examples = []
    for row in rows:
        code = row["candidate_code"]
        truth = row["printed_code"]
        if code and (
            (code == "DE:282" and truth != code) or not model.end_limit_source(truth)
        ):
            examples.append((row, code))
    for truth, wrong in [
        ("DE:209", "arrow_turn_left"),
        ("DE:209-10", "arrow_turn_right"),
    ]:
        reversals = [
            r
            for r in rows
            if r["printed_code"] == truth and r["incumbent_label"] == wrong
        ]
        if reversals:
            examples.append((max(reversals, key=lambda r: r["incumbent_score"]), wrong))
    if not examples:
        return
    sheet = Image.new("RGB", (540, 56 + 108 * len(examples)), "white")
    draw = ImageDraw.Draw(sheet)
    draw.text(
        (10, 8), "GTSRB final test | publisher-labelled field failures", fill="black"
    )
    draw.text(
        (10, 27),
        "Original context / registered face        Publisher vs model",
        fill="black",
    )
    with ZipFile(archives / "GTSRB_Final_Test_Images.zip") as photos:
        for i, (row, selected) in enumerate(examples):
            y = 52 + i * 108
            with Image.open(
                BytesIO(photos.read("GTSRB/Final_Test/Images/" + row["file"]))
            ) as img:
                for x, tile in [(10, img), (125, img.crop(tuple(row["roi_xyxy"])))]:
                    scale = min(97 / tile.width, 97 / tile.height)
                    zoom = tile.resize(
                        (
                            max(1, round(tile.width * scale)),
                            max(1, round(tile.height * scale)),
                        ),
                        Image.Resampling.NEAREST,
                    )
                    sheet.paste(zoom, (x, y))
            draw.multiline_text(
                (245, y + 10),
                f"{row['file']}\nPublisher  {row['printed_code']}\nModel      {selected}",
                fill="black",
                spacing=5,
            )
    sheet.save(stage / "review-examples.png")


def evaluate(archives, core, inspector, weights, specialist, output):
    for name, expected in DIGESTS.items():
        path = (core if name == CROSSWALK else archives) / name
        model.require(archive_hash(path) == expected, f"Checksum mismatch for {name}")
    with (core / CROSSWALK).open() as f:
        crosswalk = {r["gtsrb_class_id"]: r["vzkat_code"] for r in csv.DictReader(f)}
    catalogue = model.catalogue(inspector)
    printed = {e["code"] for e in catalogue["entries"]}
    model.require(
        set(crosswalk.values()) <= printed,
        "Benchmark class outside the pinned catalogue",
    )
    incumbent = catalogue["exact_matches"][model.C7]
    identity = model.model_info(inspector, specialist)
    predict = model.load_predictor(
        inspector, weights, specialist, catalogue["output_labels"][model.C7]
    )
    rows = []
    accepted = defaultdict(Counter)
    forced = defaultdict(Counter)
    base = defaultdict(Counter)
    with (
        ZipFile(archives / "GTSRB_Final_Test_GT.zip") as gt,
        ZipFile(archives / "GTSRB_Final_Test_Images.zip") as photos,
    ):
        with gt.open("GT-final_test.csv") as table:
            ground_truth = list(
                csv.DictReader(TextIOWrapper(table, encoding="ascii"), delimiter=";")
            )
        model.require(
            len({r["Filename"] for r in ground_truth}) == len(ground_truth) == 12630,
            "Invalid final test split",
        )
        for r in ground_truth:
            truth = crosswalk.get(r["ClassId"])
            if truth is None:
                continue
            name = r["Filename"]
            data = photos.read("GTSRB/Final_Test/Images/" + name)
            box, face = publisher_roi(data, r)
            target = truth.startswith("DE:278-") or truth == "DE:282"
            # Every record, even a stop sign, is offered to the same family gate.
            # Force-running the head for known target examples is a separate diagnostic.
            raw, head = predict(face, True, force_specialist=target)
            source_hash = sha256(data).hexdigest()
            binding = dict(
                crop_id=name,
                crop_sha256=sha256(face.tobytes()).hexdigest(),
                source_fingerprint=source_hash,
                render_key=str(box),
                source_label="maxspeed:end",
            )
            gated = model.classify(
                binding,
                raw,
                head if model.route_to_end_specialist(True, raw) else None,
                catalogue,
            )
            code = gated["code"]
            accepted[truth][code or "abstain"] += 1
            base[truth][raw[0]] += 1
            if target:
                forced[truth][head[0]] += 1
            rows.append(
                dict(
                    file=name,
                    gtsrb_class_id=int(r["ClassId"]),
                    printed_code=truth,
                    roi_xyxy=box,
                    ppm_sha256=source_hash,
                    rgb_face_sha256=binding["crop_sha256"],
                    incumbent_label=raw[0],
                    incumbent_score=raw[1],
                    incumbent_margin=raw[2],
                    expected_incumbent_label=incumbent.get(truth),
                    forced_head_code=head[0] if target else None,
                    candidate_code=code,
                    candidate_reason=gated["reason"],
                )
            )
    codes = json.loads((specialist / "classes.json").read_bytes())
    coverage = {}
    for c in codes:
        choices = accepted.get(c, Counter())
        n = sum(choices.values())
        coverage[c] = dict(
            images=n,
            correct=choices[c],
            wrong=n - choices[c] - choices["abstain"],
            abstained=choices["abstain"],
            forced_correct=forced.get(c, Counter())[c],
        )
    summary = dict(
        schema="gtsrb-end-limit-field-check-v1",
        publisher="Stallkamp et al., IJCNN 2011",
        download=ARCHIVE + "published-archive.html",
        inputs=DIGESTS,
        model=identity,
        unit="publisher-labelled final-test ROI, one row per image",
        rows=len(rows),
        route_group_count=None,
        training_exposure="requires separate audit",
        promotion="hold",
        gate_scenario="Each crop is offered as a historic maxspeed:end candidate, including all controls.",
        confusion_by_printed_code=dict(accepted),
        forced_head_confusion=dict(forced),
        incumbent_outputs=dict(base),
        printed_target_coverage=coverage,
        retained_exact={
            t: dict(
                total=sum(b.values()),
                correct=b[incumbent[t]],
                expected_label=incumbent[t],
            )
            for t, b in base.items()
            if t in incumbent
        },
    )
    output.parent.mkdir(parents=True, exist_ok=True)
    model.require(not output.exists(), "Choose a new results directory")
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "result"
        stage.mkdir(mode=0o700)
        model.write_json(stage / "predictions.json", rows)
        summary["predictions_sha256"] = archive_hash(stage / "predictions.json")
        model.write_json(stage / "evaluation.json", summary)
        review_examples(rows, archives, stage)
        stage.rename(output)
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("archives", "core", "inspector", "weights", "specialist", "output"):
        parser.add_argument("--" + name, required=True, type=Path)
    args = parser.parse_args()
    report = evaluate(**{k: p.resolve() for k, p in vars(args).items()})
    print(json.dumps({"evaluated": report["rows"], "promotion": report["promotion"]}))
