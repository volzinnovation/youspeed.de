#!/usr/bin/env python3
"""Reconcile the pinned StreetShots source snapshot for the D4-L1 road pilot."""

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path

REVISION = "f32ff299137fe4a51518cf1eb9454012ce31b9ba"
METADATA_SHA256 = "7b7d804ba5c5e82b0db53a2dceca193eedc970bf63faf3851ffbc0ae113dc3ab"
SOURCE_COUNTS = {"dataset": 19709, "frame": 44755, "mobile": 2630, "panoramax": 28913}
SOURCE_TYPES = {
    ("panoramax", "detector"): "frame",
    ("dataset", "classificator"): "dataset",
    ("mobile", "classificator"): "mobile",
    ("panoramax", "classificator"): "panoramax",
}


def inventory(metadata):
    digest = hashlib.sha256()
    ids = set()
    counts = defaultdict(Counter)
    identities = defaultdict(Counter)
    with metadata.open("rb") as stream:
        for line in stream:
            digest.update(line)
            row = json.loads(line)
            source = SOURCE_TYPES[(row["source"], row["task"])]
            sample = row["sample_id"]
            if sample in ids:
                raise ValueError(f"Duplicate snapshot sample ID: {sample}")
            ids.add(sample)
            summary = counts[source]
            summary["rows"] += 1
            summary[f"status_{row['status']}"] += 1
            summary[f"visibility_{row.get('visibility', 'unspecified')}"] += 1
            summary[f"label_origin_{row['label_origin']}"] += 1
            if row.get("media_verified") is not True:
                continue
            summary["verified_media"] += 1
            if source != "frame":
                continue

            summary["sign_detector_sidecars"] += bool(row.get("annotation_sha256"))
            summary["provisional_groups"] += row.get("group_status") == "provisional"
            summary["with_capture_time"] += bool(row.get("capture_at"))
            summary["with_explicit_sequence_id"] += bool(row.get("sequence_id"))
            if row["status"] != "active" or row.get("visibility") != "anyone":
                continue
            summary["public_full_frame_candidates"] += 1
            identities["media_sha256"][row["sha256"]] += 1
            identities["picture_id"][row["picture_id"]] += 1
            identities["provisional_group_id"][row["group_id"]] += 1
            if pixel_digest := row.get("pixel_sha256"):
                identities["pixel_sha256"][pixel_digest] += 1
    if digest.hexdigest() != METADATA_SHA256:
        raise ValueError("Metadata bytes don't match the pinned StreetShots snapshot")
    if {source: row["rows"] for source, row in counts.items()} != SOURCE_COUNTS:
        raise ValueError("Source counts don't reconcile with the snapshot manifest")
    return {
        "snapshot_revision": REVISION,
        "metadata_sha256": digest.hexdigest(),
        "rows": len(ids),
        "sources": {source: dict(row) for source, row in counts.items()},
        "public_full_frame_identities": {
            key: {
                "rows_with_identity": sum(values.values()),
                "distinct": len(values),
                "shared_identities": sum(count > 1 for count in values.values()),
                "rows_sharing_identity": sum(count for count in values.values() if count > 1),
            }
            for key, values in identities.items()
        },
        "road_training_rows_verified": 0,
        "temporal_links_verified": 0,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("metadata", type=Path)
    args = parser.parse_args()
    print(json.dumps(inventory(args.metadata), sort_keys=True, indent=2))


if __name__ == "__main__":
    main()
