{country} · Interpret OpenStreetMap road speeds and build offline map candidates

**{iso2} / {iso3} · {side}-hand traffic · {unit}**

{roads}

## Data and checks

- [ ] Pin Geofabrik PBF, date, checksum, licence and administrative boundaries. Compare coverage with extract buffers, holes, islands and adjacent packages. Count drivable ways and length by region and road type, explicit, implicit, conflicting and unresolved speeds. Recheck the target size budget on current inputs. Keep the download region separate from physical jurisdiction.
- [ ] Sample local Taginfo and real ways. Preserve raw [speed tags](https://wiki.openstreetmap.org/wiki/Key:maxspeed), units, direction relative to way order, reversed one-ways, lanes, vehicle, zones, source and type, defaults, [conditions](https://wiki.openstreetmap.org/wiki/Key:maxspeed:conditional), variable, none and missing. Audit `settlement_context.py`, local time zone, holidays and DST. Use reviewed legal predicates, never a guess from a nearby sign or road rank.
- [ ] Test physical [traffic_sign](https://wiki.openstreetmap.org/wiki/Key:traffic_sign) objects, direction, panel grouping, carriageway, way attachment and start/end scope separately from road rules. Include opposite-side and side-road negatives. Audit country filters and German-specific inventory logic. Retain uncertain associations as evidence. No OSM edits.
- [ ] Exercise V3 inputs, v4 packed outputs, direction, conditional and upcoming paths in both native readers. Build local full artifacts for conditional capability. Include the verified `{iso3}-rules.json` digest. Update both BundleTargets files and regenerate regional coverage in staging. Keep fixtures and public release receipts distinct.
- [ ] Run targeted `python3 -m pytest -q tests/map scripts/map/tests tests/tsr/test_country_pack_discovery.py`. Compare matched way, unit, source, condition and fallback on identical labelled traces for both directions, junctions, package edges, overlaps, stale data and missing neighbours. Report size, memory, lookup latency, determinism and unresolved counts.

Attach a reproducible manifest, attribution and regression results for the app handoff. No publication or reference-policy changes.
