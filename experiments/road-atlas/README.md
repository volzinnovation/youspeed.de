# Road atlas · Karlsruhe

Open [index.html](index.html) directly in a modern browser. Choose one of four journeys, select an OSM way on the map and compare a closure or a speed cap. The four mode buttons change what the next click does. Start and end snap to nearby nodes with outgoing roads. Zoom centers on the inspected section. The model recomputes both paths for the same departure minute, weekday flag and road weather.

The initial example closes way 364582537 on the Südtangente. At noon on a dry weekday the model changes from 11.48 km in 606.64 seconds to 8.70 km in 672.44 seconds. The detour is shorter in distance but takes approximately 66 seconds longer at the modeled speeds. Displayed times round independently.

## Inspect a section

1. Choose **Prüfen** and click a road. The white arrow shows forward order in the OSM geometry, including for a one-way section where only the opposite direction is permitted. The separate **Eingriff** mode changes the simulated intervention.
2. Under **Abschnitt prüfen**, select either journey and use the arrows to step through the actual ordered sections. **Fahrt** marks the direction traveled on that journey. Both directions show the base speed or assumption, the chosen condition and the speed before the intervention. An arrow between speeds shows a hypothetical change. Expand **Quellwerte und Zeitgrenzen** for raw tags, section and node IDs.
3. Choose **Bedingungen im Netz** to explore all 97 tagged sections on 90 ways without changing the route. Across their 161 allowed directions, 147 have supported time conditions, 10 have wet conditions, 2 have an unresolved weight clause and 2 have no applicable clause. A `maxspeed:reason:conditional` tag supplies context only.
4. The first two examples are Kanalweg. On weekdays from 07:00 through 16:59 the 30 km/h clause only applies backward on way 1026124744 and forward on way 1026124745. The other direction retains 50 km/h. At 17:00, or with weekdays unchecked, both directions use 50 km/h. The interval strip reflects the selected day. The white marker shows the selected local minute. Overnight windows qualified by a specific weekday remain unresolved because this control cannot identify the previous day.

## Save a local comparison

- **Karte ↓ PNG** saves the current map viewport with legend, conditions, selected IDs, attribution and simulation notice. Use **Übersicht** first for a wider view.
- **Verlauf ↓ GeoJSON** saves a local FeatureCollection. The features are ordered first by journey (baseline then scenario), then in travel order. Each LineString starts at the departure node of its section, including reversed intermediate vertices. The `sequence` counter starts at 1 per journey. Properties include section and way IDs, directed speed evidence, condition state, raw tags, modeled seconds and cumulative distances. The top-level `journeys` summary distinguishes a zero-length route from an unreachable destination. Additional top-level fields preserve the inspected section, simulation settings, source name, database digest and attribution.
- Geographic coordinates approximately reverse the 0.1 m local grid transform in the extractor. They are unsuitable for surveying. The trace holds the departure time constant. Elapsed seconds are model outputs and do not trigger new time evaluations. No live API is involved.

## Scope of the simulation

This is an isolated graph experiment. It does not modify either mobile client, the approved state machine, sign policy, data packages or deployed site. The small regional extract does not constitute a validated routing network. Do not use the times for navigation.

- The extract selects ways entirely inside the rectangle 8.34–8.48°E and 48.96–49.045°N. The list of included highway types is in [extract.py](extract.py). The 8,543 source ways yield 8,212 nodes and 9,950 sections. Each permitted direction makes a separate arc. Geometry vertices shared at seven decimal places are treated as intersections. That can miss real connections or introduce incorrect ones. Closed loops without a distinct endpoint are omitted.
- Local coordinates use an equirectangular approximation around 49°N. The model adds the time of each section at the recorded numeric speed, assumes 30 km/h where unknown and 7 km/h for unmapped living streets. A vehicle maintains a constant speed with no traffic lights, acceleration, waiting, turn restrictions, access checks or congestion.
- Conditions recognize explicit time intervals, weekday intervals and wet weather. Intervals include the start and exclude the end. Daily midnight wrapping is supported. Direction-specific speed conditions take precedence. The chosen minute is held constant. Unsupported clauses use the fallback speed and are flagged. An explicit wet limit may exceed an assumed dry speed when the dry value is missing. In the hypothetical intervention, the new cap can only reduce the modeled speed. A closure removes both directions of the entire chosen OSM way.
- Paths use Dijkstra's algorithm. A second implementation relaxes edges in a FIFO queue. The test compares reachability and elapsed time, checks every returned leg and tries four interventions on four routes in four contexts. Also covered are single-direction roads, no path, time boundaries and 15,456 directional condition checks. Agreement checks the algorithms given the extract. It cannot certify the roads themselves.

## Reproduction and data

Run `node check.js` here for offline verification. Run `python3 -B extract.py /path/to/source.sqlite` only when intentionally rebuilding the local extract with Python SQLite RTree support. The source path under the original YouSpeed checkout is `mapdata/build/packed-v4-2026-11-17-conditional-bw/baden-wuerttemberg/work/source.sqlite`, SHA-256 `e973d279de2803b13037b9e87132be72f28a22d8f9c9bbef79d73093772b1849`. Its source metadata names the September 13, 2026 Baden-Württemberg PBF. The generation directory date is not a map freshness claim.

Road geometry and attributes © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), ODbL 1.0. Preserve provenance and review source and downstream license obligations before any distribution. This prototype stays local.

## A2 · Passing near a charging site

Enable **Ladestandorte vergleichen** to overlay 192 station records. The table compares the same records before and after the road intervention. Choose a maximum extra travel time and an optional power threshold. Pick a record to see its candidate street, segment distance from the reported location, provider evidence and extra model time. **Auf Karte zeigen** centers the white ring on that record. For a unique match the line points to the nearest point of the section. **Übersicht** restores the whole map. The PNG includes the overlay if enabled. GeoJSON remains a road trace.

At noon on a dry weekday, with all records and a two-minute allowance, each preset closes the entire OSM way of the longest section on the initial journey. Times are the fastest modeled A–B times in seconds. The first comparison grants two extra minutes over each journey’s fastest time. The last column holds the original deadline fixed for both routes.

| Journey | Closed way | Seconds before → after | Within 120 s before → after | Entered / left | Within original deadline before → after |
| --- | ---: | ---: | ---: | ---: | ---: |
| Westen → Durlach | 364582537 | 606.64 → 672.44 | 10 → 22 | 13 / 1 | 10 → 8 |
| Moltkestraße → Ostring | 813683742 | 492.94 → 519.55 | 22 → 21 | 0 / 1 | 22 → 18 |
| Weiherfeld → Nordstadt | 450125420 | 549.04 → 616.56 | 13 → 15 | 2 / 0 | 13 → 10 |
| Weststadt → Rintheim | 540029308 | 500.53 → 514.56 | 14 → 14 | 0 / 0 | 14 → 13 |

The first closure makes even the fastest trip about 66 seconds slower. The two-minute cutoff therefore moves from 726.64 to 792.44 seconds. More sites can fall inside the allowance even though the absolute time via any fixed section can only stay the same or increase. Holding the original cutoff of 726.64 seconds fixed leaves eight records, down from ten. The map uses the relative allowance. The fixed comparison is unavailable if no baseline route exists.

### What qualifies

- Project each station point onto every eligible polyline segment in the local grid. Exclude trunk roads, all link classes and sections with no permitted direction. Keep the closest section per OSM way within 75 m, breaking ties by section index. Of 192 records, **17** have no candidate and **104** have a second distinct way inside the radius within 10 m of the closest distance. Exclude both groups from the travel calculation. A split street with different OSM way IDs can trigger this conservative ambiguity rule.
- Keep the remaining **71** associations fixed across scenarios. For each permitted direction, add the fastest time from A to the section entry, the full section time and the fastest time from its exit to B. The minimum gives the time via that section. Incoming arcs retain their original direction's speed and conditions when computing times to B. Repeated nodes and turns at endpoints are allowed. The model requires a full traversal even if the nearest point is at one end. For all four comparisons **1** of the 71 is unreachable before and after, leaving 70 records split between the two time categories.
- This measures proximity to a traversed street. A parking entrance, driveway, crossing, barrier or actual access route can change the answer. The thresholds are illustrative. No time for entering the site, waiting or charging is included. Geometry gaps, clipping and differing source dates also affect the counts. Records may share a physical location. The layer provides no navigation, live status, compatibility or performance guarantee.

### Charging data and checks

The German data are dated October 20, 2026 in the October 30 open SQLite assembly. The local source under the analytics checkout is `output/estonia-activation-2026-10-30/release-67d470bf004d/public/open_static.sqlite3`. Its SHA-256 is `8ca4fe0948f93c191a20a934c21efaa509c6022eb9d6e54f47b5ff691bd23f79`. The extractor verifies the digest before opening the database read-only. It uses German stations strictly inside the road rectangle and the same approximate 0.1 m grid. Station keys are used only for grouping and order. The displayed record numbers are local to this projection.

The maximum positive rating per record uses provider-reported point ratings. Register-derived rows can repeat the whole site's power, so they contribute no rating. There are 123 records without a provider rating. Of the 69 with ratings, 38 reach 50 kW and 32 reach 150 kW. The unfiltered view retains all 192.

Station positions and power evidence come from Bundesnetzagentur and Mobilithek publications by Eco-Movement, EnBW AG, Hamburger Energienetze GmbH, LichtBlick eMobility GmbH, vaylens GmbH and Wirelane GmbH. [The projection](charging-sites.js) retains the source keys, publication titles, publishers and URLs for these seven sources. Keep the original open snapshot's attribution and license records for any later distribution review.

Run `node check-charging.js` alongside `node check.js` offline. The charging checks include geometry boundaries and ties, direction-dependent conditions, disconnections, filters, closures and speed caps. A separate FIFO implementation checks 32 all-node distance arrays against the heap search using the same speed inspector. To verify the projection byte for byte, run `python3 -B extract-charging.py /path/to/open_static.sqlite3 --check`. Omit `--check` only to regenerate the projection.

## A3 · Four junctions where assumptions change the answer

Open [Vier Kreuzungen im Vergleich](junctions.html) from the atlas. Select **Unklare Abbiegung**, then toggle **Ohne sofortiges Wenden**. The first experiment removes a single turn. The model still gets around it by traveling 2.2 m along an adjoining section and immediately reversing. Removing those reversals increases the modeled difference from 0.53 to 18.62 seconds. This is a sensitivity test. The actual legality of this turn is unresolved.

The four selected examples use the same dated Karlsruhe roads, dry weekday noon and the original speed solver. Each row changes one connection. Values in seconds round independently. The final column repeats the edit with immediate reversals disabled on both sides of the comparison. Baseline times happen to stay unchanged for these four pairs.

| Case and zero-based atlas sections | Evidence from the snapshot | Hypothetical edit | Atlas → edited | Edited without immediate reversals |
| --- | --- | --- | ---: | ---: |
| Karoline-Luise-Tunnel × Lammstraße, 8739 / 6025 | Tunnel tag on the first way, interior crossing in projection, no common source vertex or endpoint link | Insert a shared node at the crossing | 194.03 → 26.81 | 26.81 |
| Litzenhardtstraße, 9395 / 724 | Shared node 24938195 at both endpoints, explicit link and certified continuation into a tunnel | Disconnect this forward transition on a change of tunnel tag | 8.39 → 233.68 | 233.68 |
| Klosestraße → Gutschstraße, 302 / 1 | Shared node 14581144 inside the second way, absent from the endpoint index | Suppress the selected turn for lack of an endpoint link | 25.75 → 38.59 | Unreachable |
| Siegfried-Kühn-Straße → Steinhäuserstraße, 103 / 6223 | Shared node 1697635723, explicit link, node and both ways flagged for review | Suppress this single unresolved turn | 14.36 → 14.89 | 32.98 |

The first case deliberately creates a spurious shortcut across apparent grades. The unmodified atlas does not insert it. No elevation survey was used. The portal shows why a change of tunnel tag alone is also a poor reason to remove a transition. At the Klosestraße junction the model travels 53.5 m along Gutschstraße and the same distance back. “Unreachable” applies only to the clipped graph under those assumptions. **Rückfahrt** reverses the endpoints and retains the edit. In all four examples each return time matches its unedited return time, with or without immediate reversals.

### What the data establish

[The extractor](extract-junctions.py) verifies the same SQLite hash as the road extract and records the graph and source PBF hashes in [junction-data.js](junction-data.js). It checks the incoming endpoint, shared geometry and source node IDs where applicable. These are selected counterexamples, with no estimate of their frequency in the whole network.

- The source builder in `scripts/map/build_spatialite_v3.py` creates `way_links` by matching **endpoint coordinates**. A missing row can occur at an internal junction. An explicit link alone supplies no pairwise turn permission.
- The builder in `scripts/map/build_upcoming_path.py` uses source OSM node IDs, incidence capped at three and conservative access and restriction flags. A certified successor identifies an unbranched continuation under that algorithm. A stop withholds that proof. A flagged node may indicate access tags or a restriction relation. A flagged way can participate in a restriction elsewhere. The tables here do not resolve the precise maneuver.
- [The experiment](junction.js) splits crossing sections in proportion to lengths along their projected polylines, conserving recorded length and directions. For turn tests it uses a separate arrival state per directed section. This preserves other approaches and permits a slower arrival if it unlocks a better onward route. Optional suppression of immediate reversals excludes consecutive traversals of the same section. Longer loops remain possible. No app, shared policy, baseline road data or charging calculation changes.

### Offline verification

Run `python3 -B extract-junctions.py /path/to/source.sqlite --check` with the original open snapshot documented above. Omit `--check` only to regenerate the four evidence records. Run `node check-junctions.js`, `node check.js` and `node check-charging.js` here. A FIFO solver independently keeps the last section at each node, shares the speed inspector and checks 32 route outcomes including unreachable cases. Synthetic fixtures cover a one-way crossing, touching and multiply intersecting lines, and a slower arrival needed for a permitted exit. With an existing Playwright installation and local Chrome, `node check-junctions-browser.cjs` exercises the offline page at widths 320, 390 and 1280. Set `PW_PATH` to an existing Playwright module if needed. An optional output filename saves the desktop view.

## A4 · Freiburg routes and Basel road inventory

Open [Freiburg und Basel](regions.html) directly or follow **Weitere Ausschnitte** in the Karlsruhe atlas. Try **Merzhauser Straße** at noon and select an orange section to inspect its evidence. On **Kronenstraße**, switch from 21:59 to 22:00. In **Basel**, choose **Ohne Wert** to isolate 30 ways with missing speed tags. Click a line on either map or choose one from the list. These are small, separately projected samples. Neither supports navigation.

### Two distinct data contracts

- [Freiburg](freiburg.js) uses the **September 13, 2026** Baden-Württemberg open road database already pinned above. The rectangle spans 7.832–7.853°E and 47.984–48.001°N. The same geometry and highway filter as Karlsruhe gives 948 ways, 890 graph nodes, 1,004 sections and 1,393 permitted directions. The adapter checks conditional tags against the road speed source table. No sign inventory is used.
- [Basel](basel.js) uses the existing Swiss national OSM-derived V3 database at `mapdata/dist-v3/switzerland/speeds_v3.sqlite` in the original YouSpeed checkout, SHA-256 `44176ac7aee8620c1b1ef8197b28629386c02bb943ca9226dc9570a259614a9b`. Its metadata says `switzerland-latest.osm.pbf`. The source date is unknown. The rectangle spans 7.582–7.601°E and 47.549–47.559°N. Of 379 ways, 49 report 20, 144 report 30, 156 report 50 and 30 lack a value. The Swiss table provides no directional or conditional evidence. All 379 retain unknown direction and conditions. The adapter exposes no route calculation. A raw tag is insufficient evidence of an applicable limit.

Both regional files preserve © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), ODbL 1.0, source fingerprints and projected bounds. Both source databases report schema version 1. The extractors separately check country, digest, vertex policy and presence of the direction table. The viewer uses distinct schema names, checks their source identity and keeps node indices local. Each projection stores the grid origin as integer longitude and latitude in ten-millionths of a degree, followed by the eastward and southward metre factors per unit. Both retain Karlsruhe’s whole-way selection rule and 0.1 m rounding. There is no cross-region routing, data join, charging layer or completion of missing Swiss values from German observations.

### Consequences of unknown speed evidence

Freiburg has 25 permitted directions with supported time conditions. Of these, 21 have a daily overnight clause and four have weekday intervals. A further **114 directions** have `30 @ (00:00-06:00,22:00-24:00)`. The existing parser cannot evaluate this two-interval expression. Its activity stays unknown at every test time. Another 51 directions lack numeric base speeds. The remaining 1,203 carry a mapped value without a condition.

**Mit Ersatzwerten** uses the existing simulator's fallback for unresolved clauses and absent speeds. **Ohne Ersatzwerte** removes each direction that would need a fallback, keeping the other direction independently. Both calculations use the same endpoints, dry roads and fixed departure minute. Neither result proves real access or travel time. The table shows modeled seconds at weekday noon.

| Example | Local nodes | With fallback | Without fallback | Observation |
| --- | --- | ---: | ---: | --- |
| Merzhauser Straße | 649 → 88 | 82.32 | 158.65 | Two of 32 original sections have unresolved conditions. |
| Kronenstraße | 317 → 363 | 167.35 | 167.35 | At 22:00 the selected path changes and both times become 193.08 s. |
| Eschholzstraße | 426 → 505 | 55.25 | Unreachable | Losing connections in the clipped graph leaves no path under this filter. |
| Helligestraße | 105 → 788 | 18.03 | 48.86 | The first route uses one assumed value. Unchecking Mo–Fr changes the two times to 12.05 and 42.88 s. |

### Replay

In this directory run `python3 -B extract-regions.py /path/to/source.sqlite /path/to/speeds_v3.sqlite --check` with the BW and Swiss paths documented above. This also regenerates Karlsruhe in memory and checks it byte for byte. Omit `--check` only to recreate the two new files. Together they occupy 150,465 bytes.

Run `node check-regions.js` for 27,860 permitted-direction evaluations, 160 route comparisons against a separate FIFO solver with a literal time evaluator, schema rejection, geometry bounds and Swiss inventory checks. A synthetic one-direction case exercises a rejected conditional. With existing Playwright and local Chrome, `node check-regions-browser.cjs` checks both maps, a section click, all four journeys, time boundaries, zoom, switching between regions and five Swiss filters at widths 320, 390 and 1280. Set `PW_PATH` to an existing Playwright module if needed. An optional output filename saves the desktop preview.

## A5 · When conditions change during a journey

Open [Fahrzeit mit Wetter- und Zeitwechsel](journey.html) directly or from the Karlsruhe atlas. At the default 21:59:52 departure, step back from **02b** to **02a**. The first 56.51 m of section 4578 take place before 22:00 at 50 km/h. Only the remaining 57.89 m use the model’s 30 km/h night value. Selecting one of the three runs changes the stage list. Each row highlights its share of the directed section in white and shows its distance, speed, entry and exit times, source rule and activation state.

The page compares three calculations for identical endpoints and departure. **Startweg · Startwerte** selects a path with conditions frozen at departure, matching the original atlas's fixed-minute model. **Startweg · laufende Uhr** replays exactly those sections with the clock advancing. **Neu berechnet · laufende Uhr** solves the path again from departure with the modeled changes known in advance. Comparing the second and third isolates the benefit of changing the path. On Moltkestraße at nightfall the replay costs 21.73 s more than the frozen estimate. Recomputing saves 11.78 s relative to that replay. It still takes 9.95 s longer than the frozen estimate.

### Six selected examples

The graph, zero-based indices, © OpenStreetMap contributors attribution and September 13, 2026 Baden-Württemberg snapshot are those of [karlsruhe.js](karlsruhe.js) documented above. Monday, the departure times and the weather changes are illustrative inputs. Each preset restores its own settings. The three columns give modeled seconds rounded independently.

| Example | Nodes | Departure | Assumption | Frozen | Replay | Recomputed |
| --- | --- | --- | --- | ---: | ---: | ---: |
| Moltkestraße, start of night window | 5026 → 6256 | 21:59:52 | Dry | 63.64 | 85.37 | 73.59 |
| Moltkestraße, end of night window | 5026 → 6256 | 05:59:52 | Dry | 78.92 | 71.07 | 66.84 |
| Kanalweg | 3128 → 7791 | 06:59:56 | Dry | 11.39 | 16.32 | 16.32 |
| B 36 | 6487 → 7604 | 12:00:00 | Wet after 8 s | 18.02 | 20.03 | 20.03 |
| Ramp without numeric base | 1839 → 3147 | 12:00:00 | Wet after 8 s | 34.48 | 23.89 | 23.89 |
| Ramp with unresolved weight clause | 1019 → 394 | 12:00:00 | Dry | 9.73 | 9.73 | 9.73 |

Try Saturday on Kanalweg. All three times become 11.39 s. Weekday conditions are inactive, and the directional clause on section 8536 only applies in reverse. On the B 36, select a continuously wet road to get 21.63 s. The first ramp illustrates a misleading apparent gain. The assumed dry value of 30 km/h is lower than the explicit wet value of 50 km/h. On the second ramp the weight condition stays unknown. Equal times there do not establish that the clause is inactive.

**Nur vollständige Werte** removes every direction with missing numeric base or unresolved clause throughout the journey, including periods with a usable conditional speed. Neither ramp then has a path in the clipped graph. The filter keeps connectivity independent of time. This is intentionally more conservative than checking the active value alone at departure.

### Timing model and independent checks

[The solver](journey.js) uses the existing graph inspector for directional permissions, rule parsing and fallback values. Speed is a function of local model time. A time window includes its start and excludes its end. At each relevant boundary the solver accounts for distance already traveled at the previous speed and continues with the remaining distance. It advances the weekday across midnight, using 24-hour days without holidays or daylight-saving changes. The optional weather transition applies everywhere eight seconds after departure. Only explicit wet clauses react. Unsupported clauses retain an unknown state with the same numeric fallback as the original atlas unless excluded. The optional transition, equal-time boundaries and one-nanosecond numerical tolerance are implemented entirely within this viewer.

A queue revisits improved node arrivals. Every included arc has positive speed at every time. Two travelers on the same arc experience the same future speeds, so the earlier entrant has a nonnegative distance lead and cannot arrive later. The earliest label per node suffices in this model. Earlier labels could fail with different assumptions about turn restrictions, time-varying access or speeds fixed only at each arc's entrance. Ties need not select a unique path. The restricted geography, inferred junctions, omission of traffic, immediate speed changes and other atlas limitations still apply. The experiment is unsuitable for navigation. It leaves the original atlas, fixed-minute trace, native apps and shared policy unchanged.

Run `node check-journey.js` here. An independent reference reads the literal tags, integrates distance in one-second bins with fractional endpoints and exhausts simple paths on small synthetic graphs. All supported changes in the tests occur on whole seconds. A separate minimum-label search checks the six pairs on the full graph. The 1,096 small-graph checks and 264 Karlsruhe checks include fixed and advancing clocks. The test verifies the replay and its stage times separately, including simultaneous events, direction asymmetry, weekday rollover, overnight windows, unreachable targets and arrival exactly at a boundary. Run `node check.js`, `node check-charging.js`, `node check-junctions.js` and `node check-regions.js` for the preceding work.

With existing Chrome and Playwright, `node check-journey-browser.cjs` opens local files offline at widths 320, 390, 820 and 1280 and checks every preset, all three runs, stage controls, day and time changes, four weather settings and missing paths. Set `PW_PATH` to an existing Playwright module if needed. An optional output filename saves the desktop view.

## Second study · A1 · Does the nearby road establish an entrance?

[The approach audit](approaches.py) reconstructs the original 71 unique
associations from all 192 local records. The 104 ambiguous and 17 distant
records stay outside the audit. Every retained association has **proximity
evidence only**. Zero entrances have been verified. Do not use this experiment
for navigation or assume that a charger can be reached from its nearest street.

Run without a database to inspect the two modeled directions at each street.
Supply the pinned September road database described under *Reproduction and
data* to include service roads and restriction evidence. Omit the record
filter for the complete JSON report. IDs refer only to this station projection.

```sh
python3 -B approaches.py --record 16
export BW_ROADS=/path/to/source.sqlite
python3 -B approaches.py --roads "$BW_ROADS" --record 30
python3 -B approaches.py --roads "$BW_ROADS"
python3 -B -m unittest -v test_approaches
node check-charging.js
```

- **Street direction.** Of 142 directions, the atlas models 132 and excludes
  10. Looking along each modeled segment, the station appears to the right
  in 54 cases, to the left in 50 and on an uncertain side in 28. Bearings
  run clockwise from grid north. Withhold the bearing and side when nearest
  legs tie on one way or the projection lies within 0.2 m of a vertex.
  Also withhold the side within 0.2 m of the centerline. This tolerance
  accounts for grid rounding only. Road width and survey error are unknown.
- **Other roads.** In the pinned database 64 records have a mapped driveway
  or parking aisle within 75 m. For 39 it is closer than the modeled street.
  The audit selects the closest such way by projected distance, breaking ties
  by way ID. It never replaces a routing section. The nearest service way
  shares a source node with the street for 18 records. The test considers
  entire ways, so this node may lie outside the modeled section. Directions
  +1 and −1 follow and oppose the source geometry respectively. Incoming and
  outgoing segment statuses describe separate arms. Turn permission stays
  unknown even when both arms are allowed.
- **Possible crossings.** For 19 records the straight line between the
  projected street point and the station crosses another mapped road in
  the plane. Count distinct other ways with a strictly interior intersection
  on both segments. Ignore endpoint touches and collinear overlap. The line
  is hypothetical. The database omits some obstacles and paths. A missing
  tunnel tag or a clear way-level restriction flag cannot establish grade,
  a physical barrier's absence or permission to cross.

Record 16 on Fautenbruchstraße lies 33.24 m from the street. A parking aisle
16.80 m away shares two source nodes with the street. For record 30 on
Hebelstraße the projection spans 46.57 m and intersects four service ways.
The closest parking aisle is 4.72 m from the station and shares no source
node with the street. At record 82 on Gablonzer Straße, a common node exists
but the outgoing driveway segment carries an unknown permission. Each needs
independent evidence of the actual entrance, connecting path and access rules.

The CLI leaves the source files untouched. Its report preserves the two input
identities and charging attribution. Road data © OpenStreetMap contributors,
ODbL 1.0. The optional SQLite inspection verifies the road database digest
before opening it read-only. Tests compare all section IDs, distances and
directions against the existing JavaScript model and exercise synthetic
vertex ties, orientation, zero-length legs and projected crossings.

## Second study · A2 · Charging across a speed change

Open [Abfahrt mit Ladestopp](departures.html) offline. The selected Monday
21:40 departure starts with 30 kWh, uses the stepped curve and has no wait.
The second road leg crosses 22:00 on section 4578. Switching to constant
power moves the modeled arrival from 22:01:09 to 21:56:10. Choose
**Unbekannt** for the queue to withhold the selected result. The bars still
show the 16 explicit model cases for each departure.

| Departure | Earliest modeled arrival | Latest modeled arrival |
| --- | --- | --- |
| 21:40 | 21:50:46 | 22:06:13 |
| 21:45 | 21:55:46 | 22:11:13 |
| 21:50 | 22:00:50 | 22:16:13 |
| 21:55 | 22:06:01 | 22:21:13 |

Each row crosses two starting energies (30 or 39 kWh), two charging curves,
two waits (zero or five minutes) and two states of OSM way 334699573
(open or closed in both directions for the trip). These are discrete
experiments. Other times, weather or queue lengths could lie outside the
displayed range.

- The road legs run from 2644 to 5026 and from 5026 to 6256 in the dated
  Karlsruhe graph. Both ignore arcs with missing or unresolved speed rules.
  The second leg uses the original clock including any fractional second,
  queue and dwell. A weather shift during charging applies on departure.
  The model retains the 24-hour days and routing limitations of A5 above.
- The charger, the 80 m link taking 30 s each way and every vehicle input
  are invented. The stop has no association with the 71 records in A1.
  A proximity-only stop is rejected. This model cannot establish access.
- Consumption is 200 Wh/km including both connector legs. The 60 kWh
  battery must retain at least 4 kWh. At the stop the target is 48 kWh
  for a hypothetical longer onward journey. Net charging power is capped
  at 100 kW. The stepped vehicle accepts 110 kW up to 60%, 60 kW to 80%
  and 30 kW thereafter. Charging time sums energy divided by effective
  power per band. A target already met adds no energy or queue time.
  Auxiliary consumption and charging losses are omitted.
- The [baseline](departures.js) takes the fastest supported path per leg.
  A reserve failure applies only to that path. The optional reserve study
  below examines alternatives. Missing inputs or unsupported paths produce an abstention.
  A window containing even one abstention or infeasible case has no
  overall arrival range. Individual outcomes retain their reasons.

Run `node departures.js` here for the private JSON replay. Times use seconds
from midnight on the departure day, with elapsed times relative to the
original departure. Run `node check-departures.js` for charge-band, unknown,
closure, weather, reserve, 324 independent timing and 64 Karlsruhe checks.
Use `node check-journey.js` to recheck the original solver. With the Chrome
and Playwright setup described above, `node check-departures-browser.cjs`
checks four widths, the controls and recovery from an unknown queue.
Two optional JPEG paths capture the desktop and phone layouts.

## Second study · A3 · When does the fastest stop miss the deadline?

Open [Drei Ladestopps im Vergleich](failures.html) offline. Compare a fixed
choice of charging stop across different assumptions. Depart on Monday at
21:48, aiming to reach node 6256 by 22:01 from node 2644. **Sperrung**
closes OSM way 4818690 (Kaiserallee) for the entire trip. **Warten bei A**
adds two minutes only at A. Both changes are hypothetical.

| Stop | Rule in the eight cases | Node | Power | Reference | Closure alone | Latest | Missed |
| --- | --- | ---: | ---: | --- | --- | --- | ---: |
| A | Nearest | 324 | 140 kW | 22:00:03 | 22:00:06 | 22:02:06 | 4/8 |
| B | Fastest | 2713 | 150 kW | 21:59:37 | 22:01:25 | 22:03:25 | 6/8 |
| C | Robust | 5026 | 150 kW | 22:00:33 | 22:00:58 | 22:00:58 | 0/8 |

- **B vs C.** With open roads and no queue, B saves 55.69 s. Closing the
  road adds 101.40 s to B's first leg and 6.76 s of charging for the
  extra energy used. B arrives 24.98 s late. C's second leg crosses the
  22:00 speed change on section 4579 and arrives with 2.05 s to spare.
- **A vs C.** A saves 29.97 s in the reference case. Adding two minutes
  of waiting at A alone leaves A 62.54 s late and C 27.49 s early.
- **Challenge the assumption about C.** Select **Auch bei C ist Warten
  möglich** to add eight further cases where C also has a two-minute
  queue. The original eight remain. The robust choice switches to A,
  whose latest arrival is 22:02:06. All three options miss the 22:01
  deadline in at least one case. Changing the deadline scores the same
  choices again.

The first eight cases cross the closure with independent zero or two
minute waits at A and B. These counts describe the selected cases and
give no probabilities. Nearest minimizes straight-line distance from
the start to the road node. Fastest minimizes reference arrival. Robust
minimizes the latest arrival over the selected cases. Exact ties keep
A, B, C order. A paired failure requires an earlier reference arrival
than the robust option, both initially on time, then a late arrival in
a case where the robust option is on time. Compare unrounded times and
accept arrival exactly at the deadline. The display rounds independently.

Only the dock is fixed. A2 recalculates both road paths assuming knowledge
of each case. Each invented connector takes 30 s over 80 m each way. The
60 kWh battery starts at 30 kWh, charges to 48 kWh with a flat 150 kW
vehicle limit and retains the A2 reserve and consumption assumptions.
No entrance is verified. This is a deliberately constructed counterexample,
unsuitable for navigation or estimates of real reliability.

Run `node failures.js` for the scenarios, road section IDs, times and
paired changes. `node check-failures.js` compares 48 simulations against
graphs with the closed way removed, checks 66 deadline boundaries and
requires abstention for incomplete comparisons. Run the A2 checks above
for the solver and offline browser. Two additional optional JPEG paths
to `check-departures-browser.cjs` capture the A3 desktop and phone layouts.

### A3/A5 · Is there time to ask B for a new queue estimate?

Run `node queue-call.js --bericht` for six German examples or `--json`
for unrounded times and road sections.
Try `node queue-call.js --probe offen 24 60`, then add `33` as a fourth
argument. Inputs are road status
(`offen`, `gesperrt`, `unklar`), time spent at the origin before a reply or
timeout, B's new upper queue bound if it replies and optionally A's bound
(default 120). Use integer seconds from 0 to 120.

Keep the A3 roads, connectors, charge target and deadline above. The
observations are invented. At 21:48, A and C have fresh reports. C has
no queue. B's zero-wait report is 776 s old. B would save 55.69 s over C
on the open reference drive but even the fastest approach and connector
leave the report 900.9968 s old at the dock. Apply A5's illustrative
900 s age limit there. Only a new observation at reply time restores B.
A missing road report excludes way 4818690 on both legs just like a
closure. Each road state stays fixed throughout the trip.

| Road | Time spent | Bounds for A / B | Leave now | Reply | Silence |
| --- | ---: | ---: | --- | --- | --- |
| Open | 23 s | 120 / 59 s | C | B | C |
| Open | 23 s | 120 / 60 s | C | C | C |
| Open | 24 s | 120 / 59 s | C | B | None |
| Open | 24 s | 120 / 60 s | C | None | None |
| Open | 24 s | 33 / 60 s | C | A | A |
| Unknown | 2 s | 120 / 0 s | C | None | None |

Shifting C's original arrival by 24 s suggests 3.492 s to spare. Instead
the 22:00 limit moves from section 4581 to section 4578. Even the
replanned path is 0.724 s late. A verified 33 s upper bound at A would
preserve a fallback with 0.463 s to spare. At 34 s that fallback fails.
The printed queue limits describe evidence one would need. They never
replace the reports used to select a stop.

Each branch chooses the earliest worst arrival by 22:01 among current
options, with A3 tie order. The approach is fixed before the wait becomes
known. The second leg is recalculated at departure from the dock. The
FIFO road model makes the upper queue endpoint the worst case. Waiting
is covered only when both reply and timeout have a choice. These results
assume trustworthy bounds through dock entry, including zero at C. This
is a private stop selection exercise, separate from W3's fleet contract
and A5's stricter two-option ranking. No actual charger or entrance is
established.

`node check-queue-call.js` sweeps all departure delays and the 24 s
open-road B bounds. Selected cases independently replay raw directed
sections at one-second resolution, check the two original A3 outbound
alternatives at the new times and enumerate every whole-second queue to
check the calculated limits. The comparison covers those paths only.

### A3/A5 · Which caller can afford to wait?

Run these German examples from this directory. The two deadline arguments
are seconds after 22:00, so `59 60` means 22:00:59 and 22:01:00.

```sh
node queue-pair.js --probe offen 23 6 59 60
node queue-pair.js --probe offen 23 6 59 60 33
node queue-pair.js --probe offen 23 6 59 60 29
node queue-pair.js --fenster offen 6 59 60
```

The pair uses two separate copies of the previous A3 trip, each starting
at 21:48. They share the assumptions and never compete for the same dock.
After the road state come the delay at the origin, the new B queue bound,
both deadlines and optionally the A queue bound (default 120). Use integer
seconds from 0 to 120. `--fenster` omits the delay and scans all 121 values.
`--bericht` prints seven examples. `--json` includes the alternatives,
discard reasons and all four assignments of fresh replies.

Before learning which answer will arrive, choose **S** for immediate
departure or **W** for waiting. In `WS` only the first caller waits.
A response intended for someone who already left cannot be passed on.
A waiting caller either receives fresh B evidence at the specified time
or takes the timeout branch. As above, each branch picks the stop with
the earliest upper arrival bound, using A, B, C order for ties. Recheck
each deadline against the actual modeled bounds. For example, C after
24 seconds misses 22:01 but meets 22:01:01. A late best bound remains
in the comparison with `selected: null`. Expired B never qualifies.

**Exactly one fresh reply, recipient unknown.** Keep B's new bound at
6 s. Here `WW` means both callers wait. Each margin uses the worst
assignment for that caller. The combined gain uses a single assignment.

| Delay | A bound | WW margin 1 | WW margin 2 | Worst combined gain | Best with both deadlines |
| ---: | ---: | ---: | ---: | ---: | --- |
| 22 s | 120 s | +1.609 s | +2.609 s | +2.807 s | WW |
| 23 s | 120 s | −0.057 s | +0.943 s | +0.141 s | SS |
| 23 s | 33 s | +0.463 s | +1.463 s | +0.661 s | WW |
| 23 s | 34 s | −0.057 s | +0.943 s | +0.141 s | SS |
| 23 s | 29 s | +4.463 s | +5.463 s | −55.281 s | SS |

At 23 seconds in the second row, reply to caller 2 and caller 1 misses
the deadline by 57 ms. Reversing the recipient keeps both on time with
the **same** combined gain. If the recipient is known in advance, only
that caller has to wait. If silence for both is possible, immediate
departure protects both deadlines here.

**A change in bounds can overstate a benefit.** In the last row,
immediate A might have no queue. Comparing just the two latest arrivals
suggests a combined gain of 2.719 s. Instead, compare against the earliest
realization of each chosen immediate trip. A later departure may face
the full queue. Repeating the very same stop at the same time uses the
same realization. This accounts for a possible 58 s swing across two trips.

`bestTotal` maximizes the minimum combined gain among policies meeting
**both** deadlines for every allowed assignment. `bestNoLater` also
requires no individual loss. Ties use SS, SW, WS, WW order. A null result
means no policy qualifies. In the first four rows `bestNoLater` chooses
SS. For the default A bound, both waiting improves the sum through 23 s,
keeps both deadlines with that gain through 22 s and protects both
individual arrival times only at zero delay.

`node check-queue-pair.js` replays the A2 solver directly and enumerates
joint queue endpoints and reply assignments. The schedules are hypothetical.
A commercial admission, quota balance or old receipt alone provides no
fresh route evidence. No service is contacted or real trip advised.

### A3/A5 · Two cars, one plug per site

[Compare the four reply assignments](queue-shared.js) before committing
either car to a site. In this experiment both cars leave together, either
immediately or after the same wait at the origin. Vehicles, starting
charge and routes to any given site are identical. If both choose B,
they reach the dock together. Each needs its own fresh B observation.
The queue estimate covers work already there. It excludes both new cars.

```sh
node queue-shared.js --probe offen 23 6 59 60
node queue-shared.js --probe offen 23 6 59 60 33
node queue-shared.js --nur-b offen 23 6 59 445
node queue-shared.js --json
node check-queue-shared.js
```

The arguments follow the earlier pair exercise. Deadlines now allow
0–900 seconds after 22:00 to accommodate a second charge. Waits and
external queue bounds remain whole seconds from 0 to 120. `--nur-b`
makes A and C unavailable and omits the final A bound. `--bericht`
prints the seven examples in German. BC assigns B to car 1 and C to car 2.

**Open road, deadlines 59 and 60, external queue bounds 120 / 6 / 0.**
With independent plugs immediate CC works. With one plug per site it
fails, even though C starts empty. For a common departure after waiting,
the table shows choices that cover both possible service orders.

| Wait | Only 1 hears from B | Only 2 | Both | Neither |
| ---: | --- | --- | --- | --- |
| 22 s | BC | CB | BC | None |
| 23 s | BC | None | BC | None |
| 24 s | None | None | None | None |

At 23 seconds two independent B plugs would put both arrivals at
22:00:05.818 or earlier. One plug pushes the second upper arrival to
22:07:24.535. C offers 22:00:59.057, just too late for car 1. Now
tighten A's external bound to 33 seconds. Immediate AC covers both
deadlines. If exactly one answer is assured, waiting and assigning B to
its recipient reduces the worst sum of arrival times by 3.690 seconds.
But A might have been empty at the earlier arrival and occupied for
33 seconds at the later one. With a six-second queue at B, the same
decision can lose 29.310 seconds in total. With A's bound at 34 seconds,
waiting can miss a deadline and the model selects immediate AC.

**Outage at A and C.** With both reports at 23 seconds and deadlines
59 and 445, BB works only when car 1 charges first. Without a trusted
order the desk declines. Tighten the second deadline to 444 and neither
order works. At 445 for both, either order works through 23 seconds of
delay, then fails at 24 seconds.

The plug is occupied only during charging. Each car uses its own access
and exit legs. No interruption, setup time, overtaking or further arrivals
are modeled. The external queue clears once. The second car waits through
the first charge and replans the road leg from its own release time.
Immediate C illustrates why this matters. Charging takes 442.332 seconds
but the changed road clock and route separate arrivals by 453.828 seconds.
The queue upper endpoint remains worst under the FIFO road model.

Each JSON case excludes B for callers without evidence and retains all
other pairs. `independent` uses separate plugs, `ifFirst` and `ifSecond`
assume a known priority, and `shared` requires both orders. The desk
minimizes the worst sum across actual orders after checking each deadline.
Alphabetical pair order breaks ties. Before the inquiry, `decisions`
compares immediate departure with waiting under each set of possible
replies. Assignments may adapt to the replies. Ties favor leaving now
and null means neither strategy covers both deadlines.

The [check](check-queue-shared.js) schedules each plug independently,
replays directed sections with the one-second reference, and also tries
the original A3 exits. This checks these routes only. Commercial receipts
establish neither the synthetic observations nor an actual reservation.

### A3/A5 · When clearing the queue earlier hurts the second car

[Stagger the departures](queue-stagger.js) and change only car 2's
initial charge from 30 to 39 kWh. Both still charge to 48 kWh. Enter
road status, inquiry delay, signed gap, B backlog bound, two deadlines
in seconds after 22:00 and optionally A's bound. A positive gap means
car 2 leaves later. A negative gap means car 1 leaves later. The first
departure is at 21:48, plus the inquiry delay if both wait for replies.

```sh
node queue-stagger.js --nur-b offen 23 6 6 229 60
node queue-stagger.js --nur-b offen 23 -7 6 229 60
node queue-stagger.js --probe offen 23 6 6 59 60 33
node queue-stagger.js --bericht
node queue-stagger.js --json
node check-queue-stagger.js
```

As above, `--nur-b` removes A and C, the other numeric limits still
apply and the gap ranges from −120 to +120 whole seconds. A and C have
standing observations from 21:48. New individual B replies are observed
at the end of the inquiry. Each observation must still be valid when
its car reaches the dock. A reply is evidence about modeled external
work only. The integer backlog at each used site runs from zero to
its bound, measured when the first assigned car reaches that dock.
Each site has one plug. Once free, it serves a waiting car immediately
until completion. Arriving exactly at clearance counts as waiting.
On a split each site has its own backlog.

**Only B available, both replies at 23 s, car 2 six seconds behind.**
At B the charges take 438.71712 and 222.71712 seconds respectively.
Under shortest-service priority, a one-second drop in backlog changes
which vehicle gets served first.

| Work left when car 1 docks | First | Margin for car 1 | Margin for car 2 |
| ---: | ---: | ---: | ---: |
| 6 s | 2 | +0.465 s | +270.182 s |
| 5 s | 1 | +224.182 s | −167.535 s |

The six-second endpoint alone would accept both deadlines. Car 2
cannot interrupt a charge that started a second before it arrived.
Move car 2 earlier to see which rules cover both deadlines across the
whole interval. These are the latest feasible signed gaps within the
tested range, with all earlier gaps feasible.

| Rule | Last gap | Interpretation |
| --- | ---: | --- |
| `unknown` | −7 s | Either present car may go first |
| `fifo` | −1 s | Earliest arrival first, either order on a tie |
| `short` | 0 s | Shorter charge first among those present |
| `upperOnly` | +6 s | Deliberately unsafe shortcut for `short` using just the upper endpoint |

**Why the small list of orders works.** The solver confirms identical
approach times on these routes, so the dock gap equals the start gap.
Before the later car arrives, the earlier one must go first. At and
after that boundary the applicable policy decides. Within a fixed
order both releases are nondecreasing in backlog. FIFO travel times
therefore make the latest backlog for each possible order sufficient.
When the order flips, the last integer before the flip also matters.
The JSON retains each needed witness in `worlds` and recomputes the
exit from each release. Fractional backlogs, new arrivals, idle holds
and preemption would require a new analysis.

**All three sites open, deadlines 59 and 60, A bound 33 s.** With
both replies assured, the minimum worst sum favors waiting for BA
over immediate CA by 3.69008 seconds. Car 1's latest arrival improves
by 26.69008 seconds while car 2's worsens by 23 seconds. The
`protection` comparison searches every assignment again with the
immediate plan's two personal upper arrivals as extra constraints.
Here it keeps CA. With an A bound of 64 s it still favors leaving now.
At 65 s it allows waiting for BC. These comparisons concern upper
arrivals. They cannot establish a saving on every realized trip.
A sum uses a single feasible order, even when the personal maxima
occur in different orders.

The [check](check-queue-stagger.js) enumerates integer backlog and
order combinations for selected open, closed and unknown road cases,
replays reported roads with the one-second reference and sweeps all
241 signed gaps in the B example. Synthetic stops only. No live
queue, commercial delivery, map entrance or reservation is verified.

## Second study · A4 · An independent routing comparison

Run `node check-reference.js` here first. The [small-network reference](path-reference.js)
reads the edge records directly, visits every simple directed path and
integrates distance one second at a time, retaining fractional entry and
exit times. The supported rules change on integer seconds. Positive speeds
and a common clock imply FIFO, so removing a cycle cannot delay arrival.
Comparisons include reachability, minimum time (tolerance 0.1 microsecond),
the winning section sequence and distance. Any tied optimum qualifies.
This intentionally exponential check is limited to nine nodes and 24 edges.

The six-node fixture exercises midnight from Friday and Sunday, both
overnight boundaries, weather changes, a directional override, omitted
speeds, parallel edges and closures. Of 6,912 queries, 2,400 have no path
and 416 have tied optima. The production-style time solver and the reference
agree, but fastest travel still need not preserve charge. In the separate
reserve example a 48 s path leaves 3.95 kWh at the dock. A 72 s path leaves
4.07 kWh. With a 4 kWh minimum, closing the fast path lets the simulation
finish in 199.7 s. Both the vehicle and its connection are hypothetical.

Then run `node check-holdouts.js` for JSON including the file hashes and
all selected nodes. These new queries use existing regional snapshots.
The selection rule was fixed before running them. It excludes the eight
prior example endpoints and ranks source row numbers by a deterministic
digest within four strata. Four seeds per stratum grow to at most eight
nodes each using incident edges in file order. All ordered pairs within
each induced graph run under five local departure clocks, offsets of 0
and 4.25 s and both states of a simulated closure of the seed way.
Days have 86,400 seconds, Monday is day zero and daylight saving is absent.

- Freiburg retains the September 2026 German directions and supported
  conditions. Missing speeds and split intervals exclude a direction.
  The 17,200 local queries agree, including 11,960 unreachable results.
  Windows overlap and omit roads beyond their boundaries. These outcomes
  measure solver agreement, not citywide connectivity.
- Basel is a negative control. All 379 Swiss records lack direction and
  condition evidence, 30 also lack a speed, and the snapshot date is
  unknown. Even with a numeric tag the inventory supplies no route time.
  Both adapters reject the opposite schema. Neither borrows rules across
  the border. Source attribution and limitations are in the regional section above.

### A4/A5 · Withdrawing advice after the last turn

Run the [German trip replay](freiburg-return.js) in this directory.

```sh
node freiburg-return.js --bericht
node freiburg-return.js --bericht 102639600
node freiburg-return.js --bericht 102639600 1792801
node check-freiburg-return.js
```

This revisits Freiburg window 759 **after** examining the holdouts. It
has two approaches to node 562 with the same street name, Kronenstraße.
Only their final ways get synthetic status updates. All other sections
retain the strict model. The departure clock is Monday 21:59:57, dry.
Every number on the command line is an integer microsecond offset from
departure. The first sets the inclusive end of the renewed confirmation
for A, the second the receipt of the initial withdrawal for A.

- At 24.9 m the withdrawal arrives at the turn, 1.792800 s after departure.
  Replaying an older confirmation at that instant changes nothing.
  The model replaces A with B. Arrival shifts from 5.5488 to 6.4128 s.
- At 47.4 m, B loses support and A gets a new confirmation. The eight-node
  window has no path back to A. From the same node the 890-node extract
  does, with 48 sections and another 1,379.3 m. Starting over would conceal
  that cost. The default confirmation ends one microsecond before arrival.
  The model retains the traveled prefix and removes the proposal and time.
  The second command covers the exact finish at 102.639600 s.
- In the third command the first withdrawal arrives one microsecond after
  the turn. The model has entered A's last section. The estimate disappears
  during that section. There is no intervening node at which to switch to B.

Use `--json` in place of `--bericht` for the messages, checkpoint comparisons
and last `decision`. Local and regional section numbers index their respective
graphs. Only the regional model advances the prefix. Issue times order
complete per-way reports. Conflicting latest reports withhold that option.
All arrivals at a node are considered together. Loss of support between
nodes cancels the estimate until a new comparison. The exercise ends with
the comparison at 398 or on the final direct section. It never simulates
driving the return loop. A withdrawal says nothing about a physical closure.

The two ways are the only incoming arcs at the goal. The earliest path via
each suffices because the evidence must cover its finish. The [check](check-freiburg-return.js)
enumerates local paths independently. On the larger graph it computes a
lower bound by relaxing even unsupported conditions at the fastest tagged
or base speed. Raw unconditional directed paths attain that bound exactly
in integer microseconds for all six node and approach pairs. Tests cover
72 timing pairs in two delivery representations plus missing and conflicting
records. The snapshot lacks turn restrictions and live traffic. These
precise thresholds describe the synthetic replay alone.

### A4/A5 · How long can a caller wait for a new answer?

The [decision replay](freiburg-buffer.js) starts after the same 24.9 m
prefix at 1.792800 s. Compare choosing immediately with a preselected
later decision in an imaginary waiting area. There is no evidence of a
real waiting place or charger. Run these offline in this directory.

```sh
node freiburg-buffer.js --bericht
node freiburg-buffer.js --bericht 831200 4244000
node freiburg-buffer.js --bericht 831201 4244000
node freiburg-buffer.js --luecke
node freiburg-buffer.js --luecke 4100000
node check-freiburg-return.js
node check-freiburg-buffer.js
```

The optional numbers after `--bericht` or `--json` give the delay of the
new A reply, decision time at 397 and target arrival, in integer
microseconds. The latter two count from the original departure. The
first decision loses A and chooses B. At 398 the withdrawal of B and
the long loop back to A remove the eight-second option. Waiting until
3.412800 s at 397 instead yields direct A at 7.168800 s when the reply
arrives without delay. A delay of 831,200 µs leaves exactly one possible
release instant. Another microsecond eliminates it.

In `--luecke` the replacement loses support at 4 s. An identical end time
returns at 4.1 s. The interrupted estimate stays withdrawn. A caller who
chose 4.1 s for a fresh comparison at 397 can use the replacement.
The model permits one more comparison at 398 after taking B. A loss
between nodes clears the estimate until that comparison. After the last
choice even a loss at the finish counts. This checks support for the
committed suffix, without modeling more turns or a physical stop.

For a separate private, synthetic comparison, pipe one JSON object into
`node freiburg-buffer.js --stdin`. Use exactly `synthetic: true`, `events`,
`releaseUs` (1,792,800–17,928,000) and `deadlineUs`. Each of up to 32
complete notices specifies `entrance` (A or B), `issuedUs`, `receivedUs`,
`state` (open or withheld) and `throughUs` (inclusive end or null when
withheld). Times use the same integer clock up to 180 seconds. Only the
latest received issue for that entrance counts. Equal-issue disagreement
withholds the option. The model assumes a trusted source and clock.
Silence cannot reveal a withdrawal that never arrived. There is no API,
permission check, accounting event or evidence of real availability here.

The two decisions use only observations available at each step. The
separate `surviving` list looks back over the **entire** event history.
It lists inclusive release intervals with uninterrupted guidance and a
supported finish by the deadline. The certified constant-speed paths
make each node and finish time a fixed offset from release. Between
shifted message, expiry and target boundaries all relevant comparisons
are constant. The [checks](check-freiburg-buffer.js) compare every interval
against a separate formula for 2,408 histories and exercise 60 adjacent
release times with two changes of preferred entrance.

### A4/A5 · Reopen a dispatch sheet after an interruption

The [dispatch sheet](freiburg-dispatch.js) keeps the job, deadline and
last observed revision number per entrance. It never saves an instruction,
arrival estimate, response body or charge. Keep this synthetic file private.
The revision numbers themselves reveal timing. Each named example supplies
a separate, simulated update. Reopening without one defaults to offline.

```sh
umask 077
sheet=$(mktemp)
node freiburg-dispatch.js --save > "$sheet"
node freiburg-dispatch.js --open < "$sheet"
node freiburg-dispatch.js --open luecke < "$sheet"
node freiburg-dispatch.js --open widerruf < "$sheet"
node freiburg-dispatch.js --open neu < "$sheet"
node freiburg-dispatch.js --save 9 | node freiburg-dispatch.js --open wechsel
node check-freiburg-dispatch.js
```

The caller is still at 397. At 3.9 s (`luecke`) the current revision
has changed but the old positive response is the only one available.
The old time is withheld immediately. The withdrawal itself arrives at
4.2 s alongside a replay of the older response. That leaves no proposal
in `widerruf`. In `neu` the replacement issued at 4 s arrived at 4.1 s,
so both delayed messages are already obsolete. Choosing A at 4.244 s
gives exactly 8 s. Try `genau` and `spaet` for delivery at the decision
and one microsecond later. Try `alt` for an old cache, `kurz` for a
short horizon and `streit` for conflicting copies of the latest issue.
Only the separate nine-second job accepts `wechsel`, where B receives
new evidence and finishes at 8.864 s while A remains withdrawn.

For the private comparison, `create()(query, savedText)` accepts the
previous buffer input plus a separate trusted `witness`. This is null
offline, otherwise `{atUs, A, B}` gives the observation time and latest
issue times **including withdrawals**. The clock must match this decision.
For each entrance independently, the issue must reach the saved floor,
equal the latest received issue, and have unambiguous coverage through
arrival. Reordering and repeating older receipts cannot revive an earlier
choice. Only the current proposal is returned. The [checks](check-freiburg-dispatch.js)
compare 1,320 schedules against direct travel times and replay every prefix
with reversed, doubled messages. The earlier journey replay covers what
happens after a choice. Fees provide no evidence for either entrance.

This assumes one authoritative history per entrance, unique issue times,
a common trusted clock and a separately retained current observation.
The canonical file check detects format drift only. If all observations
roll back together and are falsely stamped current, the caller cannot
detect an unseen revocation. No actual service, billing or navigation.

### A3/A5 · Two dispatchers, one departure

Try the [shift exercise](freiburg-shift.js) after reopening a sheet.
The callers are north and south. Both see the same saved job and remain
at fork 397 until the register records a departure. No trip is operated.

```sh
node freiburg-shift.js --bericht
node freiburg-shift.js --json
node check-freiburg-shift.js
```

A driver change retires outstanding claims, even on a return to driver 1.
The issue number changes at 3.9 s. The withdrawal itself arrives at 4.2 s,
after a replacement received at 4.1 s. Direct A still reaches the 8 s
deadline from a release at 4.244 s. North records it once. South cannot
release another vehicle even if the acknowledgement to north was lost.

Two independent alternative jobs lose A again at 4.244 s. The first
attempt fails before the notice arrives. B becomes usable one microsecond
later. Its two sections take 4.62 s, so the first possible arrival is
8.864001 s. The eight-second job misses. The nine-second job can release
B as late as 4.38 s. Both the deadline and the stated horizon include
equality. The [checks](check-freiburg-shift.js) compare both dispatcher
orders against separate windows over 2,176 pairs of attempts. In 754
pairs each attempt alone would qualify. Exactly one succeeds in each.
In another 448 pairs the second caller can go after the first is refused.

For independent exercises, call `create()` once and use its returned
factory once per job with a fixed deadline in microseconds (default
8,000,000). Share that register across both desks. Use `prepare(team)`
with `north` or `south` and optionally the original saved sheet. The
private attempt travels with that assignment. `assign(1)` and `assign(2)`
make a new assignment. Pass the original attempt to
`depart(team, ticket, observation)` with a trusted current dispatch input
as defined above. A callback returning this observation can model a
competing action during the read. The register checks the assignment
and intervening reads again before recording the result. A failed
attempt consumes its ticket. A later one still needs its own observation.
A disagreement about the same issue survives a retry. Another entrance
can qualify independently. `spent()` records a release even without a reply.

The job table, driver assignment, issue authority and clock are trusted.
A saved sheet alone cannot prove current authority. Two separate tables,
process loss or rollback can defeat the single-release guarantee. This
is a serial simulation with controlled interleavings. It establishes no
physical departure, route safety, delivery, reservation or fee.

### A3/A5 · Restart with an old desk copy

The [restart exercise](freiburg-restart.js) starts after the change to
driver 2. North and south have one attempt each for the same synthetic
job. The desk file may be restored from an earlier copy. The independent
SQLite register must stay current. Uses the built-in `node:sqlite`
module (tested on Node 23.10, which prints an experimental warning).

```sh
node freiburg-restart.js --bericht
node freiburg-restart.js --json
node check-freiburg-restart.js
```

Each attempt opens the register, acquires the write lock and checks the
desk file against the job and its recorded prefixes. A release consumes
the job before a reply can leave. A missing reply gives no route or ETA.
A retry after a refused first attempt reconstructs the earlier checks
from their times and the fixed event schedule. It samples the clock under
the lock and compares both entrances again. An observed withdrawal
changes the trusted issue 300 ms before the notice arrives.

Try `replay({atUs:4099999,secondUs:4244000})` in the module. The correction
is missing at the first check. On restart A just meets 8 s. Another
microsecond misses. For B use
`replay({withdrawUs:4244000,reserveUs:4244001,deadlineUs:9000000,secondUs:4380000})`.
One more microsecond would exceed both the target and the evidence
horizon, so the model reports insufficient evidence first. The default
first operator is `north`. Use `first:'south'` to reverse order, `lost:false`
for a confirmed first release, or `rollback:false` to keep the current
copy. The aggregate `released` count belongs to the test observer.

The [controls](check-freiburg-restart.js) compare 112 two-attempt runs
with independent windows from the frozen road lengths. Two separate
processes competing on one database release once. A process that commits
and exits without replying still consumes its claim. A failed insert
leaves no release. Restoring both records or trusting two unrelated
registers permits two departures. All files are disposable. The model
assumes a trusted local directory, register, operators and clock. The
recorded instant is the simulated decision time. No claim about power
loss, wall-clock commit time, vehicle movement, fees or navigation.

### After a lost reply · read the decision without retrying

Run `node freiburg-readback.js` for the German supervisor exercise or
`node freiburg-readback.js --json` for its cases. Three histories fork
from the same closed, empty register. Each saved page has exactly the
same bytes, including the job, deadline, driver and one attempt by North.

| First check | Register at inspection | Why |
| --- | --- | --- |
| 4.099999 s | Open | The correction is still in transit. |
| 4.244000 s | Spent | Arrival exactly at the target was accepted. |
| 4.244001 s | Open | The target was missed by one microsecond. |

Use `recover(file,copy)` from [the reader](freiburg-readback.js) with
the trusted local register path and the saved string. For a retained
synthetic job, `node freiburg-readback.js --lesen authority.db < desk.json`
reads that exact sheet without extra whitespace. The program reads one
committed SQLite snapshot, checks the prefix and verifies each reason
against the fixed timing rules. It returns only `state`, `last` and
`stale`. The latter flags an incomplete team list. An earlier release
remains the last recorded decision even if another team was turned
away. The reader never submits a claim, requests a fresh comparison or
returns an entrance or ETA. A concurrent change can supersede a reading
immediately. Open means no release was recorded at that instant. It
does not imply a remaining claim, a feasible trip or permission to act.

A missing register, inconsistent history or incompatible copy stops
the check. An older register that still agrees with the copy can pass.
After joint rewind a previous release can even appear unattempted.
Retain the register independently and stop for review if its currency
is uncertain. A recorded release does not establish physical travel.

For comparison, `replay(options)` runs the two original attempts and
reads after each. With `rollback:true` each read uses the original
empty sheet. Otherwise it uses the newly saved sheet. The reply itself
is ignored whether lost or received. Try a batch of 1–256 jobs with
`printf '%s' '[{},{"atUs":4099999,"secondUs":4244001}]' | node freiburg-readback.js --stdin`.
Run `node check-freiburg-readback.js` for the paired cases, concurrent
read, unchanged database bytes, invalid evidence and joint rewind.

### A3/A5 · Compare the driver's record with a restored register

Run `node freiburg-receipt.js` for the German supervisor exercise,
`node freiburg-receipt.js --json` for the seven histories, or
`node check-freiburg-receipt.js` for the independent controls.

North's reply is lost. A copy showing one attempt by North looks
identical whether it came from an on-time release at 4.244000 s or a
miss at 4.244001 s. In two other histories South receives the same
decision at the same instant, but North's earlier failed checks differ
by one microsecond. Both decisions must be accounted for on reopening.

Each row of `checks` selects one active register. Each column selects
a separately retained driver's book. All seven jobs fork from the same
pre-claim copy. Of 49 pairs, 25 match on the team list alone. Only seven
agree on the independently retained record. Even a twin check at the
same clock reading receives a different edition. A missing or mismatched
book leaves the result unknown and blocks another attempt.

The [fixture](freiburg-receipt.js) creates both files with `setup(folder)`.
Pass its `driver` path as the fifth argument to the existing `attempt`.
Enrolled jobs refuse the earlier single-file writer and reader. Each
new decision adds a unique edition. The second file holds the job,
schedule and ordered decisions with their editions. Both files update
in one SQLite transaction with rollback journals on local disk. Keep
the retained file independent of the desk restoration.

For this synthetic fixture, `node freiburg-receipt.js --lesen authority.db driver.db < desk.json`
reads the exact saved string. It returns job state and each recorded
decision in North, South order. Null means no recorded decision for that
team. An unknown result withholds both. The check returns no route,
estimated arrival or new authorization.

A receipt here means that a model decision was recorded. It cannot
establish who received a reply or whether a driver departed. The files,
operators and clock are trusted. Rewinding both files together can still
hide the release and permit a second claim. No network, distributed
transaction, physical vehicle, power failure or real billing is modeled.

### A3/A5 · A cancellation arrives after the decision

The [Freiburg exercise](freiburg-cancel.js) discards both replies. The
desk reopens its empty sheet and compares the two independent records.
Run `node freiburg-cancel.js` for the German supervisor exercise,
`node freiburg-cancel.js --json` for the seven histories and
`node check-freiburg-cancel.js` for the recovery and concurrency checks.

| What the records show when the request arrives | Answer | Later departure attempt |
| --- | --- | --- |
| North was refused at 4.099999 s and South has yet to try | `cancelled` | Both teams are blocked, even at 4.244000 s. |
| North obtained a release at 4.244000 s | `too-late` | The job remains spent. |
| South has since tried, even if South also missed the deadline | `stale` | Neither record changes. Review both decisions together. |
| An independent check produced the same decision at the same instant | `conflict` | Stop and establish which edition was reviewed. |

With the [two-file fixture](freiburg-receipt.js), use
`review(file,driver,copy)` after a decision. A desk copy only identifies
the job. Review reads both current journals, pins the ordered decisions
with their editions and creates a fresh request ID. Keep the returned
string private and save it exactly before calling
`cancel(file,driver,copy,request)`. Its checksum detects accidental
mixing of a request ID and another review. The reviewer is trusted.

The first current request records its decision in the same transaction
as the update to the driver's book. Both journals keep the earlier
decisions. A byte-for-byte retry returns that first answer. A different
request ID for the same review conflicts. A genuine older prefix is
stale. A fresh review requires at least one decision and a job without
a recorded cancellation request. The earlier reader and writer reject
the updated register format. The current `inspect` also returns
`cancellation` once an answer has been recorded. Divergent journals
withhold the result and block both writes.

Four of the seven assignments close. Three remain spent. Neither a
missing reply nor an accepted cancellation proves that a person received
the message or a vehicle stopped. Rewinding both files together can hide
an accepted cancellation. If their currency is uncertain, stop for
independent review. The exercise issues no further route, sends no
message and carries no charge.

### A3/A5 · A new job after cancellation

Can the desk offer another job with the same driver and deadline?
Run `node freiburg-reissue.js --bericht` for the [German exercise](freiburg-reissue.js)
or `node freiburg-reissue.js --json` for the seven histories above.
Only cases 1, 3, 4 and 6 have a confirmed cancellation. In the other
three cases the first handoff still counts, so the desk refuses a
replacement.

Each replacement starts a separate simulation with the same timing
rules and its own time origin. Even when the first deadline has passed,
the second job can reach its own target at 8 s. North tries at exactly
4.244000 s and loses the reply. A delayed copy of the old request still
says `cancelled` on the original. The replacement rejects it as `stale`
both before the first attempt and after reopening. A fresh request on
the replacement comes back `too-late`. The new handoff stands.

For the private two-file fixture, keep one trusted directory per
original job. Save its original sheet and exact request separately.

- `retry(file,driver,copy,request)` in [the receipt module](freiburg-receipt.js)
  checks both records in a read-only transaction. It can recover a
  committed answer. It cannot register a pending cancellation.
- Only a separate operator action, `reissue(folder,original,request)`,
  can reserve a successor. It checks the original decision, reserves
  one private file by exclusive creation, creates the second pair of
  records and saves the binding to the new sheet. A second writer
  cannot claim that slot.
- After a lost reply use `reopen(folder,original,request)`. It checks
  both pairs against the saved binding. An interrupted creation, missing
  file or mismatched history calls for review. Keep the reservation in
  place even if it is empty.

Run `node check-freiburg-reissue.js` for crossed records, identical
decisions on different jobs, two competing writers, a lost reply in
another process and a briefly locked driver file. The existing five-second
SQLite wait now applies when attaching the driver book too.
These checks assume current private files on one local filesystem.
Copying or jointly rewinding the entire directory can still allow a
second release. No power-loss guarantee, actual trip or charge.

### A3/A5 · A new deadline after cancellation

Run `node freiburg-terms.js --bericht` for the [German exercise](freiburg-terms.js)
or `node freiburg-terms.js --json` for ten independent histories. The
original attempt at 4 s lacks a current answer and the desk cancels it.
Each new job starts its own clock. North tries first. South can try one
microsecond later only if the receipt shows the first attempt failed.

| Cases | What changes for the replacement | Result |
| --- | --- | --- |
| 1–3 | A would arrive at 8 s. The deadline is exact, 1 µs earlier or 1 µs later. | Only case 2 misses. |
| 4–5 | A is withdrawn at 4.244000 or 4.244001 s. There is no B. | The earlier withdrawal blocks both attempts. The later one allows North. |
| 6 | A is withdrawn at the first check. B becomes available 1 µs later. | South can use B. |
| 7–8 | B is already available when A is withdrawn. | B meets 8.864000 s exactly and misses 8.863999 s. |
| 9 | Both have support at North's check. | A arrives first. |
| 10 | Same events as case 6. North waits until 4.38 s. | B's evidence covers arrival at 9 s exactly. |

Use the [reissue module](freiburg-reissue.js) with the original sheet
and exact cancellation request. The operator calls
`approve(folder,original,request,terms)` after a confirmed cancellation.
Keep that private approval string separately. Supply all three fields
in `terms` as integer microseconds. Use explicit `null` for absent events.

```js
const terms = {deadlineUs:9000000,withdrawUs:4244000,reserveUs:4244001}
const approval = approve(folder,original,request,terms)
const params = [folder,original,request,terms,approval]
reissue(...params)
claim(...params,'north',()=>4244000)
const next = reopen(...params)
```

Only `reissue` occupies the shared slot. A competing old-style issue
with unchanged terms can still win that race. On restart use `reopen`
with the same inputs and check both records. For new attempts use
`claim` so all three fields are compared again under the write lock.
The ordinary desk sheet omits both event times. An `open` result can
mean both teams have already tried and neither obtained a release.

Run `node check-freiburg-terms.js` for 115 schedules checked against
road lengths and speeds, crossed approvals, altered event records, an
interrupted installation, a process exiting without its answer and three
writers competing for one slot. These synthetic checks assume the trusted
operator and current files above. Checksums cannot establish identity or
detect complete rollback. No navigation, actual dispatch or charge.

### A3/A5 · Who can still try after a lost reply?

Run `node freiburg-close.js --bericht` for the [German exercise](freiburg-close.js)
or `node freiburg-close.js --json` for its six histories. The supervisor
can close a replacement before the first attempt, after either failure
or after both failures. A release always stands, even when nobody saw
the reply.

| Case | What the supervisor reads | Remaining attempts | Cancellation |
| --- | --- | --- | --- |
| 1 | Open before North tries | North and South | Accepted |
| 2 | Open after A is withdrawn, B still pending | South | Accepted |
| 3 | South got B at 4.244001 s | None | Too late |
| 4 | Open after B misses the 8.864000 s deadline by 1 µs | None | Accepted |
| 5 | Open after two refusals without B | None | Accepted |
| 6 | North got A at 4.244000 s | None | Too late |

**„Offen“ bedeutet nur, dass noch keine Vergabe eingetragen ist.**
In Fall 4 und 5 haben beide Teams ihren Versuch verbraucht. Die Aufsicht
kann den Auftrag noch stornieren. Ein dritter Versuch ist ausgeschlossen.

For the approved replacement above, use
`const desk = require('./freiburg-receipt').successorDesk(...params)`.
Each `desk.read()` checks the original decision and binding, then reads
both successor records in one transaction. It returns the historical
`state`, team `outcomes` in North and South order, and `remaining` team
names. A remaining attempt can still fail the route checks. After an
answer to a cancellation it also returns `cancellation` and a null
`request`. Until then each read creates its own private request.

Save the exact `request` from the chosen review before explicitly calling
`desk.submit(saved)`. A new attempt makes that review `stale`. Crossed
requests and competing submissions with different IDs conflict. The
operator must check the current records again. On restart supply the
same five parameters. Use `desk.recover(saved)` for a read-only check.
It refuses an uncommitted request. Submitting the identical request
again returns the recorded answer. The new request includes the approval,
so it cannot double as an original request to issue another job.

Run `node check-freiburg-close.js` for process exits, interrupted writes,
competing claims, crossed reviews, reversed team order and restoring each
record separately. The original slot stays occupied. The exercise assumes
trusted current storage, including the original binding throughout each
operation. Rewinding both journals together can still hide a decision.
No actual dispatch, navigation or charge.

## Second study · A5 · Woladen handoff

Open [Wenn der Ladestopp ausfällt](woladen.html) from disk. Switch from
holiday operation to a central outage, then try simultaneous congestion,
a reporting gap and older data. Select an available row to inspect the two
strict road legs. The map shows the nominal path. A dashed amber segment
depicts the invented 80 m link. No entrance, station or live feed is used.

The [frozen inputs](fleet-samples.js) are four synthetic Woladen W3
`de-fleet-compare-v1` bodies from commit `1135a283db`. The client accepts
only these serialized shapes, including key order. All request 30 kWh with
a 180 kW vehicle. West, Mitte and Ost are aliases associated solely for this
test with nodes 324, 2713 and 5026. The W3 time allowance covers the round
trip on the link (60, 180 or 150 s each way) and the remaining wait. The
simulation adds that allowance once. The upper endpoint includes the
uncertainty penalty as extra waiting and reroutes the second leg.
The battery begins at 18 of 60 kWh, uses 200 Wh/km and retains 4 kWh.

The seven-day window ends at midnight in Berlin on Sunday 27 December 2026.
The synthetic clock advances from there. Age over 900 seconds at departure
or estimated dock entry excludes the option. This illustrative threshold
does not predict availability. Missing coverage or an upstream abstention
blocks a ranking. Otherwise the latest arrival for the winner must precede
the earliest arrival of every other eligible route, with at least two
comparable routes. At 00:01, Mitte wins with arrival 00:22:18–00:23:23.
An outage switches the result to Ost at 00:26:24. A 16-minute delay
withholds every route even without an outage.

Run `node fleet-routes.js` for JSON including all reasons and both
sets of road sections. Run `node check-fleet.js` for 80 comparisons,
including rerouting under closure and the last usable second. Optionally
pass the path to the trusted local Woladen `analysis/de_twin/fleet.py`
as the only argument to recheck the four response bodies on stdin.
`node check-fleet-browser.cjs` uses the existing Playwright setup to test
keyboard selection and all four scenarios at four widths. Its optional
argument names an existing external directory for two screenshots.

### A single disruption before departure

Run `node incident.js` here for the four updates in [incident.json](incident.json).
Use `node incident.js --stdin < incident.json` to replay the same schema.
Run `node check-incident.js` for every delivery order with duplicates, a
reopening, a stale observation, congestion and malformed input. Sequence
numbers start at one with a feed, without gaps. The clock never retreats.
Conflicting deliveries stop the replay. A shorter contiguous prefix can
only establish a decision up to that update.

Each event is a new planning decision before departure. The four W3
snapshots are alternative scenarios with one fixed observation cutoff.
Age is elapsed seconds from that cutoff. A bridge is a fictional role
for way 4818690. No bridge or road closure is claimed on the ground.
Mitte initially leads. Loss of reporting suspends the recommendation
and closing the road does not restore it. With an explicit outage at
150 seconds the new choice is Ost. Its nominal travel time is 1546.64 s.
An open-road control at exactly the same age with the same outage still
selects Ost and arrives 22.35 s sooner. The delay compares travel times
only when both choices match. Never subtract departure times from
different snapshots to estimate the causal effect of the closure.

### A5 follow-up · when the road and charger reports arrive separately

At second 524, carrying the last open-road report forward would send
the model to Mitte via fictional bridge way 4818690. The closure notice
is still in transit. With the closure known at the same second, Mitte
would be reached at age **900.4016 s**, beyond the 900 s evidence limit.
The complete comparison would select Ost. The delayed replay withholds
the choice until second 528. This is a synthetic failure case. It offers
no road or charging advice.

```sh
node incident-timing.js
node incident-timing.js --stdin < incident-timing.json
node check-incident-timing.js
```

[The portable input](incident-timing.json) separates the preannounced
issue schedule, actual message arrivals and decision times. All clocks
are integer seconds from the frozen W3 cutoff at midnight in Berlin.
An issue selects a scenario. It does not refresh the original observations.
[The replay](incident-timing.js) checks every departure independently,
including queries at which no message arrives. The earlier `incident.js`
command and its input format remain available unchanged.

- Each scheduled issue requires a complete road report and a complete
  feed report. At decision time, only messages already received count.
  A report arriving exactly then is visible. There is no assumed open road.
- The latest scheduled issue must be present on **both** channels. Even
  when both old reports agree, a missed issue suspends the decision.
  `discardedCarryForward` records a rejected comparison for diagnosis.
  While waiting for a pair, the replay returns no stop or alternatives.
- Repeating the same report keeps its first receipt time. Conflicts block
  a decision from the moment they become visible. A newer complete issue
  replaces earlier reports. Delayed older reports cannot reverse it.

| Second | Evidence and consequence |
| ---: | --- |
| 523–527 | The feed arrives before the closure. The old open road would still favor Mitte. |
| 528 | Both reports for issue 523 are present. Only Ost and West remain comparable. |
| 542–543 | With the bridge closed and an outage at Mitte, Ost reaches the dock at 899.7152 s, then 900.7152 s. West alone cannot support a ranking. |
| 550–562 | Reopening takes 12 s to arrive. At receipt, Ost is still eligible. |
| 563–566 | The feed is late. Carrying the old outage forward would select Ost at 564. The incoming report instead shows lost coverage. |
| 620–621 | A complete open-road pair restores Mitte. The old closure issued at 546 finally arrives at 621 and has no effect. |
| 625–626 | Mitte crosses from 899.9968 s to 900.9968 s without a new message. The model abstains. |

[The checks](check-incident-timing.js) replay every decision with future
messages removed. They also isolate the two road changes without later
updates. For a closure issued at 523, immediate arrival still permits a
Mitte detour. Delays of 1–19 s leave Ost, and 20–24 s leave no ranking.
For reopening at 550 with the outage unchanged, delivery by 564 permits
Ost. One more second removes it. At 564, replacing just the outage with
silence also removes the choice despite the eligible open-road path.

A separate calculation reads the pinned directed edges and relaxes them
repeatedly at 70,000 integer ticks per second. It applies the dry Sunday
night conditions and adds the fictional link time. It checks all four
Mitte and Ost dock boundaries without using the timed route solver. This
control covers only the short inbound window on this fixture. It does
not verify entrances, forecast future closures or model changes en route.
The paired schedule is an experimental assumption. Independent real feeds
would need their own evidence of completeness and compatible clocks.

### Can a slower approach still reach the dock in time?

Run `node check-reserve.js` here for a synthetic, offline comparison.
The [optional model](departures.js) exposes
`experiment(data).reserve(plan, dockBy)`. Pass the same fixed-target A2
plan and an inclusive elapsed time limit in seconds from departure to
dock entry, including the inbound connector. The default is 86,400 s.
For the expiry study the limit is 900 minus the age at departure.
The original `simulate`, pages and W3 incident replays retain the
fastest-per-leg baseline and their original assumptions.

In the A4 example the 48 s approach breaks reserve. Keeping the 72 s
approach reaches the dock at exactly 82 s with 4.07 kWh. The trip finishes
in 199.7 s with both roads open. A limit of 81.999 s withholds the result.
In a second case the later arrival retains enough energy to skip a
five-minute queue. Comparing just the first feasible approach would
miss the earlier finish.

The [search](journey.js) keeps multiple arrivals at each node. A path
can be discarded if another reaches the node no later over no more
metres. This relies on FIFO travel, constant consumption per metre, a
fixed charge target and a fixed queue paid only when charging. More
remaining charge cannot increase the wait or charging duration. For each
eligible arrival the second leg starts on its own clock after charging.
The chosen pair minimizes final arrival subject to both reserve checks.
Each leg allows up to 50,000 accepted labels in total and 64 active labels
at any node. Crossing either cap returns `search-limit` and no choice.

The [check](check-reserve.js) independently enumerates every simple path
pair on a small network and calculates the two charging bands separately.
It agrees on 1,728 cases including wet and night changes, fractional waits
and closures. Of 948 feasible cases, 183 recover a trip the baseline
deemed infeasible and six improve a modeled arrival.

The pinned Karlsruhe graph gives a deliberately narrow numerical test.
At Ost, 4.4303 kWh initially with a 4 kWh reserve and 80 m link leaves
2,071.5 m of road. A separate distance calculation in decimetres bounds
every approach using the fictional bridge at 2,072.5 m or more. The
2,070.6 m alternative reaches the dock at age 899.7152 s when starting
at 542. Starting at 543 loses it even with the bridge open. At 18 kWh
the original open-road boundary of 564 returns. At West under closure
the new search also retains a slower outbound path with 4.03408 kWh
remaining. These margins are invented arithmetic tests. They cannot
establish real battery range, access or navigation safety.

### Can the comparison still stand at the moment of departure?

```sh
node commitment.js
node commitment.js --stdin < commitment.json
node check-commitment.js
```

[The offline replay](commitment.js) joins the A4 reserve search to the
paired A5 reports. Each query is a new decision before departure. The
[example](commitment.json) starts at 4.430120 kWh and keeps 4 kWh in
reserve. At second 541 the closure report is still missing. At 542 it
arrives. The only qualifying approach to Ost reaches the invented dock
at exactly **899.715200 s** with exactly 4 kWh. At 543 that option expires
and West alone cannot establish a ranking. A complete new issue at 544
favors Mitte. Withdrawal of road evidence at 545 suspends the comparison
even when another complete issue arrives at 546. Each surviving
alternative reports its inbound road distance, dock charge and earliest
and latest arrival seconds from the cutoff in `arrivalS`.

- The existing issue and delivery rules apply. Clocks start at the frozen
  W3 cutoff. `roadThroughS` includes the given decision second. The road
  state at that second is held fixed for this hypothetical comparison.
  `feedThroughUs` must cover dock entry and can shorten the 900 s limit.
  `withdrawnAtS` records when withdrawal becomes visible, or null. It
  blocks that channel at that second and thereafter, including simultaneous
  arrivals. Earlier decisions remain in the synthetic history for review.
- `initialMilliWh` is an integer from zero through 30,000,000. The 60 kWh
  battery must have room for the full W3 addition of 30 kWh. Each approach
  uses its own arrival charge. A single power band makes the dwell time
  independent of approach distance for a given wait. Both wait endpoints
  must agree on the approach. A search limit blocks the ranking.
- At the inclusive dock boundary, adding the connector previously yielded
  357.71520000000007 s and wrongly discarded the exact 357.715200 s tie.
  The reserve comparison now allows four times machine epsilon scaled by
  duration. A one-microsecond reduction still excludes the approach.

[The independent check](check-commitment.js) bounds remaining distances
backwards on the pinned Karlsruhe edges, then walks every directed path
to Ost within 2,072.5 m. It uses integer decimetres and 70,000 ticks per
second. Only two paths fit. The faster one needs 4.430500 kWh and reaches
the dock in 335.368800 s. The shorter one needs 4.430120 kWh and takes
357.715200 s. Across 180 combinations of departure, closure, energy and
expiry, 57 retain Ost. Taking away one milliWh or one microsecond at the
double boundary removes it. Tests also compare the previous three CLI
outputs byte for byte.

These margins are arithmetic probes on fixed data. The road snapshot
cannot establish conditions en route. Neither the connectors, withdrawal
times, energy use nor station conditions describe actual driving.

### Does reaching the charge target avoid the queue?

In the synthetic dry Sunday case, leave at 21:50:30 with 8.160120 kWh,
keep 4 kWh in reserve and aim for 7.73 kWh at Ost. The shorter approach
uses exactly 0.430120 kWh including the invented link. Subtraction gave
7.729999999999999 kWh and triggered a five-minute wait for a rounding
residue. The model chose the faster, longer road and missed 22:00.
A4 now treats a positive shortfall of at most four times machine epsilon
scaled by starting charge as a tie. A5 still adds the full requested amount.

| Change to the exact case | Inbound road | Wait | Finish relative to 22:00 |
| --- | ---: | ---: | ---: |
| Dock validity through 355.094400 s | 2,070.6 m | 0 s | 1.264800 s early |
| One milliWh less initially | 2,072.5 m | 300 s | 291.681144 s late |
| Dock validity ends one microsecond earlier | 2,072.5 m | 300 s | 291.681120 s late |

Run `node check-target.js` here. [The independent calculation](check-target.js)
scans the pinned roads in integer decimetres and 210 million ticks per
second. It checks that the fastest approach with and without the bridge
also uses the least energy in each class, then computes the onward trip
at its own departure time. The 864 A4 comparisons include a second tie
on the longer approach, the closure, two queue settings and both speed
changes. Of 504 modeled outcomes, 108 cross 06:00 and 96 cross 22:00
inside a timed section. Another 24 A5 outage comparisons check the
fixed 30 kWh addition and expiry. The test assumes one power band and
the frozen Sunday conditions. These margins describe arithmetic in the
simulation and cannot establish actual arrival times.

### What if only one supplier withdraws permission?

The W3 response contains no permission history. A late reply can look
identical to a permitted one. This separate [offline exercise](source-clearance.js)
requires an explicit synthetic clearance for the feed issue, scenario,
energy request and supplier set. The original four-body client, its
900-second lifetime and its frozen replays are unchanged.

```sh
node source-clearance.js
node source-clearance.js --stdin < source-clearance.json
node check-source-clearance.js
```

[The example](source-clearance.json) compares fresh departure decisions
on the same Sunday at 18 kWh initial charge. All times are seconds from
the original W3 cutoff. Issuing another report never resets that clock.

| Second | Evidence and consequence for a 21 kWh request |
| ---: | --- |
| 74 | Both sources contribute. Mitte leads. |
| 75 | Permission for `sim:two` ends. The old comparison is withheld. |
| 76–78 | The replacement feed arrives at 78. Its clearance is still missing. |
| 79 | The reduced comparison is cleared. W3 abstains even though the road times alone would favor Mitte by 27.192 s. |
| 100 | Mitte lacks coverage. The reporting gap blocks a ranking. |
| 110 | A confirmed outage at Mitte allows comparison of the other two stops. Ost leads. |
| 564–565 | The same outage persists. Ost misses the dock deadline at 565. |
| 901 | The original observations have expired. All alternatives are withheld. |

The invented holiday week loses six measured hours at Mitte. Its
uncertainty rises from 65 to 129 seconds. For 21 kWh, Mitte can now take
1,029 seconds while Ost takes 990 before adding road travel. W3 withholds
the ranking. For a separately cleared 30 kWh request, 1,209 seconds
still precedes 1,260. Mitte remains eligible. The outage fixture uses
only `sim:one`, so losing `sim:two` leaves that observation intact.

- A withdrawal takes effect at its stated second. Loss of the reference
  or primary permission withholds every row. Without the second supplier,
  the issue must be at least as recent as the withdrawal and carry a
  matching `one-only` clearance. Conflicting clearances suspend that issue.
  Receipt time controls visibility. A later issue needs its own clearance.
- The [check](check-source-clearance.js) compares 320 modeled decisions
  with the earlier fastest-leg calculations and independent charging-time
  adjustments. Pass a trusted local Woladen `analysis/de_twin` directory
  as its only argument to check 16 projections and 16 missing-permission
  controls directly against W3. The reference run used `6c56a93325`.
- All clearances are invented assertions. Nothing authenticates them.
  Only the four synthetic scenarios and two energy requests are covered.
  This exercise makes no claim about actual provider rights, availability,
  road access or changes after departure.

### Can an earlier road comparison travel with the source clearance?

At second 524 the same synthetic holiday clearance for 21 kWh gives
Mitte on the open road and Ost after a closure. With an outage at Mitte,
**both** road states favor Ost. Reusing the open-road result would still
cross the closed section and understate travel time by 22.3464 seconds.
The [review](route-review.js) checks a saved calculation against a fresh
one, including the losing alternatives and both onward paths per stop.

```sh
node route-review.js --prepare < route-review.json
node check-route-review.js
```

Provide a JSON object with `request` and `reviewed` to
`node route-review.js --verify` on standard input. Supply the current
[request](route-review.json) independently and retain the full output
from `--prepare` as `reviewed`. The two commands use the same local model.
A changed decision context or result withholds all paths. A fresh review
can explain a missed reserve, an expired dock limit or an overlap while
source access remains valid. Verification never returns a stale explanation.
If the trip is still eligible, prepare a new comparison. The equality check
cannot authenticate a reviewer or establish the truth of either input.

- Use one decision second in the source replay. The first receipt of
  each report and clearance matters. Retransmissions and future messages
  cannot rewrite the review. An expired road report, a withdrawn source
  or a missing current issue leaves no route to carry forward.
- The road horizon includes departure. The feed horizon must
  include arrival at the invented dock. The charge, receipt clocks and
  horizons are part of the review even when the winner stays the same.
  The original 4 kWh reserve and 80 m fictional links still apply.
- Only node pairs 2644–6256, 5026–6256 and 5026–2644 are modeled. Starting
  at 5026 still requires both access legs for Ost. For 30 kWh from 5026
  to 6256 the nominal gap between Mitte and Ost is 88.4472 seconds. With
  65 seconds of uncertainty Mitte leads. With 129 seconds the road times
  overlap and the result is withheld despite a ranked source comparison.
- The [check](check-route-review.js) uses separate integer road scans at
  70,000 ticks per second for 192 dry Sunday holiday comparisons. Of these,
  114 have a distinct winner and 12 have overlapping road times. Separate
  controls shorten the dock horizon by one microsecond or reduce charge by
  one milliWh. Trips, conditions and permissions are hypothetical. The
  pinned Karlsruhe road graph stays fixed after departure. This is an
  offline consistency check only.

### Can an outage update arrive in time to keep two choices?

The [synthetic example](enroute-review.json) starts at second 564 with
4.430500 kWh and a 21 kWh request. Mitte leads the original holiday
comparison. A new road report arrives at second 570, an outage report
for Mitte at 575 and matching clearance at 580. Restarting at the origin
at 580 double counts the distance already covered and rules out Ost.

```sh
node enroute-review.js
node enroute-review.js --stdin < enroute-review.json
node check-enroute-review.js
```

The [comparison](enroute-review.js) samples hypothetical progress along
the original approach at successive junctions. It uses the first junction
with complete replacement evidence, then checks again after a stationary
pause. Permission, expiry and conflicts matter at both instants. Only
previously reviewed paths sharing every traveled section can compete.
An outage removes Mitte. At least two continuations and strictly separated
arrival intervals are required for a winner.

| Change from the example | Result with the same reviewed paths |
|---|---|
| None | At 580.3512 s, seven sections are complete. Ost leads West and reaches the synthetic dock at 900 s with 4 kWh. |
| Clearance at 581 s | Eight sections are complete. West has been passed. Ost alone remains unranked. |
| Pause of 631,201 µs | Ost misses the inclusive feed limit by 1 µs. West alone remains unranked. |
| Pause draws 1 mWh | Ost would reach the dock with 3,999,999 mWh, below reserve. |
| Clearance at 659 s | The last junction before the fictional Mitte connector has already passed. |

Supply a pause of 0–60 seconds in microseconds and its energy cost in
milliwatt-hours. The example deliberately assumes zero draw over 631,200 µs.
An unknown cost (`null`) withholds the comparison. The [check](check-enroute-review.js)
independently walks directed road sections with an integer clock. Across
85 clearance seconds and three pause durations it finds 12 ranked outcomes,
156 with only Ost, six with only West, 78 with neither and three with no
complete update before the connector.

With the example's fixed receipt times, only **one of 67 whole-second
departures** from 503 through 569 retains both choices. Start at 563 and
the vehicle would already have passed West. Start at 565 and Ost would
miss the feed limit. This observation requires knowing when clearance
actually arrived and cannot be used to select a departure in advance.

This exercise covers one update on the open, dry Sunday approach from
2644 toward Mitte, bound for 6256. Road eligibility applies through the
comparison and the original feed limit through dock entry. A changed road
or supplier basis requires separate review. There is no new path search,
continuous monitoring or assurance that the hypothetical prefix or pause
is safe or permitted. The 80 m links, charging conditions and energy
debits are invented. The boundary values describe simulation arithmetic
only. This supplies no navigation guidance.

### Can a late closure change the record of an earlier crossing?

At second 700 the latest report says the fictional bridge is open.
A delayed message received at that instant says it was closed from
second 658 until the reopening at 659. Both observations are consistent.
The [fixed Ost example](enroute-review.json) would occupy section 1989
from **657.640800 s to 659.628000 s** including the effect of the earlier
pause. One second of the 1.987200 s passage overlaps the reported closure.

```sh
node crossing-review.js
node crossing-review.js --stdin < crossing-review.json
node check-crossing-review.js
```

The [retrospective check](crossing-review.js) reconstructs the passage
from the pinned roads and the previous comparison. The [additional
reports](crossing-review.json) concern only the fictional bridge after
the pause. Times are integer microseconds since the same cutoff.

- `scheduleUs` lists all effective instants in strictly increasing order.
  Each begins a new state that ends at the next instant. The initial open
  state applies until the first change. The exercise assumes this schedule
  is complete and known independently of message receipt.
- A message takes effect at `issuedUs` and becomes visible at `receivedUs`.
  An earlier closure ending exactly at entry and a new one starting at
  exit both contribute zero. A missing or contradictory report touching
  the passage withholds the duration. Each span shows the first visible
  receipt time for each value in `firstReceiptUs`. Repeated observations
  in a different order preserve these times.
- Each instant in `queriesUs` gets its own history entry. No assessment
  appears before exit. At exit the 658 s report is missing. At 700 s its
  arrival fills the gap. The road evidence expires just after 900 s.

The [independent check](check-crossing-review.js) reads directed section
lengths and speeds, then tests 1,024 combinations of five spans, including
the first and last microsecond. Of 32 complete and consistent histories,
31 report some overlap. The remaining 992 lack evidence or contain a
conflict. These counts describe the constructed cases only. The original
route comparison stays unchanged. This check cannot prove the path was
traveled, establish why a road closed or advise a driver.

### Can a bridge report arrive in time to change the outcome?

Move the departure and the outage issue 24 seconds earlier in the
[Ost example](enroute-review.json). The synthetic trip now starts at
second 540. The same 631,200 µs pause follows section seven. Two fixed
approaches to the same fictional dock share their first 15 sections.
At second 600 a scheduled bridge update suspends the earlier open status.
Neither approach uses a new path search in response to a message.

```sh
node fork-window.js
node fork-window.js --stdin < fork-window.json
node check-fork-window.js
```

The [experiment](fork-window.js) compares two mutually exclusive histories.
Every row asks what would happen if the extra wait ended at that instant.
The times below use the original cutoff and assume zero draw while waiting.

| History | Reaches checkpoint | Dock without extra wait | Last release for dock entry by 900 s | Energy above 4 kWh at dock |
| --- | ---: | ---: | ---: | ---: |
| Held at the fork, then bypass | 601.766400 s | 898.346400 s | 603.420000 s | 380 mWh |
| Left the fork immediately, then held before the bridge | 633.640800 s | 876.000000 s | 657.640800 s | 0 mWh |

In the [example](fork-window.json), the closure reaches the observer at
603.420000 s. The bypass still fits if the vehicle waited at the fork.
It would already have passed that turn in the second history. The bridge
reopens at 657 s, but the observer learns this only at 657.640800 s.
That leaves exactly enough time in the second history. A notice one
microsecond later misses the corresponding limit.

- `road` describes only messages received by `asOfUs`. A null receipt
  means no message. The bypass avoids the bridge even before the closure
  is known. The bridge requires a received reopening, assumed final
  through dock entry. An older closure arriving later cannot undo it.
- `idleWatts` applies only to the extra wait. The calculation rounds the
  energy debit up to whole mWh. `lastWithinLimitsUs` includes the energy
  constraint independently of message receipt. At 828 W the latest fork
  release advances to 603.418573 s. Any positive draw rules out an extra
  wait at the bridge.

The [check](check-fork-window.js) walks both directed paths independently.
It verifies both sides of each limit for every whole watt from 0 to 3,600,
giving 14,404 comparisons. These are arithmetic tests of invented waiting
places, links, messages and energy use. They establish neither safe stopping
locations nor road access. They do not rank stops or provide directions.

### Can one rule work without knowing which bulletin will arrive?

The original bypass needs no bridge update. Leaving on it immediately
already covers both bridge outcomes in that example. To isolate the cost
of uncertainty, the [new exercise](fork-policy.json) adds a fictional
second checkpoint **on the bypass** after its first two exclusive sections.
It keeps the two paths, fork time, reserve and dock deadline unchanged.
One terminal bulletin issued at second 600 clears exactly one checkpoint
through the deadline. The other stays blocked. Either approach may be
entered before receipt. A positive bulletin is required to pass its
checkpoint, even if the outcome can be deduced earlier.

```sh
node fork-policy.js
node fork-policy.js --stdin < fork-policy.json
node check-fork-policy.js
```

At zero additional draw, both histories in the [fixture](fork-policy.json)
are feasible separately. An observer with advance knowledge of the branch
could leave at 601.766400 s. The bulletin at 603.420001 s would precede
either checkpoint and allow dock entry at 876 s or 898.346400 s.

| Change to the bulletin times | Common rule at the fork | Worst extra time over advance knowledge |
| --- | --- | ---: |
| Neither changes | None. The observations still match at the last viable fork instant | — |
| Only the bridge bulletin arrives 1 µs earlier | At 603.420000 s the bridge branch on receipt, the bypass on silence | 1.653600 s |
| Only the bypass bulletin arrives 1 µs earlier | At 603.420000 s the bypass on receipt, the bridge branch on silence | 1.653600 s |

These are mutually exclusive synthetic histories. A receipt at the timeout
is visible before the choice. The inability to distinguish the two histories
is separate from a missing bulletin or a receipt too late for its checkpoint.
For example, the bypass checkpoint is reached at 604.142400 s without waiting.
The last acceptable receipt there is 605.796000 s with zero idle draw.

#### Why the limit is exact in this model

The [calculation](fork-policy.js) assumes the supplied set of 1–64 histories
is exhaustive. Each specifies the sole cleared branch and receipt time in
integer microseconds, or null if never received. No other observations,
route changes or reversals are possible. Waiting is permitted at the fork
and at either checkpoint. The same 0–3,600 W idle power applies at both.
Round the combined debit up once to whole mWh.

1. For each history check the earliest possible dock entry, including
   mandatory waiting at the checkpoint. A missing or too late bulletin
   makes even this attempt infeasible.
2. Before any receipt all possibilities look identical. Any deterministic
   rule on that silent history has a first departure time and one branch.
   After a receipt, leaving immediately can only help. For a proposed
   fallback the earliest possible timeout is the last receipt clearing
   the opposite branch, bounded below by arrival at the fork.
3. At the first branch deadline either all remaining silent histories
   agree on a branch or two still require opposite choices. In the latter
   case `witness.indices` identifies such a pair by zero-based input index.
   In the former, waiting longer cannot improve the worst arrival delay.
   Compare both possible fallbacks and retain the least worst extra time.

The [independent check](check-fork-policy.js) enumerates departure decisions
at fork arrival and at every distinct receipt for every nonempty subset of
ten specified histories at three draw levels. Of 3,069 sets, 229 admit a
rule, 216 have indistinguishable histories requiring opposite commitments,
and 2,624 include an infeasible history. These counts describe the examples
only. Silence carries information only under the assumed exhaustive set.
The checkpoints and permission to wait are invented. The output cannot
establish actual road access, safe stopping locations or travel advice.

### What could a rounded delivery log hide?

In the [preceding exercise](fork-policy.json), 603.420001 s is too late.
A log showing milliseconds would record **603.420 s**. Taking that number
literally changes the conclusion. The [precision exercise](fork-precision.js)
keeps the fork, paths and deadlines fixed. The log describes uncertainty
in the possible receipt times. A separate exact timer observes each actual
receipt as it occurs, before any commitment at that instant.

```sh
node fork-precision.js
node fork-precision.js --stdin < fork-precision.json
node check-fork-precision.js
```

The first command compares the [rounded example](fork-precision.json)
with a second example that advances only the bridge label by 1 ms.
The second command accepts one example. Times are integer microseconds.
`quantumUs` is a power of ten from 1 to 1,000,000. Round each receipt
to the nearest multiple, with a tie going to the later label. Exclude
receipts before issue at second 600. As before, only one of the two
mutually exclusive bulletins arrives in any one history.

| Displayed bridge / bypass times | Result if labels were exact | Rule covering all consistent receipts |
| --- | --- | --- |
| 603.420 / 603.420 s | Feasible | Impossible even with no extra delay |
| 603.419 / 603.420 s | Feasible | Feasible with up to 501 µs of extra delay |

In the first row either label represents 603.419500 through 603.420499 s.
Of a million possible exact pairs, 750,999 admit some rule when the
pair is known. In 499 × 499 = 249,001 pairs **both** possible receipts
come after the common cutoff, so one rule cannot cover the full range.
The counts give no probabilities.

In the second row, consider a further unknown delivery delay from zero
through a stated bound. Choose the timer before seeing any receipt.

- The fastest guaranteed rule for zero extra delay uses 603.419499 s.
  Its worst extra time over advance knowledge is 1.653099 s. Just 1 µs
  of delay can defeat that **unchanged** timer (`fixedRuleFailure`).
- Allowing 501 µs from the outset moves the timer to 603.420000 s
  (`lastCertified`). The worst time cost grows by 501 µs. A silent
  commitment still requires positive permission at the checkpoint.
- With a 502 µs allowance the latest bridge receipt is 603.420001 s.
  The bypass receipt can also be late. No timer can cover both outcomes
  (`firstFailure`).

For each delay bound, the latest receipt for each branch gives a complete
test. Earlier receipt cannot increase waiting or make a correctly chosen
fallback wrong. Conversely, both latest receipts are possible in their
respective histories. At least one must arrive by the common fork cutoff
and both must meet their individual checkpoint limits. The smaller of
these two margins bounds the extra delay. The worst additional wait is
attained at the timeout because both checkpoints lie beyond that cutoff.

The [independent check](check-fork-precision.js) rounds forward and searches
commitments for two million exact pairs, plus 500,000 more where the
checkpoint limit binds first. It checks every possible delivery instant
under the reported delay budget. This is a fixed synthetic timing exercise.
No waiting site, travel time or real access permission is established.

### One inspection at the fork

Give the group only the German handout printed by the first command.
Run the second command on the instructor's computer. Keep this guide,
the source, the test and earlier reports out of view during the exercise.

```sh
node fork-inspect.js --blatt
node fork-inspect.js
node check-fork-inspect.js
```

Each line represents two alternative simulator runs. The printed stamps
precede a **fixed** additional delay in both runs. Submit six choices
together, separated by spaces. Invalid or incomplete input ends the round
without revealing results. Each choice can request at most one exact
stamp. The other stamp stays hidden. A restart permits another attempt.
No identities, files or scores are recorded.

Ask why seeing an exact stamp can settle one example even when that
inspection would fail for another possible value under the same label.
After a choice, compare how many of the 1,000 values for each stamp
settle the question. When the selected value leaves it open, the display
gives two possible arrivals for the other branch with opposite outcomes.
These are examples derived from the printed interval.

The [activity](fork-inspect.js) reconstructs the fixed timing limits and
tests the earliest and latest compatible pairs after each inspection.
Any earlier receipt can be held until the same decision. A policy at
the latest pair therefore covers the entire interval. Failure even at
the earliest pair excludes every later pair. The [independent check](check-fork-inspect.js)
reads the printed numbers, rounds forward, searches possible commitments
for six million exact pairs and groups the outcomes by each of 12,000
single observations. The exercise applies only to these synthetic cases.
It changes no routes, reports or device behavior.

### Which clock makes one inspection useful?

Use the [German instructor follow-up](fork-gauge.js) after the six votes.
It reveals the first two solutions. The delivery delay and the old printout
stay fixed. Only a **second** reading of one stamp has measurement error.
The question is whether a common rule exists for the two possible runs.

```sh
node fork-gauge.js
node fork-gauge.js --json
node fork-gauge.js --pruefen B vor 1000 999 0 603419999
node fork-gauge.js --pruefen B offen 1 0 0 603419499
node check-fork-gauge.js
```

The inspection takes B or U, the stage (`vor` before the delay, `nach`
after it, `offen` if lost), step, phase, maximum error J and displayed
value. All quantities are integer microseconds. Add any error from −J
through J, then round to the nearest grid label, ties to the later one.
Labels are phase plus an integer multiple of the step. The exercise
accepts steps 1–1,000, phases 0 through step minus one and J from 0
through 1,000. The decision timer keeps its original exact clock.

**Minimum information.** At 501 µs no inspection is necessary. At
502 µs even the earliest U receipt misses the decision. Both checkpoint
limits still hold. Only the last possible B stamp, L = 603419499 µs,
fails. Distinguishing L from L−1 therefore needs at least two outcomes.
A single threshold bit suffices. Inspecting U cannot help. Losing the
clock label also matters. An exact display of L can mean L before the
delay (failure) or L−502 before the delay (success).

For step q and phase p, a rounding boundary falls exactly at L when
`L + floor(q/2) − p` is divisible by q. For a clock after the delay
use L+502 instead. Among unshifted steps through 1 ms, the coarsest
working steps are 553 µs before and 193 µs after. Even 10 µs fails
before the delay. Of the original decimal steps only 1 µs works.
With selectable phase a full millisecond works. One millisecond is
the search cap. Wider grids can also put a boundary at L.

**How much error?** Count true B stamps whose every admissible reading
settles the question. With J ≥ 1 the late stamp can give the same
unrounded reading L−J as any earlier stamp from L−2J through L−1 in
the printed interval. No measurement of this value alone can guarantee
a decision for those stamps. At most `max(0, 999 − 2J)` stamps remain.
Set the boundary at L−J to attain that bound. Every earlier stamp below
L−2J produces a reading strictly below the boundary even in the worst
case. The late stamp cannot do so. At J = 1 keeping the old phase 999
guarantees zero decisions. Moving to phase 998 guarantees 997.

For an already observed 603419000 µs on a 1 µs grid, J = 498 still
excludes L. Starting with that true stamp, a reading can itself be
J higher, so only J ≤ 249 guarantees a decision for every reading.
The [independent check](check-fork-gauge.js) rounds forward from the
handout, tests 4,000 grids, enumerates every error for the illustrated
instruments and checks the bound at all 1,001 supported error radii.
These counts carry no probability model. This private synthetic exercise
measures no device, changes no path and supplies no driving guidance.

### Does the earlier choice survive a supplier withdrawal on approach?

The [synthetic fork exercise](fork-provider.js) combines the two fixed
Ost approaches with the [local W3 comparison](source-clearance.js).
It keeps the 21 kWh request, 4 kWh reserve and original dock expiry at
900 s. Run the German explanation or inspect the two alternative runs.

```sh
node fork-provider.js --bericht
node fork-provider.js
node fork-provider.js --stdin < fork-provider.json
node check-fork-provider.js
```

The previous outage report was issued at second 546. At second 600,
before the fork, permission for `sim:two` ends. The new comparison uses
`sim:one` alone. In this example **the complete projected W3 bodies
match**, including the ranking. The outage still rules out Mitte.
That equality cannot establish the date or scope of a clearance.

The new rule requires the scheduled body and its matching one-source
clearance before leaving the fork. Their receipt times are identical
across the two road histories. They reveal nothing about the road.
The road bulletin still clears only one checkpoint and is required
before passing it. No waiting energy is charged in the example.

| Instant in the [fixture](fork-provider.json) | Evidence |
| ---: | --- |
| 601.766400 s | The two paths separate. |
| 603.419600 s | The replacement body arrives. Its clearance is missing. |
| 603.419700 s | The road rule alone would choose the bridge on receipt or the bypass on silence. Both commitments use stale supplier evidence. |
| 603.420000 s | Last common deadline. A clearance here permits the bypass to reach the dock exactly at 900 s. |
| 603.420001 s | Actual clearance and the possible bypass bulletin arrive. Even knowing that branch in advance, the earliest permitted bypass arrival is 900.000001 s. The bridge history alone still fits. |

**Why the bound holds.** Keep road messages received during the wait.
Require both packets to match, then apply the road timer if it has
already elapsed. A receipt at the same instant takes priority. For a
road policy that already works, delaying an earlier departure until
provider readiness preserves feasibility exactly through the smaller
of the two last fork times. Each branch's total wait is the larger of
its wait at the fork and the delay of its road receipt beyond the
unshifted checkpoint. Both limits must hold. Later readiness loses at
least one branch even with advance knowledge of the road.

**Which branch runs out first?** Move the bridge bulletin and new
body to 601.766400 s. With clearance there, both branches still fit
at 1 W idle draw. Let clearance arrive a microsecond later. Now
the bridge falls below reserve with 3,999,999 mWh, while the bypass
still has 4,000,379 mWh. Rounding the combined debit up once to a
whole mWh explains the difference. With zero draw both would fit.

**What to log.** Round only the provider receipt times to the nearest
millisecond, with ties to the later label. Each display of 603.420 s
represents 1,000 whole microseconds from 603.419500 to 603.420499 s.
Among a million independent pairs, 40,401 allow the original commitment
time. Waiting for the second packet rescues another 210,600. The other
748,999 lose the common rule. These counts give no probabilities.

Either receipt time alone can establish failure for 499 of its values.
The remaining 501 each leave the other packet's arrival open. Recording
when **both** matched the current issue resolves every pair. For this
one deadline, even a recorded yes or no at that cutoff suffices once
the desk has independently verified the issue, basis, case and energy.

The input takes whole microseconds, a 0–3,600 W idle draw and at most
one body and one clearance. Set either packet or road receipt to null
to model its absence. The [check](check-fork-provider.js) groups all
one million pairs by their displayed and exact readings, tries both
silent choices at each possible decision event in 4,608 comparisons
and rejects superseded, incomplete and inconsistent evidence.

This model assumes a single scheduled replacement and stable permissions
afterward. The issuer, scope and two terminal road histories are inventions.
There is no authentication or live data, and no search for a different
stop after the fork. No physical waiting place or actual arrival follows
from the arithmetic. Prior reports, routes and device behavior stay fixed.

### After commitment, do pairwise checks justify a promise?

The [dock exercise](fork-dock.js) starts with a successful version of the
preceding comparison. Move the replacement clearance to the bridge
bulletin at 603.419700 s. The synthetic vehicle has committed to the bypass
on silence. The later road bulletin confirms the bypass before its
checkpoint. There is no return to the fork. The last modeled place to
wait is this checkpoint, reached at 605.795700 s.

```sh
node fork-dock.js --bericht
node fork-dock.js
node fork-dock.js --stdin < fork-dock.json
node check-fork-dock.js
```

This experiment adds one condition. Using the comparison again at dock
entry requires current permission. The [three possible futures](fork-dock.json)
are identical through the latest checkpoint release at 605.796000 s.
With no additional hold, the dock is reached at 899.999700 s. The inclusive
900 s deadline leaves **301** possible arrival ticks.

| Future | Permission lost at dock time | Replacement usable from | Permitted ticks |
|---|---:|---:|---:|
| A | 899.999700 s | 899.999800 s | 201 |
| B | 899.999800 s | 899.999900 s | 201 |
| C | 899.999900 s | None | 200 |

Each pair admits a release. A and B together allow the last 101 ticks.
A and C allow the middle 100. B and C allow the first 100. **No tick
survives all three.** By the time any of those gaps becomes visible the
last checkpoint is behind the vehicle. Retrying there would rewrite
the journey. The exercise withholds the promise.

Change only B's `restoredUs` to `899999899`. Exactly one release now works.
An additional 199 µs of waiting gives a checkpoint release at 605.795899 s
and a dock entry at 899.999899 s. That choice depends on knowing the
possible futures in advance, without knowing which one occurs.

- Supply `bridge` or `bypass` for the already committed branch. Each of
  1–64 alternative histories is either `null` for uninterrupted access or
  one interval from `lostUs` inclusive to `restoredUs` exclusive. A null
  restoration means no replacement. Each loss must be strictly after
  every permitted checkpoint release. A restoration assumes independently
  checked new evidence supporting the same stop.
- Subtract the remaining travel time from each blocked interval and
  intersect it with the possible checkpoint times. The complement of their
  union gives `common.windows`, with both ends included. The earliest
  common release yields `plan`. Without one, `common.witness` lists a
  smallest set of histories, using zero-based indices, that rules out
  every time. A single such history forces refusal even with foresight.
- To obtain a smallest witness, consider the first tick still uncovered.
  Any cover needs an interval containing it. Replacing that interval with
  the one reaching furthest preserves all later coverage. Repeat on the
  remaining suffix. This argument relies on one gap per history.

The [independent check](check-fork-dock.js) tests authorization at each
of 301 arrivals for every nonempty subset of eleven histories. Among
2,047 sets, 575 admit a common release, 1,024 contain a history that
forces refusal and 448 fail only in combination. It also enumerates
subsets to verify minimum witness sizes and tests both branches at expiry.

This is a fixed zero-idle-draw simulation with one extra permission check.
It assumes unchanged road conditions and no additional hold after the
checkpoint. It does not establish continuous access, physical charging
availability, safe waiting places or driving advice.

### Can a timer actually use the last checkpoint window?

The [timer exercise](fork-timer.js) keeps the committed branch and the
dock histories above. The last waiting place now has a timer. Its phase
is visible when setting a command. Its execution error and the duration
of the final leg are still unknown. Run the German explanation, compare
the fixtures or replay the one-microsecond example.

```sh
node fork-timer.js --bericht
node fork-timer.js
node check-fork-timer.js
node -e 'const dock=structuredClone(require("./fork-dock.json"))
dock.histories[1].restoredUs--
console.log(JSON.stringify({dock,stepUs:1,phaseUs:0,errorUs:1,delayUs:0}))' | node fork-timer.js --stdin
```

Even a timer with a 1 µs step cannot promise the single 199 µs hold
if it can fire 1 µs early or late. The last command prints `timing-loss`.
Set `errorUs` to zero and that hold works again.

**Timing and travel together.** Keep only histories A and C. They
allow arrival with 100–199 µs of extra elapsed time. With ±10 µs
execution error and 0–20 µs additional travel time, the command must
fall in **110–169 µs**. A 100 µs timer starting at zero misses. Shifting
its phase to 50 µs permits a command at 150 µs. A 60 µs timer admits
a command for every phase, provided the phase is known at the checkpoint.

**A faster timer can lose options.** In the second bypass example
the permitted holds are 0–49 and 250–299 µs. Set both uncertainties
to zero. Every phase of a 100 µs timer lands in one of these windows.
A 99 µs timer with phase 50 fires at 50, 149 and 248 µs before expiry.
All miss. Phase 51 also fails. The other 97 work.

**Earliest and most tolerant.** In a separate bridge history, permission
continues without a gap. Allow up to ten extra seconds of travel. At
one-second steps from zero, the first command tolerating a one-second
error is at one second. A six-second command tolerates six seconds in
either direction. The chosen branch cannot change between these checks.

- Pass the existing `fork-dock.json` shape as `dock`. All timer inputs
  are whole microseconds from 0 to 60 million. The period `stepUs` must
  be positive. Nominal holds start at `phaseUs` in the first period and
  advance in whole steps from there.
- A nominal hold H with error radius E and added travel bound D must
  fit the entire inclusive range H−E through H+E+D inside one common
  hold window. Every intermediate value can occur. Checking only the
  endpoints can miss a permission gap. Early execution before reaching
  the checkpoint fails. The simulator never clips it to arrival.
- Reduce each window from the left by `errorUs` and from the right by
  `errorUs + delayUs`. Project each surviving interval modulo the period
  and merge overlapping phase ranges. `everyPhase` asks whether each
  observable phase admits some command. Different phases can require
  different commands. The phase counts carry no probability model.
- `grid-miss` means some phases work but the specified one fails.
  `no-common-release` carries forward the existing dock refusal.
  Only `scheduled` gives a plan. Its gate and dock bounds refer to the
  earliest command and its own tolerance is `maxErrorAtHoldUs`.
  `mostTolerantHoldUs` is the earliest command attaining
  `maxErrorThisPhaseUs`. Increasing the error radius only removes
  commands, so both radius limits use binary search. A null limit
  means even zero error cannot meet that condition.

The [independent check](check-fork-timer.js) walks the 301 actual
bypass times and tests each extra travel delay against the original
permission gaps. It compares 40,896 timer settings, including the first
command, the most tolerant one and both error limits. All clocks share
the same time base. Additional travel time consumes no extra energy
in this synthetic model. It measures no device and provides no driving
guidance. The original dock inputs and earlier reports stay unchanged.

## A5 · Can the desk issue one tick number before the reading arrives?

The previous timer knows its phase. Suppose the Ost desk can see only a
range of phases. The clock starts on arrival. The desk can issue a single
tick number immediately or pay for a more precise reading while the
timer keeps running. Tick 0 occurs at the true phase. A reading reports
which of the requested phase ranges contains that phase.

Run the German walkthrough and the independent comparison. The third
command prints a decision card for a delayed reply.

```sh
node fork-release.js --bericht
node check-fork-release.js
node -e 'const dock=structuredClone(require("./fork-dock.json"))
dock.histories.splice(1,1)
console.log(JSON.stringify({dock,stepUs:60,firstUs:0,lastUs:59,errorUs:10,delayUs:20,readUs:101}))' | node fork-release.js --karte
```

With a 60 µs period every phase works individually. The 110–169 µs
nominal window still rules out a single tick number. A reply within
100 µs permits a single yes/no question. Is the phase below 50 µs?
If yes, tick 2 lands at 120–169 µs. Otherwise tick 1 lands at 110–119 µs.
At phase 50 the earliest firing of tick 1 is 100 µs. A 101 µs reply
can miss it, and tick 2 already lies outside the window. The card
withholds the entire promise. With a 30 µs period and no phase reading,
tick 4 works throughout and allows 10 µs of extra symmetric error.

Use `--stdin` instead of `--karte` for JSON. Supply the previous timer
inputs, replacing `phaseUs` with an inclusive, nonwrapping `firstUs`
through `lastUs` within one period. Add `readUs` from 0 to 60 million.
All times are integer microseconds. The reply is exact and available
by that time from arrival. A command can take effect at that same instant.
No additional time for processing, drift or energy draw is modeled.

- `issue` returns the single `command` valid for the full input range.
- `read` withholds the command until the reading selects one row of
  `afterRead`. A late or uncertain reading invalidates the table.
  `maxReadUs` is the latest feasible duration **with replanning**.
- `withhold` returns no command or conditional rows. `missingUs` gives
  the first impossible phase, either immediately or after waiting.
  A null `maxReadUs` means a reading is unnecessary or cannot help.
- Each row gives the chosen zero-based tick, the nominal hold interval
  and the maximum extra symmetric error for that band under the stated
  timing bounds. An earlier tick wins a tie.

**Why a saved table can expire early.** Keep the 60 µs period, remove
timing and travel errors and allow just 0–29 and 90–149 µs of hold.
With instant readback the two rows select ticks 0 and 1. Just 1 µs
later, phase 0 can no longer use tick 0. Recomputing switches the first
row to tick 2. That table lasts through 90 µs. At 91 µs even a new
table fails at phase 30. The test replays these four decisions.

For any tick the whole phase band must fit in one surviving hold window.
Clip each window to ensure even the earliest firing follows the reply.
From the first uncovered phase, the first usable tick in each window
covers its longest possible prefix. Taking the longest across windows
minimizes the number of contiguous answer ranges. Any shorter prefix
can be extended and covered portions of later ranges dropped. The best
margin on each resulting band occurs on a tick nearest the centre of
the allowed shift interval. A binary search for the read deadline works
because waiting only removes ticks.

[The check](check-fork-release.js) directly scores original arrival times
and uses dynamic programming over all possible tick numbers to minimize
changes of command. It compares 3,840 bypass cases and checks the bridge
across a million possible phases. This is a private synthetic exercise
without navigation or device integration.

### What if the timer period itself is uncertain?

The [private shift exercise](fork-shift.js) gives the dispatcher a
German decision card for the fixed Ost bypass. A single hidden integer
period applies throughout one trial. The measurement reports a group
of possible phases. Its number is the phase divided by the group width,
rounded down. The pulse index starts at zero.

Run these examples from this directory. The four arguments to `--karte`
are the shortest and longest possible period, group width and latest
reply time, in microseconds.

```sh
node fork-shift.js --bericht
node fork-shift.js --karte 56 57 5 51
node fork-shift.js --karte 56 57 5 51 1-2 51
node fork-shift.js --karte 56 57 5 51 0-1 51
node fork-shift.js --karte 56 57 4 51
node fork-shift.js --karte 57 58 1 51
node fork-shift.js --karte 31 40 1 69
node fork-shift.js --karte 31 40 1 70
node check-fork-shift.js
```

Append a **group number** or inclusive range of groups, then the
elapsed time when the answer can be used. Keep the four original
settings. With the five-unit groups above, numbers 1 and 2 both select
pulse 1. The predicted arrival is 100–152 µs after 899.999700 s.
An answer spanning groups 0 and 1 is ambiguous. A late reply also
stops the lookup. A different measurement must be arranged before
the trial. No second reading or extra time is available.

| Period, observation and timing | Decision in the exercise |
| --- | --- |
| 56–57, five-unit groups, reply by 51 | Group 0 selects index 2. Every other group selects index 1. |
| 56–57, four-unit groups, reply by 51 | Group 1 mixes phases 4 and 5. Decline. An alternative question asks if the phase is below 5. |
| 57–58, exact phase, reply by 51 | Phase 3 needs different indices at the two periods. Only a source that can distinguish the cases can help. |
| 31–40, exact phase, reply by 69 | Choose another measurement in advance. Even a calibrated source needs three distinct replies. |
| 31–40, reply by 70 | No guarantee even with both exact values. Replan before relying on the stop. |

**How the arrival window is obtained.** The [fork planner](fork-provider.js)
checks the same replacement at 49, 50 and 51 µs after the bridge
bulletin. Assume the desk verified both parts together at one of these
times. The timer operator cannot tell which. Use the first and third
[futures](fork-dock.json), leaving a common entry window of
899.999800–899.999899 s inclusive. All three starts remain possible
with either future. With pulse error ±10 µs and 0–20 µs additional
travel, nominal holds from 61 through 118 µs survive. The earliest
firing must also allow for the answer time. These calculations assume
aligned clocks, zero extra energy use and no additional processing.
Check the actual permission again on arrival.

For a fixed phase and period, admissible pulse indices form an interval.
Intersect those intervals across every state giving the same reply.
When the intersection is empty the card shows the incompatible bounds.
It first considers whether exact phase would suffice. If even that fails,
an alternative assumes an independent observer who can predict pulse
times from both hidden values ahead of time. Simply waiting to see those
pulses would miss the deadline.

**Why three replies can be necessary.** For the 69 µs case the earliest
nominal time is 79. At period 31 and phase 0 only index 3 works. At
period 40 and phase 0 only index 2 works. At period 40 and phase 39
only index 1 works. A yes/no reply cannot distinguish all three. The
calibrated alternative repeatedly selects the smallest remaining upper
endpoint and removes the intervals containing it. Each interval forcing
a new choice lies strictly beyond the previous selection. They are
disjoint, proving that no smaller set of replies suffices. The observer
identifies the first selected index whose nominal time reaches the
lower bound. Without such evidence the original refusal stands.

For a private batch, pass one object or an array of 1–8,000 to
`node fork-shift.js --stdin`. This input selects the first case above.

```json
{"synthetic":true,"lowUs":56,"highUs":57,"widthUs":5,"readyUs":51}
```

Periods are integers from 31 to 58, width 0–58 and readiness 0–300.
Width zero hides the phase. `supported` tests the requested observation
after waiting the specified duration. `decision` first checks for a
single immediate choice, then a reliable measurement and otherwise
withholds. An immediate choice can remain available even if waiting
would be too late. Input measurements and elapsed times are assumed
trustworthy. The exercise cannot authenticate a reading, detect a
change in period or ensure physical availability.

The [check](check-fork-shift.js) pins both original JSON fixtures,
replays every integer error and delay, and tries all possible pulse
indices and subsets of replies in 40,600 configurations. It also checks
587 reported arrival ranges. There are no device commands, live feeds
or changes to the earlier route exercises.

### A5 · One letter for two reply times

A calibrated reader sees the exact integer period `p` (31–58 µs) and
phase `f` (0 through `p−1`). It sends one fixed letter. Only the receiver
learns whether that letter arrived at 51 or 52 µs. Both times remain
possible for every setting. This exercise asks for a decision **after**
the reply. No additional reading, early command or timing signal is
available. All other assumptions of the Ost shift exercise still apply.

Run either reader, then give only its letter and the elapsed time to
the receiver. For period 57 and phase 4 the smaller alphabet sends B.
The earliest-pulse version sends D and saves a whole period at 51 µs.

```sh
node fork-code.js --bericht
node fork-code.js --lesen 57 4
node fork-code.js --frueh 57 4
node fork-code.js --antwort D 51
node fork-code.js --antwort D 52
node fork-code.js --antwort C 52
node fork-code.js --json
node check-fork-code.js
```

| Reader's observation | Letter | Reply at 51 µs | Reply at 52 µs |
| --- | --- | --- | --- |
| `p+f ≥ 62` | A | Pulse 1 | Pulse 1 |
| `p+f ≤ 60` | B | Pulse 2 | Pulse 2 |
| Period 58, phase 3 | C | Pulse 1 | Decline |
| `p+f = 61`, period below 58 | B or D with `--frueh` | Pulse 2 or 1 respectively | Pulse 2 |

A nominal pulse must fall between the reply time plus 10 µs and 118 µs
inclusive. At (58, 3) pulse 1 can fire at 51. Pulse 2 nominally falls
at 119 and can arrive exactly at the next loss of permission. Even an
exact reading cannot save this late reply. A blanket guarantee would
require restricting the settings in advance. Here the desk serves all
2,491 feasible timed cases and declines just that one. The earlier
[shift planner](fork-shift.js) still requires a complete table.

**Why three letters cost time.** Settings (57, 0), (57, 5) and (58, 3)
force B, A and C respectively. Any three-letter solution therefore
has these same three response pairs, up to renaming. At every remaining
setting with `p+f = 61` only B works at both times. Simply reusing the
51 µs choice would miss 27 feasible stops at 52 µs. Always choosing B
there instead incurs a one-period wait on those 27 early replies, up to
57 µs of nominal time. D removes all 27 waits. Both three and four
letters fit in two fixed bits. If the reader itself knew the reply
time, separate earliest-pulse codebooks would need only two letters
at 51 µs and three at 52 µs. Each possible receiver action is then
forced by at least one input and can be sent directly.

| Scope and objective | Minimum joint letters | Minimum independent period × phase labels | Extra waits in this split table |
| --- | ---: | ---: | ---: |
| 31–57 µs guaranteed in advance, keep the stop | 2 | 5 × 6 | 259 |
| 31–58 µs, serve whenever feasible | 3 | 6 × 8 | 258 |
| 31–58 µs, always take the earliest feasible pulse | 4 | 28 × 29 | 0 |

In the split version two observers each see only one setting. The JSON
gives inclusive band starts, one string of response letters per period
band in phase-band order, and witnesses for each lower bound. For every
two period witnesses the [check](check-fork-code.js) finds a common
phase and reply time at which they need different decisions. It does the
same for phases at a common period. This also covers noncontiguous
labels. The check independently replays the physical timing and verifies
every table cell. The split waits count timed cases delayed relative to
the earliest feasible pulse for these specific partitions. Other minimum
partitions could have different waits. These are synthetic cases with
trusted inputs, no evidence of delivery or actual charger access.

### A3/A5 · Can the stop arrive before registration?

Run `node freiburg-cutoff.js --bericht` for the [supervisor exercise](freiburg-cutoff.js)
or use `--json` for all 18 histories. Unlike a request to cancel a specific
snapshot, this stop applies to one reviewed approval even if its registration
is still queued. A registers, C asks for North's first attempt, X stops.
Each operation has one identity for this approval. After losing every reply,
read them again in the order X, C, A, X.

| Commit order | North's recorded answer | Registration |
| --- | --- | --- |
| ACX | Release, deadline or missing evidence | Completed |
| AXC | Already stopped | Completed |
| CAX | Too early | Completed |
| CXA | Too early | Blocked |
| XAC or XCA | Already stopped | Blocked |

At 4.244000 s only ACX samples the clock. The release for the 8 s target
stands even after X. Take one microsecond off the target or withdraw A
before B is ready and the stop succeeds. A retry of C after an early refusal
never becomes an attempt. A later registration reply is a historical fact,
never clearance to depart.

Run `node check-freiburg-cutoff.js` for simultaneous workers, lost replies,
crossed approvals and interrupted writes. All participants must use the
same private gate. Its SQLite write lock orders the decisions. Before
registration X occupies the single successor slot. After registration the
existing two books govern the stop. The gate and books commit separately.
If they disagree, including after an interruption between commits, stop
for review. Preserve all records. Restoring the gate alone can lose an early
refusal that had no effect in either book. Coordinated rollback, operator
authentication, further drivers and real dispatch are outside this model.

### A3/A5 · Which ticket can recover the stop decision?

Run `node freiburg-supervisors.js --bericht` for eight examples, or use
`--json`. A registers the job and C asks for North's first claim. Before
either step the desk gives X and Y different stop tickets for the same
approval. Lose all replies and read the records with each ticket.

| Order | North | X | Y |
| --- | --- | --- | --- |
| ACXY at 8 s | Released | Too late | Other ticket |
| ACYX at 8 s | Released | Other ticket | Too late |
| AXCY | Already stopped | Cancelled | Other ticket |
| CYAX | Too early | Other ticket | Cancelled |

The first committed stop owns the decision, even if a booking already
stands. The other ticket reports a conflict. That answer is possible
even before the second submission, so it proves nothing about delivery.
A missing, damaged or unrelated ticket gives no answer. A read cannot
place a stop. A blocked registration leaves the first ID in the occupied
slot. After registration the driver record binds the cancellation to
that ID. Check both against the gate before using a recovered answer.

Run `node check-freiburg-supervisors.js` for 24 orderings under each
of three schedules and two races with duplicate submissions. The paired
exercise uses a fresh gate and pre-issued IDs. Keep the roster private.
This model assumes cooperative local writers and current records.
It cannot authenticate a person, detect joint rollback or confirm
delivery. The one-supervisor exercise still uses its own gate.

### A3/A5 · Did the second stop reach the desk?

Run `node freiburg-delivery.js --bericht` or `--json`. The two tickets
belong to one approval. In ACXY North has already booked when X acts.
In AXCY the stop blocks that booking. Y sees exactly the same conflict
in both cases. Read Y before submitting it, lose the answer to the
submission, then read Y again from a fresh desk.

| What the desk has committed | Y's answer | Evidence for Y |
| --- | --- | --- |
| Neither ticket | unrecorded | unconfirmed |
| X alone | conflict | unconfirmed |
| X then Y through the earlier desk | conflict | unconfirmed |
| X then Y through the new desk | conflict | recorded |
| The same tickets again, in either order | conflict | recorded |
| Damaged record or unrelated ticket | unknown | unknown |

Use `deliveryDesk(pair).recover(id)` for a read and `.submit(id)` for a
deliberate submission. Each returns `{answer, receipt}` on a valid request.
Keep the roster with the desk and give each supervisor only their own
ticket and reply. The original decision already proves the first ticket
arrived. A competing submission records one additional receipt in the
same gate transaction. It leaves the decision, claim and registration
untouched. The earlier `pairDesk` still returns strings and keeps no
record of a competing submission. A later deliberate retry can establish
receipt at least once. Its record cannot date the original attempt or
prove that any reply reached the supervisor.

Run `node check-freiburg-delivery.js` for 72 histories, independently
reopened desks, a process exit between writing and committing the
second receipt, lost replies and duplicate submissions. Keep the current
gate and books together. Restoring a gate from just before the second
submission can erase the sole receipt for that ticket. An unconfirmed
result leaves arrival open. The exercise assumes trusted local writers
and does not authenticate supervisors or control a real dispatch.

### A3/A5 · Can a supervisor detect a restored gate?

Run `node freiburg-witness.js --bericht` or `--json`. A supervisor keeps a
private checkpoint outside the desk after the first stop and again after
the second. Both submitters lose their replies. Try restoring the closed
desk files from before either stop, from between the stops and from after
both. Each ticket is submitted once.

Call `checkpoint(pair, other)` with the exact competing ticket after the
first decision. Keep the returned string separately. A failed read returns
`null`. Retain the last good checkpoint for review. Use
`compare(pair, other, saved)` to check a local copy without changing it.

| Independent checkpoint | Current desk for the same permit | Result |
| --- | --- | --- |
| First stop only | Same first stop only | unconfirmed |
| First stop only | Same first stop and a competing receipt | advanced |
| Both | Same first stop and competing receipt | confirmed |
| Both | Same first stop only | disputed |
| Either | Missing or different first decision in an otherwise valid history | disputed |
| Missing, damaged or for a different ticket | Any | unknown |
| Either | Unreadable or inconsistent papers | unknown |

A single read of the gate checks both receipts against the roster and
the first decision against the books. The checkpoint covers the permit,
the ordered tickets, the history through the first stop and whether the
second receipt was present. A later blocked registration or refused
claim cannot change that history. A repeated clock reading on a different
booking still has a distinct edition. Keep both copies for investigation
on disagreement. Neither operation retries a stop or replaces a checkpoint.

Run `node check-freiburg-witness.js` for 72 histories, a worker exiting
without a reply, three alternative histories under one permit and damaged
records. The model assumes trusted local writers and an independently
retained checkpoint. Its checksum detects accidental edits. It cannot
authenticate people, detect joint rollback of both copies, establish
arrival before a checkpoint observed it or prove anyone received a reply.
