# Production packed runtime, version 1

An immutable generation has three verified files: a queryable context pack,
packed way geometry, and generic speed-sign nodes. Corrections are a separate
writable store. This changes storage, not SQL lookup semantics or the protected
speed-reference policy. SQLite remains a query engine; its base page image is
compressed inside the context pack and is never inflated into a permanent raw
database on either phone.

Context and geometry use the same little-endian 128-byte header. All offsets
and products must be checked for overflow and file bounds before reading.

| Offset | Type | Meaning |
|---|---|---|
| 0 | bytes[8] | Context `YSPCTX1\0`; geometry `YSPGEO1\0` |
| 8 | u32 | Version, 1 |
| 12 | u32 | Endian marker, 0x01020304 |
| 16 | u32 | Header bytes, 128 |
| 20 | u32 | Uncompressed block bytes, 8192 for new builds. Legacy packs use 262144. |
| 24 | u64 | Logical uncompressed payload bytes |
| 32 | u64 | Block count, ceil(logical bytes / block bytes) |
| 40 | u64 | Absolute block directory offset |
| 48 | u64 | Absolute compressed data offset |
| 56 | u64 | Exact physical file bytes |
| 64 | u64 | Geometry index count, 0 for context |
| 72 | u64 | Absolute geometry index offset, 128 for geometry, 0 for context |
| 80 | u32 | CRC32 of block directory bytes |
| 84 | u32 | CRC32 of geometry index bytes, 0 for context |
| 88 | u32 | CRC32 of header bytes 0 through 87 |
| 92 | u32 | Codec, 1 = zlib (legacy fixtures), 2 = Zstandard (production) |
| 96 | bytes[32] | Original source SQLite SHA-256, binary digest |

Each block directory entry is 24 bytes: relative compressed-data offset u64,
compressed size u32, uncompressed size u32, uncompressed CRC32 u32, reserved u32
(must be zero). Every block is an independent stream/frame in its declared codec.
New builds use independent 8 KiB Zstandard level 12 frames for both context
and geometry. A typical 4 KiB SQLite page miss now needs at most two pages
of decompression. The v1 record layout and checksums are unchanged. Readers
accept 4, 8 and 16 KiB blocks with codec 2 and the original 256 KiB blocks
with codec 1 or 2. Read the size separately for each file. Frames declare
their exact content size and use a window no larger than the block size.
Readers reject dictionary frames, unknown content sizes and oversized windows.
Only the final block can be shorter than the configured block size. Empty
context images are rejected. Directory entries are contiguous in logical order
and physical encoded ranges must be nonoverlapping. No mmap is used. A handle's
decompressed block cache is explicitly bounded (context default 2 MiB, geometry
default 512 KiB). At 8 KiB that holds 256 context and 64 geometry blocks.
The reader checks directory bounds and CRC in one sequential pass without
retaining the complete directory. Random index reads use bounded pread pages.

Each geometry index entry is 24 bytes: original positive signed 64-bit OSM way
ID, logical payload offset u64, UTF-8 JSON bytes u32, record CRC32 u32. Entries
are strictly increasing by numeric way ID. Payloads concatenate the exact
original `way_geom.points_json` bytes, preserving source coordinate order,
precision and JSON spelling. This first production version prioritizes exact
lookup behavior and lossless source reconstruction. It can evolve to another
lossless geometry codec under a new format version.

During the mandatory geometry index check, the reader retains the first
way ID at a stride of at least 128 entries. The stride increases on large
regions to keep at most 8,192 samples. A lookup uses those IDs to narrow
the on-disk binary search and still requires an exact record match. The
512 KiB auxiliary geometry budget covers 64 KiB of samples, 384 KiB of
index pages and 64 KiB of verified recent records. Samples live only in
the open handle. This optimization also applies to legacy packs.

The context logical payload is a complete read-only SQLite page image. Its
original tables, joins, restrictions, indexes and provenance remain queryable.
`way_geom` becomes a view over a small `ysp_geometry_keys` table containing the
original geometry row identities and any non-payload columns. Its `points_json`
column calls `ysp_way_points_json(CAST(way_id AS TEXT))` against the companion
geometry pack. This preserves missing-row join behavior. The scalar must be
registered before validation/queries, and a missing/corrupt companion prevents
activation. Existing table capability checks must admit this view.

Metadata keys are `packed_geometry_version=1`, `packed_geometry_file`,
`packed_geometry_sha256` (installed geometry bytes), and `packed_generation`.
The manifest format is `youspeed.v4.bundle.manifest`, schema version 1, minimum
packed-reader compatibility level 1.7 for small blocks. The v4 gate is
independent of the marketing version. Older readers reject new manifests
before download. The 1.7 reader also accepts published 1.6 bundles with
256 KiB frames. Legacy v3 manifests use the actual app version. Future
reader requirements remain rejected.

The builder records `min_app_version: 1.7` and sets both
`source.packed_storage.context_codec` and `geometry_codec` to
`zstd-12-independent-8KiB-frames`. Existing 1.6 manifests keep their
original `zstd-15-independent-256KiB-frames` metadata. Generate a fresh
immutable release for a layout change. The context metadata binds the
companion hash, and repacking changes the correction basis described below.
The `db` artifact is the context pack and `packed_base` contains
`version:1`, `roads:BundleArtifact`, and `nodes:BundleArtifact`. Artifact byte
counts and SHA-256 follow the existing installed/download distinction.
When a context exceeds the release asset limit, `db_parts` lists ordered byte
ranges of the same context container. The complete `db` retains its size and
SHA-256, with its URL omitted. Each part and the concatenated context are
verified before install.
V4 catalogs/releases are separate from existing V3 URLs. All dependencies must
verify before generation activation; V3 SQL deltas cannot mutate packed data.

## Native ABI

The shared header is `shared/runtime-storage-prototype/packed_runtime.h`.
Handles are thread-safe for read calls; callers retain them until SQLite/cursor
operations have stopped. Errors are written into caller-owned
buffers. Strings are malloc-owned and freed by `ysp_packed_free`.

```c
void* ysp_context_open(const char* path, uint64_t cache_bytes, char* error, size_t error_size);
uint64_t ysp_context_size(void* handle);
// Returns bytes read, 0 at EOF, -1 on error. Read requests may cross blocks.
int64_t ysp_context_read(void* handle, uint64_t offset, void* output, size_t bytes,
                         char* error, size_t error_size);
void ysp_context_close(void* handle);
void* ysp_geometry_open(const char* path, uint64_t cache_bytes, char* error, size_t error_size);
char* ysp_geometry_json(void* handle, const char* decimal_way_id, char* error, size_t error_size);
void ysp_geometry_close(void* handle);
void ysp_packed_free(void* memory);
// Registers the read-only SQLite VFS name "ysp-packed-v1"; 0 means success.
int ysp_register_context_vfs(void);
// Shared production SQL page-cache budget, 1536 KiB.
int ysp_sqlite_cache_kib(void);
```

On iPhone, open the context with the registered VFS and register the geometry
scalar on that connection. Android uses the same VFS through a privately linked
SQLite engine and a typed JNI cursor. The framework SQLite path cannot open the
proxy file descriptor on the tested Android release. Legacy databases and the
writable correction store retain their platform database implementations.
Explicitly disable SQLite mmap and bound its page cache to 1536 KiB on both
platforms. Android's scalar callback calls the same native geometry reader.
Generic node files retain the
existing source-complete node schema, using the bounded pread reader.

Corrections preserve source IDs, restriction JSON/raw tags, validity, provenance,
revision history and tombstones. Unknown bindings/conditions remain unresolved;
new node events require existing directed-association and passage checks. Use
the existing conditional evaluator and producer admission, not a new priority
or reference-policy rule.

The correction basis is
`ysp-base-v1:<installed context SHA-256>:<installed geometry SHA-256>:<installed node SHA-256 or absent>`.
Digests are lowercase and come from the saved, verified generation manifest.
Read that small manifest once per resource generation; do not hash the full
payload on lookup. A shared display version is insufficient for overlapping
extracts. Missing identity evidence and old version-only records cannot
authorize an override; retain their history for explicit compare-and-swap
rebase. Recognized `node-json-sha256:` and `way-rule-set-sha256:` revisions must
also match the current underlying source bytes.
