"""Guard the shared display catalog against model-index and platform drift."""

import hashlib
import json
from pathlib import Path

import jsonschema


ROOT = Path(__file__).resolve().parents[2]
SHARED = ROOT / "shared"
TSR = SHARED / "tsr"
ANDROID_PACK = ROOT / "android/app/src/main/assets/tsr/DE.panoramax-bootstrap.tsrmodelpack"
IPHONE_PACK = ROOT / "iphone/SpeedConsumerApp/TSRModelPacks/DE.panoramax-bootstrap.tsrmodelpack"


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def test_mobile_semantic_mappings_match_and_only_use_real_model_outputs():
    android = read_json(ANDROID_PACK / "manifest.json")
    iphone = read_json(IPHONE_PACK / "manifest.json")
    schema = read_json(TSR / "model-pack.schema.json")
    for manifest in (android, iphone):
        jsonschema.Draft202012Validator(schema).validate(manifest)

    assert android["class_mapping"] == iphone["class_mapping"]
    assert android["classifier"]["source_checkpoint"] == iphone["classifier"]["source_checkpoint"]
    assert android["detector"]["source_checkpoint"] == iphone["detector"]["source_checkpoint"]
    assert android["detector"]["component_id"] == iphone["detector"]["component_id"] == "streetshots-d4"
    classifier = iphone["classifier"]["artifacts"][0]["path"]
    labels = read_json(IPHONE_PACK / classifier / "metadata.json")[0]["classLabels"]
    assert labels == read_json(ANDROID_PACK / "provenance/s1-classes.json")
    assert len(labels) == 117
    mappings = {entry["class_id"]: entry["semantic"] for entry in android["class_mapping"]}
    assert [entry["class_id"] for entry in android["class_mapping"]] == labels
    assert mappings["city:start"] == {"kind": "city_entry"}
    assert mappings["city:end"] == {"kind": "city_exit"}
    for label in ("maxspeed:end", "motorway:end", "trunk:end"):
        assert mappings[label] == {"kind": "restriction_end"}
    assert "no:end" not in mappings
    # Overtaking ends must never become actionable speed-limit changes.
    for label in ("no_overtaking:end", "no_overtaking:end:hgv", "DE:280", "DE:281"):
        assert mappings.get(label, {"kind": "unknown"}) == {"kind": "unknown"}
    # Model classes retain their trained IDs rather than inventing sign-code aliases.
    assert "DE:310" not in mappings
    assert "city_entry" not in mappings


def test_shared_catalog_covers_s1_classes_and_retains_inventory_artwork():
    catalog = read_json(TSR / "prolix-de-class-catalog-v1.json")
    labels = read_json(IPHONE_PACK / "provenance/s1-classes.json")
    assert catalog["schema_version"] == 1
    assert catalog["country"] == "DE"
    assert set(labels) <= set(catalog["class_labels"])
    baseline = read_json(TSR / "baselines/de134-expanded-reference-2026-11-09/catalog.json")
    assert len(catalog["class_labels"]) == 142
    assert catalog["class_labels"][:134] == baseline["class_labels"]
    assert catalog["class_labels"][134:] == [
        "city:start", "city:end", "bus:stop", "supplementary:plate", "maxspeed:90",
        "DE:156-10", "DE:325.1", "DE:325.2",
    ]
    signs = {entry["class_id"]: entry for entry in catalog["signs"]}
    assert len(signs) == len(catalog["signs"])
    assert set(catalog["class_labels"]) <= set(signs)
    assert signs["pedestrian_crossing"]["sign_code"] == "DE:350"
    assert signs["pedestrian_crossing"]["image_path"] == "tsr/sign-pictograms/national/DE/png/de-350.png"
    assert signs["pedestrian_crossing"]["display_eligible"] is True
    assert signs["hazard:school"]["image_path"] == "tsr/sign-pictograms/national/DE/png/de-136-10.png"
    assert signs["hazard:bicycle"]["image_path"] == "tsr/sign-pictograms/national/DE/png/de-138-10.png"
    assert signs["hazard:wild_animals"]["image_path"] == "tsr/sign-pictograms/national/DE/png/de-142-10.png"
    assert signs["hazard:wind"]["image_path"] == "tsr/sign-pictograms/national/DE/png/de-117-10.png"
    assert all(sign["image_path"] for sign in catalog["signs"] if sign["display_eligible"])
    for label in ("DE:310", "DE:311", "no_overtaking:end:hgv"):
        assert label not in catalog["class_labels"]


def test_display_artworks_are_local_and_all_labels_are_translated():
    catalog = read_json(TSR / "prolix-de-class-catalog-v1.json")
    for sign in catalog["signs"]:
        assert set(sign["label"]) == {"de", "en", "fr", "nl"}, sign["class_id"]
        assert all(label.strip() for label in sign["label"].values())
        if sign["display_eligible"]:
            assert sign["sign_code"]
            assert sign["image_path"]
        if sign["image_path"]:
            image_path = SHARED / sign["image_path"]
            assert image_path.resolve().is_relative_to((TSR / "sign-pictograms").resolve())
            assert image_path.suffix == ".png"
            assert image_path.is_file(), sign["image_path"]
            assert image_path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n")


def test_numeric_speed_end_inventory_artwork_is_independent_of_camera_vocabulary():
    catalog = read_json(TSR / "prolix-de-class-catalog-v1.json")
    signs = {entry["class_id"]: entry for entry in catalog["signs"]}
    directory = TSR / "sign-pictograms"
    artworks = {entry["sign_code"]: entry for entry in read_json(directory / "national/DE/manifest.json")["artworks"]}
    for speed in (5, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130):
        code = f"DE:278-{speed}"
        sign = signs[code]
        assert sign["sign_code"] == code
        assert sign["display_eligible"] is True
        assert sign["image_path"] == "tsr/sign-pictograms/" + artworks[code]["png_path"]
        assert (directory / artworks[code]["original_path"]).is_file()
        assert code not in catalog["class_labels"]

    fallback = signs["DE:278"]
    assert fallback["sign_code"] == "DE:278"
    assert fallback["display_eligible"] is True
    assert fallback["image_path"] == signs["no:end"]["image_path"]
    assert "DE:278" not in catalog["class_labels"]

    # A family-only camera result cannot establish which printed number ended.
    assert signs["maxspeed:end"]["image_path"] is None
    assert signs["maxspeed:end"]["display_eligible"] is False


def test_pictogram_bytes_match_recorded_commons_provenance():
    directory = TSR / "sign-pictograms"
    manifest = read_json(directory / "national/DE/manifest.json")
    catalog = read_json(TSR / "prolix-de-class-catalog-v1.json")
    recorded_pngs = set()
    for artwork in manifest["artworks"]:
        assert artwork["license"] == "Public domain"
        assert artwork["license_basis"]
        assert artwork["source_page_url"].startswith("https://commons.wikimedia.org/")
        assert artwork["commons_page_revision"]
        for kind in ("original", "png"):
            path = directory / artwork[f"{kind}_path"]
            assert path.resolve().is_relative_to(directory.resolve())
            content = path.read_bytes()
            assert hashlib.sha256(content).hexdigest() == artwork[f"{kind}_sha256"]
            assert len(content) == artwork[f"{kind}_bytes"]
        assert max(artwork["png_width"], artwork["png_height"]) <= 256
        recorded_pngs.add(f"tsr/sign-pictograms/{artwork['png_path']}")
    used_pngs = {sign["image_path"] for sign in catalog["signs"] if sign["image_path"]}
    assert used_pngs <= recorded_pngs
