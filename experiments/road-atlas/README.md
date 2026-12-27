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
