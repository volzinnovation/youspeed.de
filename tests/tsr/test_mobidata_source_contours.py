import hashlib
import json
from pathlib import Path
import sys

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/tsr"))
import generate_mobidata_contours as generator


def driving_pngs():
    tsr = ROOT / "shared/tsr"
    catalog = json.loads((tsr / "prolix-de-class-catalog-v1.json").read_text())
    mapping = json.loads((tsr / "sign-mappings/DE.json").read_text())
    # Both clients admit a reference row for driving only if the catalog knows
    # its identity and the national code still matches the legacy code.
    classes = {row["class_id"] for row in catalog["signs"]}
    projected = {row["image_path"] for row in mapping["signs"]
                 if row["reference_eligible"] and row["class_id"] in classes
                 and row["sign_code"] == row["legacy_sign_code"]}
    assert projected == {row["image_path"] for row in catalog["signs"] if row["display_eligible"]}
    return {Path(path).relative_to("tsr/sign-pictograms/national/DE").as_posix() for path in projected}


def test_every_display_eligible_german_sign_has_a_pinned_presentation_contour():
    root = ROOT / "shared/tsr/sign-pictograms/national/DE"
    artworks = json.loads((root / "manifest.json").read_text())["artworks"]
    displayed = driving_pngs()
    outside_catalog = {row["sign_code"] for row in artworks
                       if Path(row["png_path"]).relative_to("national/DE").as_posix() not in displayed}
    assert outside_catalog == {
        "DE:101-10", "DE:101-11", "DE:101-12", "DE:101-13", "DE:110-12", "DE:365-65", "DE:365-67",
    }
    audit = json.loads((ROOT / "docs/MOBIDATA_BW_PICTOGRAM_AUDIT_V1_5.json").read_text())
    assert outside_catalog.isdisjoint(row["normalized_code"] for row in audit["entries"])
    metadata = json.loads((root / "contours/manifest.json").read_text())
    assert metadata["display_scale"] == 1.125
    assert {entry["source_path"] for entry in metadata["artworks"]} == displayed
    for entry in metadata["artworks"]:
        source = root / entry["source_path"]
        contour = root / entry["contour_path"]
        assert contour == root / "contours" / source.name
        assert hashlib.sha256(source.read_bytes()).hexdigest() == entry["source_sha256"]
        assert hashlib.sha256(contour.read_bytes()).hexdigest() == entry["contour_sha256"]
        pixels = np.asarray(Image.open(contour).convert("RGBA"))
        assert pixels.shape == (288, 288, 4)
        assert np.any(np.all(pixels == (255, 255, 255, 255), axis=2))
        assert np.any(np.all(pixels == (0, 0, 0, 255), axis=2))
        assert all(pixels[y, x, 3] == 0 for y, x in [(0, 0), (0, 287), (287, 0), (287, 287)])
        art = Image.open(source).convert("RGBA").getchannel("A")
        scale = metadata["reference_size"] / max(art.size)
        art = art.resize(tuple(round(size * scale) for size in art.size), Image.Resampling.LANCZOS)
        alpha = np.asarray(art)
        y, x = (288 - art.height) // 2, (288 - art.width) // 2
        # The extra cue cannot overwrite or recolor a single opaque artwork pixel.
        assert np.all(pixels[y:y+art.height, x:x+art.width, 3][alpha >= 128] == 0)


def test_contours_reproduce_from_the_pinned_artwork_without_changes():
    assert generator.generate(check=True) == len(driving_pngs())
