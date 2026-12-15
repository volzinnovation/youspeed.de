# Baden-Württemberg traffic signs, 12 December 2026

New Baden-Württemberg builds exclude the MobiData BW traffic-sign inventory
(`mobidata-bw-vzk`). Rebuild from the road extract to restore OpenStreetMap
town signs previously suppressed as nearby duplicates and to recompute the
intervals between signs. Removing inventory rows alone would leave derived
rules and gaps in town coverage.

The change applies to the shared offline bundle. It preserves OSM speed tags,
conditional rules, settlement data, directed lane and road information,
corridors, lookahead and the option to add Inspector-approved display signs.
It leaves camera recognition, shared pictograms, the speed-reference policy
and the separate roadworks service unchanged. Existing downloads keep their
old contents until replaced by a new full bundle.

## What the December 9 bundle contained

The [December 9 packed BW release](https://github.com/volzinnovation/youspeed.de/releases/tag/baden-wuerttemberg-packed-v1-2026-12-09-refresh-48284255724-1)
had 163,504 MobiData inventory records. All reached the runtime table. The
manifest's `inventory_only` label describes the raw table. The builder also
derived 105,012 directed rule intervals from 71,533 distinct MobiData signs,
including 33,479 continuations onto another way.

| MobiData class | Records | Accepted road matches | Signs with rules | Signs with an all-lane rule |
|---|---:|---:|---:|---:|
| DE:274 speed limits | 83,276 | 54,164 | 54,164 | 52,285 |
| DE:278 speed-limit end | 9,769 | 5,970 | 5,970 | 5,970 |
| DE:282 end of restrictions | 1,567 | 918 | 918 | 918 |
| DE:310 town entry | 13,788 | 6,318 | 6,318 | 6,318 |
| DE:311 town exit | 9,312 | 4,163 | 4,163 | 4,163 |
| Other secondary signs | 45,792 | 29,984 | 0 | 0 |
| **Total** | **163,504** | **101,517** | **71,533** | **69,654** |

The [per-code CSV](MOBIDATA_BW_SIGN_CONTRIBUTION_2026-12-09.csv) lists every
literal code with its German designation, normalized code, runtime type,
parameter status, camera labels, matches and rule counts.

- **16 codes generated rules.** The 12 posted limits were 10, 20, 30, 40,
  50, 60, 70, 80, 90, 100, 120 and 130 km/h. The other four codes were
  DE:278, DE:282, DE:310 and DE:311. None of the 9,769 DE:278 records
  encoded a speed. DE:282 is stored as secondary but also ends restrictions.
  The snapshot contained no DE:274.1 or DE:274.2 zone signs.
- **53 literal codes normalized to 51 classes.** The two annotated records
  `DE:274-50[WVZ Rombachtunnel]` and `DE:331.2[]` were excluded from directed
  rules. The largest secondary groups were pedestrian crossings (15,175),
  no overtaking (6,911), keep right (6,214) and no entry (4,460). Secondary
  signs could appear by proximity even without an accepted road match.
- **38 normalized classes carried camera labels.** These covered 113,998
  records and 40 distinct labels. An empty label array means no exact
  classifier mapping was stored. It does not prevent an inventory rule.
- **Rule counts measure potential influence.** Of the 71,533 signs with
  rules, 1,868 had conditional scope and 11 had unresolved lane scope.
  Of the remaining 69,654, 68,773 had at least one positive-length all-lane
  interval. Actual activation also depends on the matched road and direction.

The separate OSM source contributed 8,922 town signs. The December 9
manifest reported zero Inspector-approved groups. The packed OSM node file
contained 76,395 nodes with traffic-sign or speed tags. These nodes can also
describe the same physical signs and are excluded from the MobiData totals.

## Quality and coverage

The matcher accepted 62.1% of MobiData records. Of the 61,987 remaining
records, 43,218 had ambiguous paths, 10,108 had no verified path, 7,447 had
low source confidence, 1,166 had conflicting values, 46 lacked OpenLR
references and two contained unverified annotations. These counts exclude
the one conflicting OSM town sign in the combined manifest.

Among 51,574 nonempty all-lane speed intervals on the original sign's way,
45,347 had a plain numeric OSM speed in the same direction. Of these, 33,171
agreed and **12,176 differed (26.9%)**. Another 5,210 had no explicit OSM
speed and 1,017 had nonnumeric tags. The comparison uses the directional
raw tag with the general `maxspeed` fallback. The all-lane filter excludes
conditional and unresolved rules. A posted sign can apply to
only part of a way. Neither matching nor disagreement establishes real-world
correctness. Removing the feed also removes sign evidence on roads where
OSM has no explicit limit.

The inventory speed was lower than the OSM tag in 10,656 comparisons and
higher in 1,520. In 10,994 cases the difference was at least 20 km/h. The
two most frequent pairs were 30 vs 50 km/h (4,396) and 70 vs 100 km/h
(2,245), with the MobiData value given first. These intervals are suitable
for targeted checks against independent observations.

The October 17 and December 5 snapshots had identical sets of canonical
feature fingerprints, despite different GeoJSON snapshot hashes. The latest
record update was September 17. The SHA-256 of the sorted, concatenated ASCII
`record_key` values was
`b6b1a6293d227a4c362171beba18d6b3b5141a4ac40d130f45ca0cb69c86742c`.

## Local full rebuild

The local candidate uses the December 9 release's Geofabrik OSM extract
(`2026-12-08T21:21:32Z`, SHA-256
`edb4c34777a3beabba2e15e23b46838cc39497186e51c28631ec43c2b3c3f2e5`).
Both builds had zero Inspector groups. No release or device installation
was performed.

| Directed sign data | December 9 release | December 12 candidate |
|---|---:|---:|
| MobiData records | 163,504 | 0 |
| MobiData rule intervals | 105,012 | 0 |
| OSM town signs | 8,922 | 10,155 |
| OSM town signs with an accepted match | 8,921 | 10,153 |
| OSM town rule intervals | 13,375 | 15,855 |

The rebuild retained every previous OSM town sign ID and restored 687
entries and 546 exits. One entry and one exit in the final set conflict
and have no rules. The 15,855 intervals include 5,702 continuations.

Across 1,102,833 road ways, the 598,160 speed tags, 15,919 compiled speed
rules, 213,242 lane records, 1,776,586 road links, 5,658 corridor pairs and
4,410,662 lookahead successor records matched row for row. All 1,313,501
settlement segment classifications matched. On 315 segments the evidence
order differed and on 210 segments adjacent identical coordinates were
repeated differently. Road and lookahead distances differed by less than
2 × 10⁻¹² m. Sign and lookahead validators reported zero errors.

The v3 structural check and the v4 packing checks passed. The v4 package
preserved all 49 checked logical table counts, original metadata and all
1,102,833 road geometries from the local source DB. The sign-node file
hash differed from the December 9 release. Decoding both verified files
showed identical node IDs, coordinates, tags and associations for 76,395
nodes and 49,763 memberships. Only 1,175 distances along roads differed,
by less than 10⁻¹² m. The three v4 data files total 764,152,156 bytes,
down from 877,106,543 bytes. The local v3 manifest targets version 1.5.
Packed v4 keeps its previous 1.6 minimum. The app versions are unchanged.

The map tests (`tests/map` and `scripts/map/tests`) passed all 371 tests
and 175 subtests. The separate artwork checks are documented below.

For new packed builds, pin a fresh source with the current Inspector snapshot
if applicable. Use `--country-code DE --build-settlement-context
--build-way-links --way-links-schema detailed --corridor-mode paired
--build-upcoming-path --build-osm-town-runtime`. Historical October plans can
predate lookahead and directed town signs. Plans with MobiData inputs fail
the BW packaging check.

## Reproduction

The audit used the decoded SQLite image from the December 9 packed context.
The context SHA-256 was
`80111d608d317fb4c85099361c061a0aa881deeb1b32bdfdf5e211b077b5349e`.
The [MobiData BW source](https://mobidata-bw.de/dataset/verkehrszeichen-baden-wurttemberg)
was published by Verkehrsministerium Baden-Württemberg / MobiData BW
under [dl-de/by-2-0](https://www.govdata.de/dl-de/by-2-0), snapshot
`2026-12-05T23:00:00.006Z`, SHA-256
`175cad571bb2d1d552fa9860f848170e1087841b0ac8878b2fe034e4b3974949`.
The CSV aggregates the following query and adds German designations from
[`national_signs[normalized_code].designation.de`](../shared/tsr/sign-mappings/DE.json).

```sql
-- Count each source sign once, even when a rule continues across multiple ways.
WITH rules AS (
    SELECT r.sign_id, COUNT(*) AS intervals, COUNT(p.rule_id) AS continuations,
           MAX(r.lane_scope = 'all') AS all_lanes,
           SUM(r.lane_scope = 'conditional') AS conditional,
           SUM(r.lane_scope = 'unresolved') AS unresolved
    FROM traffic_sign_way_rule r
    LEFT JOIN traffic_sign_rule_path p USING (rule_id)
    GROUP BY r.sign_id
)
SELECT i.sign_code, s.normalized_code, s.kind, s.parameter_status, s.model_classes_json,
       COUNT(*) AS source_records,
       COUNT(CASE WHEN a.status = 'accepted' THEN 1 END) AS accepted_associations,
       COUNT(r.sign_id) AS rule_signs,
       COALESCE(SUM(r.all_lanes), 0) AS all_lane_rule_signs,
       COALESCE(SUM(r.intervals), 0) AS rule_intervals,
       COALESCE(SUM(r.continuations), 0) AS continuation_intervals,
       COALESCE(SUM(r.conditional), 0) AS conditional_intervals,
       COALESCE(SUM(r.unresolved), 0) AS unresolved_intervals
FROM traffic_sign_inventory i
LEFT JOIN traffic_sign_runtime s USING (source_id, record_key)
LEFT JOIN traffic_sign_association a USING (sign_id)
LEFT JOIN rules r USING (sign_id)
WHERE i.source_id = 'mobidata-bw-vzk'
GROUP BY i.sign_code, s.normalized_code, s.kind, s.parameter_status, s.model_classes_json
ORDER BY i.sign_code;
```

For the speed comparison, group the following rows by whether the trimmed
OSM tag is empty, nonnumeric or a decimal integer equal to or different
from the inventory value.

```sql
SELECT s.numeric_value,
       CASE r.direction WHEN 1 THEN d.maxspeed_forward ELSE d.maxspeed_backward END AS osm_tag
FROM traffic_sign_runtime s
JOIN traffic_sign_way_rule r USING (sign_id)
JOIN traffic_sign_way_direction d USING (way_id)
LEFT JOIN traffic_sign_rule_path p USING (rule_id)
WHERE s.source_id = 'mobidata-bw-vzk' AND s.kind = 'speed_limit'
  AND p.rule_id IS NULL AND r.lane_scope = 'all'
  AND r.end_chainage_m > r.start_chainage_m;
```

## Artwork checks for existing downloads

The initial check found five failures in 26 tests. After separating the
historical audit from the current display catalog, all 26 tests and 29
subtests passed with `python3 -m pytest -q tests/map/test_*mobidata* tests/tsr/test_*mobidata*`.
These checks verify presentation assets. They cannot establish whether a
sign exists on the road.

- [Coverage and provenance](../tests/tsr/test_mobidata_pictogram_coverage.py).
  The November 4 receipt matches commit `3f020706`. Its audit and input
  hashes remain unchanged. Current checks use the OpenSign Core lock and
  compare national SVG and PNG bytes with the original compatibility paths.
- **Unnumbered DE:278.** Commit `46bde274` approved use of the DE:282 image
  with the DE:278 code and label. The alias supplies no speed or classifier
  output. A numbered ending still requires its exact printed value.
- [Source contours](../tests/tsr/test_mobidata_source_contours.py).
  The German selection has 169 pairs. The driving catalog uses 162 distinct
  PNGs. DE:101-10 through DE:101-13, DE:110-12, DE:365-65 and DE:365-67
  are outside that catalog and absent from the source audit. Running
  `python3 scripts/tsr/generate_mobidata_contours.py --check` reproduced
  all 162 contours and their manifests in both directory layouts.

Both apps now look up the source contour alongside either the national
German PNG directory or its historical counterpart. The existing
`mobidata-bw-vzk` source check still excludes OSM town signs.
