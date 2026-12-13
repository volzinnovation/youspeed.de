# Packed road reads in Baden-Württemberg, 13 December 2026

The largest gain came from reducing how much data the phones have to decode
on a cache miss. Previously, a request for one 4 KiB SQLite page could inflate
256 KiB. New context and geometry packs use independent 8 KiB Zstandard
frames at level 12. The shared reader also keeps up to 64 KiB of sampled way
IDs from its opening integrity check. These narrow the search for an exact
geometry record within the existing memory budget.

## What changed for reads

The host benchmark runs the production C++ SQLite VFS, road candidate SQL
and geometry lookup. Times below are milliseconds per query. Nearby probes
often hit the cache already, so the improvement shows up most clearly in
the slower queries.

| Workload | Statistic | 256 KiB, previous reader | 8 KiB, new reader | Speedup |
|---|---|---:|---:|---:|
| 586 dispersed probes | First pass median | 8.542 | 0.420 | 20.3× |
| | Warm median | 8.490 | 0.417 | 20.4× |
| | Warm p95 | 19.770 | 0.933 | 21.2× |
| | Warm p99 | 26.338 | 1.187 | 22.2× |
| 4,688 nearby probes | First pass median | 0.0266 | 0.0239 | 1.12× |
| | Warm median | 0.0275 | 0.0238 | 1.15× |
| | Warm p95 | 7.064 | 0.330 | 21.4× |
| | Warm p99 | 12.549 | 0.540 | 23.2× |

Across opening and three passes, the reader requested 5,177,283,567 versus
319,212,959 bytes through `pread` for dispersed queries, a 16.2× reduction.
For nearby queries the totals were 4,184,260,240 and 265,527,223 bytes.
The operating system may serve these reads from memory. Opening the dispersed
workload averaged 7.69 ms before and 6.97 ms after.

The [host results](../benchmarks/packed-runtime/results/bw-8k-2026-12-13.json)
include all four pairs, hashes, row counts, file sizes and memory checks.
The table averages each percentile from pairs 3 and 4, run in opposite orders
after emulator activity subsided. Pairs 1 and 2 ran under variable host load.
Each process ran a first pass and two warm passes. The OS file cache was
left intact. These measurements cover storage queries only.

## Size and compatibility

| Bytes | Previous | New |
|---|---:|---:|
| Context | 804,040,013 | 962,711,164 |
| Geometry | 60,413,284 | 62,580,615 |
| Installed including nodes | 885,658,829 | 1,046,497,311 |
| Download including nodes | 868,339,526 | 1,028,832,673 |

The cost for this region is **18.5% more download data** and **18.2% more
installed storage**. Download totals use the native context and gzipped
geometry and sign nodes. Sign nodes are unchanged. Optional coverage and
penalty files are excluded.

The [format contract](../shared/packed-runtime/FORMAT.md) requires reader
capability 1.7 for newly generated bundles. Both apps still open 1.6 bundles
and benefit from the sampled geometry index. The smaller frames require a
fresh immutable generation. Older clients reject the new manifest before
download. App marketing versions are unchanged. A new generation changes
the correction basis and requires the usual physical-device release checks.

## Generation and correctness

The builder streams geometry into compression, batches independent frames
into 256 KiB jobs and checks source rows and packed records in numeric ID
order. It compares every JSON byte and validates record and index checksums.

* On the same legacy file, exhaustive Python geometry verification took
  94.60 s with one binary search per way and 4.24 s with the ordered scan.
  The new verifier took 4.24 s and 4.60 s on the 8 KiB file.
* Single runs of geometry plus context generation took 164.64 s and 158.66 s
  respectively under varying load. These exclude release packaging and QA.
  The measurements do not establish an end-to-end build speedup.
* The native reader returned identical IDs and UTF-8 bytes for all 1,085,790
  geometries. The builder preserved all 49 original table counts and metadata
  values. Both layouts matched the source SQLite row counts and typed hashes
  for every probe, with 8,163 dispersed and 36,101 nearby rows per pass.
* Eight open native readers reproduced the dispersed result. Observed
  incremental RSS across snapshots was 46.84 MiB, below the 56 MiB pool
  target. This measurement excludes the rest of the app and does not
  establish peak process memory.

## App checks

Each platform ran both layouts with one test build. These checks preceded
the final sampled index optimization and separate city lookup changes. The
host results above include the final index. No physical phone was used.

On the [iPhone 17 simulator](../benchmarks/packed-runtime/results/bw-8k-2026-12-13.iphone.csv)
(arm64, iOS 26.5, Debug), three runs each exercised 11 locations with a
fresh service per location and three repeats. All 132 queries per layout
returned the expected city and a way within one second. The legacy layout
ran first. Median service query times varied by location.

| Location | First query, ms | Repeat, ms |
|---|---:|---:|
| Pforzheim | 70.240 → 28.185 | 2.043 → 1.680 |
| Neuenbürg | 82.810 → 31.523 | 2.335 → 2.177 |
| Birkenfeld origin | 74.876 → 46.232 | 1.718 → 2.161 |
| Eight points 10–80 m north of Birkenfeld origin | 326.796 → 61.273 | 280.251 → 27.442 |

The 10.2× repeat improvement applies to those 72 offset samples. The nine
repeats at the origin were slightly slower.

The [Android API 36 arm64 emulator](../benchmarks/packed-runtime/results/bw-8k-2026-12-13.android.csv)
returned identical cities, way IDs and speed limits on all 36 paired checks.
The first legacy attempt exceeded the one-second assertion at 1,168.55 ms
in Pforzheim. The complete retry and new run both passed. Host load changed
substantially, so these checks support correctness only.

## Reproduction

Use the historical 27 October Baden-Württemberg `work/source.sqlite` with
the SHA-256 in the host results. This fixture includes historical sign
sources and is for benchmarking only. Use separate empty directories for
the baseline at `722daf14b1dd323463752c407ac3a3a3231c2f5b` and the current
code. Run `build_geometry` and `build_context` from each revision's
`scripts/map/packed_runtime.py` against the same read-only source, using
generation `2026-10-27-packed-v1` and the companion basenames in the results.

Build the [benchmark](../benchmarks/packed-runtime/README.md) at each
revision in Release mode. The comparison used macOS arm64, SQLite 3.51.0
and libzstd 1.5.7. Generate the dispersed CSV with
`python3 scripts/map/runtime_storage/corpus.py --source SOURCE.sqlite --output dispersed.csv`.
Generate the nearby CSV from those probes with Python.

```python
import csv

with open("dispersed.csv", newline="") as src, open("moving.csv", "x", newline="") as dst:
    writer = csv.writer(dst)
    for row in csv.DictReader(src):
        for i in range(8):
            writer.writerow((round(float(row["lat"]) + i * 0.00009, 7), row["lon"], 50))
```

Run `source-sqlite SOURCE.sqlite - QUERIES.csv 2` as the reference and
`context-packed CONTEXT.yspc WAYS.yspg QUERIES.csv 2` with each matching
reader and bundle. Compare every entry in `query_results` against the
reference before interpreting latency. Use `pool-context-packed` with
the dispersed CSV and a final argument of `8` for the retained reader check.
