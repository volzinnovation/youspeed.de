import hashlib
import json
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import jsonschema


ROOT = Path(__file__).resolve().parents[2]
SIGN_ROOT = ROOT / "shared/tsr/sign-pictograms"


def load(name):
    return json.loads((SIGN_ROOT / name).read_text())


def assert_german_inventory(entry):
    lock = load("../sign-assets.lock.json")["files"]

    def checked(path):
        file = SIGN_ROOT / path
        assert file.is_file() and not file.is_symlink(), path
        data = file.read_bytes()
        key = file.resolve().relative_to(SIGN_ROOT.parent).as_posix()
        assert hashlib.sha256(data).hexdigest() == lock[key], path
        return data

    def mirrored(path):
        assert path.startswith("national/DE/")
        data = checked(path)
        assert checked(path.removeprefix("national/DE/")) == data, path
        return data

    # The mobile selection and its legacy copies cover only the reviewed mobile set.
    checked("national-set-index-v1.json")
    assert entry["catalog_path"] == "../prolix-de-class-catalog-v1.json"
    assert entry["asset_manifest"] == "national/DE/manifest.json"
    assert entry["selection"] == "national/DE/selection.json"
    assert entry["originals_path"] == "national/DE/originals"
    assert entry["png_path"] == "national/DE/png"
    mobile = json.loads(mirrored(entry["asset_manifest"]))["artworks"]
    selection = json.loads(mirrored(entry["selection"]))["files"]
    codes = {row["sign_code"] for row in mobile}
    assert len(codes) == len(mobile) == entry["display_eligible_assets"]
    assert codes == {"DE:" + key for key in selection}
    for row in mobile:
        revision = str(row["commons_page_revision"])
        page = urlsplit(row["source_page_permanent_url"])
        assert page.hostname == "commons.wikimedia.org"
        assert (parse_qs(page.query).get("oldid") == [revision]
                or page.path == f"/wiki/Special:PermanentLink/{revision}")

    # The two further official pairs belong to the catalogue and Survey.
    mapping = json.loads(checked("../sign-mappings/DE.json"))
    survey = json.loads(checked("survey-class-artwork.json"))
    (decline,) = mapping["source"]["additional_artwork"]
    (pedestrian,) = survey["additional_artwork"]
    assert decline["sign_code"] == "DE:108-12"
    assert pedestrian["sign_code"] == "DE:133-10"
    assert parse_qs(urlsplit(decline["source_page_permanent_url"]).query)["oldid"] == ["1134623542"]
    assert parse_qs(urlsplit(pedestrian["source_url"]).query)["oldid"] == ["1123045647"]
    assert urlsplit(decline["png_source_url"]).hostname == "thumb.wikimedia.org"
    assert decline["png_source_sha256"] == "34e3e1139ae37357d9cdb9b3664341e5cc0f73a60bbc583b88586b1fd17a5975"
    for row in (decline, pedestrian):
        assert row["png_path"] == f"national/DE/png/de-{row['sign_code'][3:]}.png"
        assert row["artist"] and row["license"].startswith("Public domain")
        national = mapping["national_signs"][row["sign_code"]]
        assert national["svg_path"] == "tsr/sign-pictograms/" + row["original_path"]
        assert national["image_path"] == "tsr/sign-pictograms/" + row["png_path"]

    # The unknown-weight Mapillary example has an editable source, not a mobile original.
    sketch = json.loads(checked("national/DE/sources/de-262.json"))
    assert sketch["kind"] == "inspector_schematic" and sketch["sign_code"] == "DE:262"
    assert sketch["png_path"] == "national/DE/png/de-262.png"
    assert sketch["source_revision"] == "a45847f296ea3df879390b21abe13aea0e10f35c"
    assert sketch["mapillary_label"] == "regulatory--weight-limit--g1"
    example = mapping["mapillary"][sketch["mapillary_label"]]
    assert example["sign_code"] == sketch["sign_code"] and example["pictogram_kind"] == "example"
    assert example["image_path"] == "tsr/sign-pictograms/" + sketch["png_path"]
    official = mapping["national_signs"]["DE:262"]
    assert official["image_path"] == "tsr/sign-pictograms/national/DE/vzkat/de-262.png"
    assert official["svg_path"] == "tsr/sign-pictograms/national/DE/vzkat/svg/de-262.svg"
    vzkat = json.loads(checked("national/DE/vzkat/manifest.json"))
    face = next(row for row in vzkat["artworks"] if row["sign_code"] == "DE:262")
    assert face["provider"] == "BASt" and face["archive_member"] == "262.jpg"
    for kind, field in (("png", "image_path"), ("svg", "svg_path")):
        path = face[kind + "_path"]
        assert official[field] == "tsr/sign-pictograms/" + path
        assert hashlib.sha256(checked(path)).hexdigest() == face[kind + "_sha256"]
        assert face[kind + "_sha256"] != sketch["png_sha256" if kind == "png" else "original_sha256"]
    assert codes.isdisjoint({decline["sign_code"], pedestrian["sign_code"], sketch["sign_code"]})

    # Compare exact paths, pairing and hashes in both trees, including the sources/ exception.
    inventory = {("originals", "svg"): set(), ("sources", "svg"): set(), ("png", "png"): set()}
    for row in [*mobile, decline, pedestrian, sketch]:
        stem = Path(row["png_path"]).stem
        assert stem.startswith("de-")
        original_dir = "sources" if row is sketch else "originals"
        for kind, directory, ext in (("original", original_dir, "svg"), ("png", "png", "png")):
            path = row[kind + "_path"]
            assert path == f"national/DE/{directory}/{stem}.{ext}"
            assert hashlib.sha256(mirrored(path)).hexdigest() == row[kind + "_sha256"], path
            names = inventory[directory, ext]
            assert stem not in names, stem
            names.add(stem)
    for (directory, ext), names in inventory.items():
        for root in (SIGN_ROOT, SIGN_ROOT / "national/DE"):
            assert {p.stem for p in (root / directory).glob(f"de-*.{ext}")} == names

    catalog = json.loads(checked(entry["catalog_path"]))
    eligible = {row["image_path"] for row in catalog["signs"] if row["display_eligible"]}
    assert eligible <= {"tsr/sign-pictograms/" + row["png_path"] for row in mobile}
    weight = next(row for row in catalog["signs"] if row["class_id"] == "maxweight")
    assert weight["image_path"] is None and weight["display_eligible"] is False


def test_national_sign_set_index_is_explicit_and_schema_valid():
    index = load("national-set-index-v1.json")
    schema = load("national-set-schema-v1.json")
    jsonschema.Draft202012Validator.check_schema(schema)
    jsonschema.Draft202012Validator(schema).validate(index)

    by_country = {entry["country"]: entry for entry in index["sets"]}
    assert len(by_country) == len(index["sets"])
    assert set(by_country) == {"DE", "FR", "NL", "BE", "CH"}
    assert by_country["DE"]["status"] == "active"
    assert by_country["CH"]["status"] == "not_ready"
    assert by_country["CH"]["runtime_status"] == "not_ready"
    assert by_country["CH"]["display_eligible_assets"] == 0
    assert_german_inventory(by_country["DE"])

    for country in ("FR", "NL", "BE"):
        entry = by_country[country]
        assert entry["status"] == "artwork_ready"
        assert entry["runtime_status"] == "not_ready"
        manifest = load(ROOT / "shared/tsr/sign-pictograms" / entry["asset_manifest"])
        assert manifest["country"] == country
        assert manifest["status"] == "core_reviewed_artwork"
        assert manifest["runtime_status"] == "not_ready"
        assert manifest["artwork_approval"]["decision"] == "approved_commons_renditions"
        assert manifest["artwork_approval"]["commercial_use_policy"] == (
            "exclude_only_if_commercial_use_is_not_permitted"
        )
        assert manifest["license_review"]["commercial_use_approved"] is True
        assert len(manifest["artworks"]) == entry["display_eligible_assets"]
        assert len(load(ROOT / "shared/tsr/sign-pictograms" / entry["selection"])["entries"]) == len(manifest["artworks"])
        for artwork in manifest["artworks"]:
            # The manifest paths are rooted at shared/tsr/sign-pictograms.
            original = ROOT / "shared/tsr/sign-pictograms" / artwork["original_path"]
            png = ROOT / "shared/tsr/sign-pictograms" / artwork["png_path"]
            assert original.is_file()
            assert png.is_file()
            assert hashlib.sha256(original.read_bytes()).hexdigest() == artwork["original_sha256"]
            assert hashlib.sha256(png.read_bytes()).hexdigest() == artwork["png_sha256"]
            assert artwork["mapping_status"].startswith("reviewed")
            assert artwork["attribution_required"] in (True, False)
            assert artwork["commercial_use_permitted"] is True
            assert artwork["license_source_url"].startswith(
                "https://commons.wikimedia.org/"
            )
            provenance = artwork["license_provenance"]
            assert provenance["repository"] == "Wikimedia Commons"
            assert provenance["declared_license"] == artwork["license"]
            assert provenance["commons_sha1"] == artwork["original_commons_sha1"]
        assert entry["catalog_path"] is None

    be_selection = load(ROOT / "shared/tsr/sign-pictograms/national/BE/selection.json")
    be_by_code = {entry["sign_code"]: entry for entry in be_selection["entries"]}
    assert be_by_code["B1"]["semantic_id"] == "give_way"
    assert be_by_code["B5"]["semantic_id"] == "stop"
    assert be_by_code["B7"]["semantic_id"] == "stop_ahead"
    assert be_by_code["B7"]["mapping_status"] == "reviewed_legacy_transition"


def test_foreign_country_code_mapping_and_runtime_readiness_are_explicit():
    mapping = load(ROOT / "shared/tsr/sign-pictograms/sources/panoramax-country-code-mapping-v1.json")
    assert mapping["source"]["revision"] == "7a811057049f6de207f909c0f1be2905fa9baf01"
    assert mapping["mapping_policy"]["country_code_map"] == "complete_for_all_rows_with_a_country_column"
    assert mapping["country_code_counts"] == {"FR": 144, "NL": 159, "BE": 135, "CH": 139}
    assert len(mapping["entries"]) == 225

    readiness = load(ROOT / "shared/tsr/foreign-runtime-readiness-v1.json")
    readiness_schema = load(ROOT / "shared/tsr/foreign-runtime-readiness-v1.schema.json")
    jsonschema.Draft202012Validator.check_schema(readiness_schema)
    jsonschema.Draft202012Validator(readiness_schema).validate(readiness)
    assert readiness["source_manifest_sha256"] == hashlib.sha256(
        (ROOT / "shared/tsr/training-sources-v1.json").read_bytes()
    ).hexdigest()
    assert readiness["shared_pipeline"]["pipeline"] == "proposal_classification"
    assert readiness["shared_pipeline"]["temporal_contract"]["validated_passage_required"] is True
    by_country = {item["country"]: item for item in readiness["countries"]}
    assert set(by_country) == {"FR", "NL", "BE"}
    for country, minimum_assets in {"FR": 114, "NL": 111, "BE": 115}.items():
        item = by_country[country]
        assert item["artwork"]["display_assets"] == minimum_assets
        for export_key in ("classifier_coreml", "classifier_litert"):
            export = item["exports"][export_key]
            assert export["status"] == "passed"
            evidence = ROOT / export["evidence_path"]
            assert evidence.is_file()
            assert hashlib.sha256(evidence.read_bytes()).hexdigest() == export["evidence_sha256"]
        parity = item["parity"]
        assert parity["status"] == "passed"
        parity_evidence = ROOT / parity["evidence_path"]
        assert parity_evidence.is_file()
        assert hashlib.sha256(parity_evidence.read_bytes()).hexdigest() == parity["evidence_sha256"]
        calibration = item["calibration"]
        assert calibration["status"] == "accepted_operational_benchmark"
        report = ROOT / calibration["evidence_path"]
        assert report.is_file()
        assert hashlib.sha256(report.read_bytes()).hexdigest() == calibration["evidence_sha256"]
        assert calibration["runtime_output"] == "raw_score"
        assert calibration["holdout_policy"] == (
            "published_panoramax_validation_is_operational_benchmark_not_independent_holdout"
        )
        runtime_manifest = item["runtime_manifest"]
        assert runtime_manifest["status"] == "evaluation"
        manifest = ROOT / runtime_manifest["path"]
        assert manifest.is_file()
        assert hashlib.sha256(manifest.read_bytes()).hexdigest() == runtime_manifest["manifest_sha256"]
