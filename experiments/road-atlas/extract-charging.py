"""Reproduce the Karlsruhe-only station projection from a verified open snapshot."""
import argparse
import hashlib
import json
from contextlib import closing
from pathlib import Path
import sqlite3

SOURCE = "8ca4fe0948f93c191a20a934c21efaa509c6022eb9d6e54f47b5ff691bd23f79"
REGISTER = "de_woladen_bnetza_static_bundle"
QUERY = """
SELECT s.longitude, s.latitude, s.source_uid, c.source_uid, max(c.max_power_kw), s.station_uid
FROM stations s LEFT JOIN chargers c USING(station_uid, country_code)
WHERE s.country_code='DE' AND s.longitude > 8.34 AND s.longitude < 8.48
  AND s.latitude > 48.96 AND s.latitude < 49.045
GROUP BY s.station_uid, c.source_uid ORDER BY s.station_uid, c.source_uid
"""


def extract(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != SOURCE:
        raise ValueError("Expected the October 30 open SQLite assembly")
    uri = path.resolve().as_uri() + "?immutable=1&mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        data, sources = {}, {}
        for lon, lat, origin, provider, kw, uid in db.execute(QUERY):
            if uid not in data:
                data[uid] = [round((lon-8.41)*73000, 1), round((49-lat)*111200, 1),
                             None, origin, []]
            row = data[uid]
            if provider and provider != REGISTER and kw and kw > 0:
                row[2] = max(row[2] or 0, kw)
                row[4].append(provider)
        used = {s for row in data.values() for s in [row[3], *row[4]]}
        for key in sorted(used):
            url, raw = db.execute(
                "SELECT source_url, attribution_json FROM sources WHERE country_code='DE' AND source_uid=?",
                (key,)).fetchone()
            attr = json.loads(raw)
            sources[key] = dict(publisher=attr.get("publisher") or "Bundesnetzagentur",
                                source=attr["source_name"], url=url)
        if len(data) != 192:
            raise ValueError("Unexpected size for the pinned Karlsruhe window")
        return dict(sha256=SOURCE, assembled="2026-10-30", germany="2026-10-20",
                    sources=sources, sites=list(data.values()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshot", type=Path)
    parser.add_argument("--check", action="store_true", help="compare without writing")
    args = parser.parse_args()
    layer = extract(args.snapshot)
    js = "const chargingSites = " + json.dumps(
        layer, ensure_ascii=False, separators=(",", ":"), allow_nan=False) + ";\n"
    dest = Path(__file__).with_name("charging-sites.js")
    if args.check:
        if not dest.is_file() or dest.read_bytes() != js.encode():
            raise SystemExit("Charging projection missing or stale")
    else:
        dest.write_bytes(js.encode())
    print(len(layer["sites"]), "records,", len(layer["sources"]), "sources")
