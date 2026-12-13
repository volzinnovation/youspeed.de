"""Read-only country inventory, pilot budget and issue drafts. Python 3.9+."""
import argparse
import csv
import json
from math import ceil, isfinite
from pathlib import Path
import re
from urllib.parse import urlsplit

REF = Path(__file__).resolve().parents[1] / "references"
WORK = {"law": "youspeed.de", "map": "youspeed.de", "app": "youspeed.de",
        "signs": "streetshots-inspector", "model": "streetshots-inspector",
        "field": "streetshots-inspector"}


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def profile(name):
    if name.upper() == "UK":
        name = "GB"
    path = REF / "countries" / (name.upper() + ".json") if re.fullmatch("[a-zA-Z]{2}", name) else Path(name)
    p = read(path)
    for k in ("country", "jurisdictions", "law", "signs", "roads", "vision", "app"):
        if not isinstance(p[k], str) or not p[k].strip():
            raise ValueError(f"Missing content for {k}")
    if not isinstance(p.get("field_note", ""), str):
        raise ValueError("Check field_note")
    for k, n in (("iso2", 2), ("iso3", 3), ("currency", 3)):
        if not re.fullmatch("[A-Z]{%d}" % n, p[k]):
            raise ValueError(f"Check {k} in {path}")
    if p["side"] not in ("left", "right") or p["unit"] not in ("mph", "km/h"):
        raise ValueError("Check traffic side and unit")
    for k in ("reserve", "transfer"):
        if type(p[k]) is not int or p[k] < 0:
            raise ValueError(f"{k} must be a non-negative day count")
    if not isinstance(p["routes"], list) or not p["routes"] or not all(
            isinstance(route, str) and route.strip() for route in p["routes"]):
        raise ValueError("Supply a list of productive route days")
    for k in ("law_sources", "sign_sources"):
        if not isinstance(p[k], dict) or not p[k] or not all(
                label.strip() and url.startswith("https://") and urlsplit(url).hostname
                for label, url in p[k].items()):
            raise ValueError(f"Check official links in {k}")
    return p


def inventory(root, p):
    cc, iso = p["iso2"], p["iso3"]
    tsr = root / "shared/tsr"
    rules = root / f"shared/Rules/{iso}-rules.json"
    files = ("iphone/SpeedConsumerApp/BundleTargets.top10.json",
             "android/app/src/main/assets/BundleTargets.top10.json")
    targets = [read(root / file) for file in files]
    # Check both directions before looking up another country's rules by filename.
    known = {(v["iso2"], v["country_code"]) for t in targets for v in t["countries"]}
    for seed in (REF / "countries").glob("*.json"):
        row = read(seed)
        known.add((row["iso2"], row["iso3"]))
    source = (root / "scripts/map/generate_v3_country_bundles.py").read_text(encoding="utf-8")
    known.update(re.findall(r'^\s*"([A-Z]{2})":\s*"([A-Z]{3})"', source, re.M))
    for a, b in known:
        if (a == cc) != (b == iso):
            raise ValueError(f"{cc}/{iso} conflicts with {a}/{b}")
    matches = [[v for v in table["countries"] if (v["iso2"], v["country_code"]) == (cc, iso)]
               for table in targets]
    registry = read(tsr / "country-pack-registry-v1.json")
    core = root.parent / "opensign-core/sign-mappings"
    report = root / "mapdata/reports/europe_maxspeed_with_germany.ranking.csv"
    share = None
    if report.is_file():
        with report.open(encoding="utf-8-sig", newline="") as f:
            share = next((row["maxspeed_share_pct"] for row in csv.DictReader(f) if row["iso2"] == cc), None)
    return {
        "iso_pair": "known locally" if (cc, iso) in known else "unverified, confirm ISO pair",
        "rules_present": rules.is_file(),
        "rules_checked_at": read(rules).get("source_checked_at") if rules.is_file() else None,
        "shared_cases": (root / f"shared/penalty-rules-tests/{iso}-cases.json").is_file(),
        "core_csv": (core / f"{cc}.csv").is_file() if core.is_dir() else None,
        "sign_snapshot": (tsr / f"sign-mappings/{cc}.json").is_file(),
        "art_manifest": (tsr / f"sign-pictograms/national/{cc}/manifest.json").is_file(),
        "target_counts": dict(zip(("iphone", "android"), map(len, matches))),
        "target_rows_equal": matches[0] == matches[1] if any(matches) else None,
        "pack_entries": [{"id": v["pack_id"], "rollout": v["rollout"], "manifest": bool(v.get("manifest"))}
                         for v in registry["packs"] if cc in v["countries"]],
        "historical_maxspeed_way_pct": share,
    }


def budget(p, gates, rates):
    minima = {"drives": "minimumIndependentDrives", "hours": "minimumDurationHours",
              "km": "minimumDistanceKm", "encounters": "minimumReviewedEncounters"}
    if any(not isfinite(v) or v < 0 for v in rates.values()):
        raise ValueError("Daily rates must be finite and non-negative")
    # No rate means an unbounded collection time, never an automatic pass.
    days = {k: ceil(gates[key] / rates[k]) if rates[k] else None for k, key in minima.items()}
    active = len(p["routes"])
    return {"route_days": active, "reserve_days": p["reserve"], "pilot_days": active + p["reserve"],
            "transfer_days": p["transfer"], "in_country_days": active + p["reserve"] + p["transfer"],
            "daily_assumptions": rates,
            "benchmark_days_by_measure": days,
            "benchmark_day_floor_before_scenarios": None if None in days.values() else max(days.values()),
            "minimum_per_scenario": gates["minimumEncountersPerScenario"],
            "unresolved_gates": [k for k, v in gates.items() if v is None]}


def drafts(p, estimate):
    def links(key):
        return "\n".join(f"- [{label}]({url})" for label, url in p[key].items())
    rates = estimate["daily_assumptions"]
    floor = estimate["benchmark_day_floor_before_scenarios"]
    forecast = (f"At {rates['drives']} independent drives, {rates['hours']:g} h, "
                f"{rates['km']:g} km and {rates['encounters']} reviewed encounters per productive day, "
                "applying this benchmark per country gives ")
    forecast += ("no finite estimate at the current yield." if floor is None else
                 f"a floor of {floor} productive days before scenario gaps.")
    context = {**p, "law_links": links("law_sources"), "sign_links": links("sign_sources"),
               "field_note": p.get("field_note", ""), "forecast": forecast,
               "route_list": "\n".join(f"{i}. {item}" for i, item in enumerate(p["routes"], 1)),
               "days": estimate["pilot_days"], "total": estimate["in_country_days"]}
    for step, repo in WORK.items():
        template = (REF / f"issues/{step}.md").read_text(encoding="utf-8")
        title, body = template.format_map(context).split("\n", 1)
        yield step, {"repo": repo, "title": title, "body": body.strip()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("country", nargs="+", help="ISO2 of seed or path to a country JSON")
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="YouSpeed checkout")
    parser.add_argument("--issues", action="store_true", help="Include Markdown drafts, never post")
    parser.add_argument("--drives", type=int, default=2)
    parser.add_argument("--hours", type=float, default=3)
    parser.add_argument("--km", type=float, default=100)
    parser.add_argument("--encounters", type=int, default=100, help="Usable reviewed encounters per field day")
    args = parser.parse_args()
    root = args.root.resolve()
    try:
        gates = read(root / "shared/tsr/applicability/qualification-gates-v1.json")
        rates = {k: getattr(args, k) for k in ("drives", "hours", "km", "encounters")}
        result = {}
        for name in args.country:
            p = profile(name)
            if p["iso2"] in result or any(v["iso3"] == p["iso3"] for v in result.values()):
                raise ValueError("Duplicate country code " + p["iso2"] + "/" + p["iso3"])
            item = {"iso3": p["iso3"], "inventory": inventory(root, p), "budget": budget(p, gates, rates)}
            if args.issues:
                item["issues"] = dict(drafts(p, item["budget"]))
            result[p["iso2"]] = item
        print(json.dumps(result, indent=2, ensure_ascii=False))
    except (OSError, KeyError, TypeError, ValueError, AttributeError) as exc:
        parser.error(f"Check country profile and YouSpeed root: {exc}")


if __name__ == "__main__":
    main()
