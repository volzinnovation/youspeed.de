# Road atlas · Karlsruhe

Open [index.html](index.html) directly in a modern browser. Choose one of four journeys, select an OSM way on the map and compare a closure or a speed cap. The three mode buttons change what the next click does. Start and end snap to nearby nodes with outgoing roads. Zoom centers on the selected way. The model recomputes both paths for the same hour, weekday flag and road weather.

The initial example closes way 364582537 on the Südtangente. At noon on a dry weekday the model changes from 11.48 km in 606.64 seconds to 8.70 km in 672.44 seconds. The detour is shorter in distance but takes approximately 66 seconds longer at the modeled speeds. Displayed times round independently.

## Scope of the simulation

This is an isolated graph experiment. It does not modify either mobile client, the approved state machine, sign policy, data packages or deployed site. The small regional extract does not constitute a validated routing network. Do not use the times for navigation.

- The extract selects ways entirely inside the rectangle 8.34–8.48°E and 48.96–49.045°N. The list of included highway types is in [extract.py](extract.py). The 8,543 source ways yield 8,212 nodes and 9,950 sections. Each permitted direction makes a separate arc. Geometry vertices shared at seven decimal places are treated as intersections. That can miss real connections or introduce incorrect ones. Closed loops without a distinct endpoint are omitted.
- Local coordinates use an equirectangular approximation around 49°N. The model adds the time of each section at the recorded numeric speed, assumes 30 km/h where unknown and 7 km/h for unmapped living streets. A vehicle maintains a constant speed with no traffic lights, acceleration, waiting, turn restrictions, access checks or congestion.
- Conditions recognize explicit time intervals, weekday intervals and wet weather. Intervals include the start and exclude the end. Midnight wrapping is supported. Direction-specific speed conditions take precedence. The chosen hour is held constant. Unsupported clauses use the fallback speed and are flagged. An explicit wet limit may exceed an assumed dry speed when the dry value is missing. In the hypothetical intervention, the new cap can only reduce the modeled speed. A closure removes both directions of the entire chosen OSM way.
- Paths use Dijkstra's algorithm. A second implementation relaxes edges in a FIFO queue. The test compares reachability and elapsed time, checks every returned leg and tries four interventions on four routes in four contexts. Also covered are single-direction roads, no path, time boundaries and 15,456 directional condition checks. Agreement checks the algorithms given the extract. It cannot certify the roads themselves.

## Reproduction and data

Run `node check.js` here for offline verification. Run `python3 -B extract.py /path/to/source.sqlite` only when intentionally rebuilding the local extract with Python SQLite RTree support. The source path under the original YouSpeed checkout is `mapdata/build/packed-v4-2026-11-17-conditional-bw/baden-wuerttemberg/work/source.sqlite`, SHA-256 `e973d279de2803b13037b9e87132be72f28a22d8f9c9bbef79d73093772b1849`. Its source metadata names the September 13, 2026 Baden-Württemberg PBF. The generation directory date is not a map freshness claim.

Road geometry and attributes © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), ODbL 1.0. Preserve provenance and review source and downstream license obligations before any distribution. This prototype stays local.
