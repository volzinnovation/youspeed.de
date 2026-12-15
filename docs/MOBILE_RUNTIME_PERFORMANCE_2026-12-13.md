# Mobile map and upload performance, 13 December 2026

Both apps used to look for nearby place names even when they already had an
exact city polygon and only a distinct district could improve the result.
At the Pforzheim test point this fetched 429 area rows. A bounded spatial
query now checks for both district and locality levels before loading those
rows. The original resolver still decides actual polygon containment, names,
ties and district completion. Android retains the full query whenever legacy
settlement lookup also needs the areas.

The shared packed reader now checks index order, coverage and CRC in one pass.
It reuses recently verified geometry records within one immutable handle, so
nearby fixes avoid repeatedly decompressing 256 KiB blocks for short ways.
The geometry index and record payload budgets together remain 512 KiB.

## Physical phones

### Pixel 10a, Android 17

The physical Pixel confirmed a large gain on the Pforzheim queries. It also
showed a nearby case in Birkenfeld that still needs a full district lookup.
All 144 paired queries returned the same city, way ID and speed limit across
builds. All queries finished within one second. The maximum query time was
576 ms before and 330 ms after.

| Location | First (ms) | Repeated (ms) | Moving (ms) | Moving p95 (ms) |
| --- | ---: | ---: | ---: | ---: |
| Pforzheim | 497.01 → 251.22 | 257.96 → 11.97 | 245.47 → 10.39 | 251.82 → 25.51 |
| Birkenfeld | 73.92 → 68.13 | 16.30 → 11.35 | 256.20 → 262.22 | 263.04 → 315.68 |
| Neuenbürg | 61.29 → 59.94 | 18.89 → 15.66 | 18.25 → 10.54 | 24.31 → 19.66 |

The Pforzheim moving median improved 23.6×. City resolution fell from 195.50
to 1.77 ms and the road candidate query fell from 37.02 to
5.09 ms. Both figures are independent stage medians.

In Birkenfeld the first 10 m step crosses the simplified Enzkreis boundary.
At the starting point both map representations contain the fix. At all eight
offsets the 96-point district polygon misses it, while the 3,384-point
polygon in `areas` contains it. The detailed lookup correctly restores
`Birkenfeld (Enzkreis)`. Its city stage took 193.59 → 203.76 ms. The next
optimization target is retrieving those containing polygons without reloading
the broad nearby-place window, while preserving the ordered 512-row limit
and place counts. Skipping the full lookup here would lose the district.

The 100-event sign batch took **4,003 → 374 ms** (10.7×) including SQLite
persistence. All eight batches preserved event order and reproduced the
stored 167,364-byte body on retry. Enqueue time and network transfer were
excluded. These were synthetic sightings in a private test database.

The [paired measurements](MOBILE_RUNTIME_PERFORMANCE_2026-12-13.pixel.csv)
include each query, its matched result, city and road candidate timings
and all four pairs of batch preparation times.

### iPhone 14 Pro

Both signed builds compiled for the physical iPhone. The separate
`.CityLookupTests` app received the same map and cases. The phone required
an unlock before Xcode could start the tests. The iPhone timings below
come from the simulator.

### Device methodology

The Pixel ran the arm64 debug test host, using the baseline production
sources from `4c5dd9c2` and the changed build with the same packaging
exclusion. The order was two baseline passes, four changed passes and two
more baseline passes. Each pass launched a new instrumentation process.
The production YouSpeed app and its data were left alone.

For each build and location the table shows medians of four first queries,
eight repeats at the same coordinate, and 32 queries at nearby coordinates.
Moving p95 uses the nearest rank. The moving replay used a separate reader
and the same three locations and parameters as the fixed test below. For
each location it queried the starting point then added `i × 0.00009°` to
the initial latitude for `i = 1…8`, leaving longitude fixed. Only the eight
offsets contribute to the moving times. These are synthetic inputs to the
lookup service. The measurements exclude camera inference, display latency,
GPS acquisition and network work.

## Simulator and emulator measurements

Median query time in milliseconds on the October 27 packed Baden-Württemberg map.
Each pair shows the baseline followed by the changed code. The tests time a
speed-limit lookup, including city resolution. They exclude camera inference,
UI updates and network work.

| Test location | iPhone first | iPhone repeated | Android first | Android repeated |
| --- | ---: | ---: | ---: | ---: |
| Pforzheim | 211.883 → 69.396 | 156.809 → 1.550 | 325.785 → 149.813 | 230.460 → 5.855 |
| Birkenfeld | 78.773 → 54.945 | 1.617 → 1.242 | 67.605 → 61.311 | 8.625 → 5.159 |
| Neuenbürg | 81.677 → 50.494 | 3.947 → 1.743 | 53.700 → 56.055 | 10.783 → 7.131 |

The largest gain was the repeated Pforzheim query, about 101× on iPhone and
39× on Android. The other repeated queries improved by 1.3× to 2.3×. The
first Android lookup in Neuenbürg took 2.4 ms longer in this small sample.

- The iOS 26.5 Simulator ran `CityLookupPublicationRegressionTests.testStagedFullRegionalColdAndWarmCityLookupsStayBelowOneSecond` with radius 40 m and a maximum of 64 candidates. The comparison used 3 runs in the original order and 10 runs in reverse order, with one first and three repeated samples per location per run.
- The Android API 36 emulator ran `CityContextInstrumentedTest.fullPackedPforzheimAndNeuenbuergLookupsStayWithinTheGpsInterval` with radius 120 m and a maximum of 1,200 candidates. Three runs each used one first and two repeated samples per location. The baseline was the existing isolated debug app. The updated build targeted arm64.
- Both platforms used the three coordinates in the Android test in the same order. iPhone opens a new reader per location. Android reuses one reader across the three locations. First means the first query at a location, with no attempt to clear the OS file cache. Compare within each platform. These figures do not predict whole-app or physical-phone speed.

## Shared reader replay

The [native benchmark](../benchmarks/packed-runtime/README.md) ran in Release
mode on Apple silicon against the same map, with two timed passes after the
initial pass. The reference was commit `4c5dd9c2`. Every query matched its
baseline row count and typed result hash.

| SQL workload | Rows per pass | Median before → after | p95 before → after | Result hash |
| --- | ---: | ---: | ---: | --- |
| 586 dispersed probes | 8,163 | 8.44 → 8.39 ms | 19.81 → 19.64 ms | `0d867bc541b01624` |
| 4,688 nearby probes | 36,101 | 1.334 → 0.025 ms | 7.02 → 6.79 ms | `2b005f8c39c8b63e` |

The dispersed probes come from [corpus.py](../scripts/map/runtime_storage/corpus.py).
For the nearby replay, replace each probe with eight queries of radius 50 m,
at the same longitude and latitude plus `i × 0.00009°` for `i = 0…7`, rounded
to seven decimal places. This synthetic sequence exercises overlapping search
windows. Geometry block misses fell from 73,023 to 12,759 over the three passes.
Eight retained readers reproduced the dispersed hash with 49.2 MiB observed
incremental RSS, including cache overhead.

## Sign-upload batch preparation

The stores now count the empty envelope once and add the canonical UTF-8 size
of each event and separator. They serialize the selected batch once for
persistence and reuse the exact body on retry. A host comparison of just the
old and new construction loops used 100 copies of the shared sighting fixture
with distinct event IDs. Both produced identical 167,361-byte bodies. Median
construction time was 4,989 → 256 ms in optimized Swift (three runs) and 452 → 24.7 ms
on the Kotlin JVM (five runs). SQLite and transport were excluded. The gain
depends on batch size.

## Verification

The selected suites passed on the iPhone simulator (48 tests) and Android
emulator (41 tests). The Android JVM suite passed 947 tests and skipped two
with optional fixtures absent. All 15 shared reader tests, the Swift collection
checks and all 39 speed-limit reference scenarios passed. The reference-policy
hashes and both app pins remained unchanged.

## Android packaging

A separate packaging check found 1,445 Git-ignored survey files, including
private routes, in the local arm64 debug APK. The new filter excludes
`shared/survey/reference-routes/` from Android assets. After repackaging,
the APK went from 2,024,414,603 to 553,978,551 bytes and retained all other
asset paths. The original survey files remain on disk. This finding applies
to the local build. The timing comparisons above measure lookup work only.
