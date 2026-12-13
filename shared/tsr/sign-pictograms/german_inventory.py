"""Reconcile the German de-* originals, Inspector sources and PNGs by provenance."""

from hashlib import sha256
import json
from pathlib import Path
import re
from urllib.parse import parse_qs, urlsplit


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def check_reference(record, national):
    code = record["sign_code"]
    page = urlsplit(record.get("source_page_permanent_url") or record["source_url"])
    original = urlsplit(record.get("original_url") or record["source_url_original"])
    if (page.hostname != "commons.wikimedia.org"
            or not parse_qs(page.query).get("oldid", [""])[0].isdigit()
            or original.hostname != "upload.wikimedia.org"
            or not record["artist"] or not record["license"].startswith("Public domain")):
        raise ValueError(f"{code}: incomplete Commons provenance")
    if "png_source_url" in record:
        if (urlsplit(record["png_source_url"]).hostname != "thumb.wikimedia.org"
                or not re.fullmatch("[0-9a-f]{64}", record["png_source_sha256"])):
            raise ValueError(f"{code}: incomplete thumbnail provenance")
    if (national.get("pictogram_kind") == "example" or not national["pdf_page"]
            or national.get("svg_path") != "tsr/sign-pictograms/" + record["original_path"]
            or national["image_path"] != "tsr/sign-pictograms/" + record["png_path"]):
        raise ValueError(f"{code}: national catalogue and reference artwork differ")


def check_schematic(record, mapping):
    code = record["sign_code"]
    label = record["mapillary_label"]
    example = mapping["mapillary"][label]
    official = mapping["national_signs"][code]
    if (record["kind"] != "inspector_schematic" or code != "DE:262"
            or record["original_path"] != "national/DE/sources/de-262.svg"
            or record["png_path"] != "national/DE/png/de-262.png"
            or not re.fullmatch("[0-9a-f]{40}", record["source_revision"])
            or label != "regulatory--weight-limit--g1"
            or example["sign_code"] != code or example["pictogram_kind"] != "example"
            or example["image_path"] != "tsr/sign-pictograms/" + record["png_path"]
            or official["image_path"] != "tsr/sign-pictograms/national/DE/vzkat/de-262.png"
            or official.get("svg_path") != "tsr/sign-pictograms/national/DE/vzkat/svg/de-262.svg"):
        raise ValueError(f"{code}: Inspector example and official VzKat artwork must stay separate")


def reconcile(root, mapping):
    """Return generated fields for the DE index only after an exact set and byte check."""
    de = root / "national/DE"
    mobile = read(de / "manifest.json")["artworks"]
    selection = read(de / "selection.json")["files"]
    codes = {row["sign_code"] for row in mobile}
    if not codes or len(codes) != len(mobile) or codes != {"DE:" + key for key in selection}:
        raise ValueError("DE mobile selection and manifest identities differ")
    eligible = {row["image_path"] for row in read(root.parent / "prolix-de-class-catalog-v1.json")["signs"]
                if row["display_eligible"]}
    if not eligible <= {"tsr/sign-pictograms/" + row["png_path"] for row in mobile}:
        raise ValueError("German mobile catalogue uses artwork outside its reviewed selection")

    references = (mapping["source"]["additional_artwork"]
                  + read(root / "survey-class-artwork.json")["additional_artwork"])
    for row in references:
        check_reference(row, mapping["national_signs"][row["sign_code"]])
    schematic = read(de / "sources/de-262.json")
    check_schematic(schematic, mapping)

    # Work from the recorded filenames. Some codes are aliases or contain decimal commas.
    pairs = [*mobile, *references, schematic]
    if len({row["sign_code"] for row in pairs}) != len(pairs):
        raise ValueError("Duplicate German artwork identity across scopes")
    paths = set()
    for row in pairs:
        stem = Path(row["png_path"]).stem
        folder = "sources" if row is schematic else "originals"
        for kind, name in (("original", f"{folder}/{stem}.svg"), ("png", f"png/{stem}.png")):
            relative = row[kind + "_path"]
            if not stem.startswith("de-") or relative != f"national/DE/{name}" or name in paths:
                raise ValueError(f"Invalid or duplicate German artwork path: {relative}")
            path = de / name
            if (path.is_symlink() or not path.is_file()
                    or sha256(path.read_bytes()).hexdigest() != row[kind + "_sha256"]):
                raise ValueError(f"Missing German artwork or hash mismatch: {relative}")
            paths.add(name)

    actual = {file.relative_to(de).as_posix()
              for pattern in ("originals/de-*.svg", "sources/de-*.svg", "png/de-*.png")
              for file in de.glob(pattern)}
    if actual != paths:
        raise ValueError(f"German artwork inventory differs: {sorted(actual ^ paths)}")

    return {
        "display_eligible_assets": len(mobile),
        "notes": (f"The mobile manifest and selection cover {len(mobile)} pairs. "
                  f"The DE mapping and Survey additional_artwork records supply {len(references)} "
                  f"more catalogue pairs. The {len(pairs)} de-* PNGs correspond to "
                  f"{len(pairs) - 1} official SVGs in originals/ and one Inspector schematic "
                  "documented in national/DE/sources/de-262.json. Only mobile pairs count here."),
    }


def reconcile_index(root, mapping, *, write=False):
    fields = reconcile(root, mapping)
    path = root / "national-set-index-v1.json"
    index = read(path)
    entries = [item for item in index["sets"] if item["country"] == "DE"]
    if len(entries) != 1:
        raise ValueError("Expected exactly one DE national sign set")
    entry = entries[0]
    for key, name in (("originals_path", "originals"), ("png_path", "png"),
                      ("asset_manifest", "manifest.json"), ("selection", "selection.json")):
        if entry[key] != f"national/DE/{name}":
            raise ValueError(f"Incorrect DE index path for {key}")
    if any(entry[key] != value for key, value in fields.items()):
        if not write:
            raise ValueError(f"{path}: regenerate the German artwork counts and scope")
        entry.update(fields)
        path.write_text(json.dumps(index, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return fields
