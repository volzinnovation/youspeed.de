#!/usr/bin/env python3
"""Materialize five-frame development clips from the allowed A2D2 captures."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import io
import json
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

if __package__:
    from . import fetch_a2d2_subset as source
else:
    import fetch_a2d2_subset as source

CAPTURES = {
    "20180807_145028": 5,
    "20180810_142822": 5,
    "20181008_095521": 5,
    "20181016_082154": 5,
    "20181016_125231": 4,
}
ROAD = {"RD normal street", "Drivable cobblestone"}
BACKGROUND = {"Sky", "Buildings", "Sidewalk", "Nature object", "Non-drivable street"}
WIDTH = 640
FRAMES = 5


def sha(content):
    return hashlib.sha256(content).hexdigest()


def camera_time(pair, objects):
    payload = source.object_bytes(objects[pair["camera_info"]])
    meta = json.loads(payload)
    if meta["cam_name"] != "front_center" or type(meta["cam_tstamp"]) is not int:
        raise ValueError("Invalid source camera timestamp")
    return dict(pair, camera_us=meta["cam_tstamp"], camera_sha256=sha(payload))


def choose(capture_plan, count, fetch_workers):
    capture, objects, pairs, _ = capture_plan
    results = []
    for ordinal in range(count):
        middle = len(pairs) * (ordinal + 1) // (count + 1)
        options = []
        for radius in (15, 50):
            low = max(0, middle - radius)
            region = pairs[low:middle + radius + 1]
            timed = list(fetch_workers.map(lambda p: camera_time(p, objects), region))
            if any(b["camera_us"] <= a["camera_us"] for a, b in zip(timed, timed[1:])):
                raise ValueError(f"{capture}: timestamp order differs from frame order")
            for i in range(len(timed) - FRAMES + 1):
                window = timed[i:i + FRAMES]
                gaps = [(b["camera_us"] - a["camera_us"]) / 1e6 for a, b in zip(window, window[1:])]
                if min(gaps) >= 0.1 and max(gaps) <= 2.5 and 1.0 <= sum(gaps) <= 8.0:
                    options.append((abs(low + i + FRAMES // 2 - middle), i, window))
            if options:
                break
        if not options:
            raise ValueError(f"{capture}: no timestamp-qualified window near sample {ordinal + 1}")
        results.append(min(options)[2])
    for earlier, later in zip(results, results[1:]):
        if later[0]["camera_us"] - earlier[-1]["camera_us"] < 10_000_000:
            raise ValueError(f"{capture}: clips overlap or are less than ten seconds apart")
    return results


def materialize(job, output, palette):
    clip_id, index, pair, objects = job
    rgb_bytes = source.object_bytes(objects[pair["rgb"]])
    mask_bytes = source.object_bytes(objects[pair["label"]])
    with Image.open(io.BytesIO(rgb_bytes)) as file:
        rgb = np.asarray(file.convert("RGB"))
    with Image.open(io.BytesIO(mask_bytes)) as file:
        colors = np.asarray(file.convert("RGB"), dtype=np.uint32)
    if rgb.shape != colors.shape:
        raise ValueError("RGB and source annotation dimensions disagree")
    height, width = rgb.shape[:2]
    shape = WIDTH, round(WIDTH * height / width)
    rgb = cv2.resize(rgb, shape, interpolation=cv2.INTER_AREA)
    packed = (colors[..., 0] << 16) | (colors[..., 1] << 8) | colors[..., 2]
    tri = np.full(packed.shape, 255, dtype=np.uint8)
    for color, category in palette:
        tri[packed == color] = category
    mask = cv2.resize(tri, shape, interpolation=cv2.INTER_NEAREST_EXACT)
    paths = {kind: f"{clip_id}/{kind}-{index:02}.png" for kind in ("image", "reference")}
    Image.fromarray(rgb).save(output / paths["image"])
    Image.fromarray(mask).save(output / paths["reference"])
    return dict(pair, index=index,
                rgb_sha256=sha(rgb_bytes), label_sha256=sha(mask_bytes),
                paths=paths, artifact_sha256={k: sha((output / p).read_bytes()) for k, p in paths.items()},
                road_pixels=int(np.count_nonzero(mask == 1)), known_pixels=int(np.count_nonzero(mask != 255)))


def run(output):
    output.mkdir()
    class_url = source.BASE + source.PREFIX + "class_list.json"
    class_payload = source.curl(class_url, 100_000)
    class_map = json.loads(class_payload)
    if not (ROAD | BACKGROUND) <= set(class_map.values()):
        raise ValueError("Missing classes in the A2D2 palette")
    palette = [(int(code[1:], 16), int(name in ROAD))
               for code, name in class_map.items() if name in ROAD | BACKGROUND]
    clips = []
    jobs = []
    with ThreadPoolExecutor(max_workers=10) as inventory_workers, ThreadPoolExecutor(max_workers=24) as fetch_workers:
        plans = inventory_workers.map(source.inventory, CAPTURES)
        windows = list(inventory_workers.map(
            lambda p: (p, choose(p, CAPTURES[p[0]], fetch_workers)), plans))
        for (capture, objects, _, _), chosen in windows:
            for frames in chosen:
                clip_id = f"clip-{len(clips) + 1:02}"
                (output / clip_id).mkdir()
                clip = dict(id=clip_id, capture=capture, anchor_index=0, frames=[])
                clips.append(clip)
                jobs.extend((clip_id, index, pair, objects) for index, pair in enumerate(frames))
        print(f"Selected {len(clips)} nonoverlapping timestamp-qualified windows", flush=True)
        seen_images = set()
        for job, frame in zip(jobs, fetch_workers.map(lambda j: materialize(j, output, palette), jobs)):
            clip = clips[int(job[0].split("-")[1]) - 1]
            if frame["rgb_sha256"] in seen_images:
                raise ValueError("Duplicate original RGB bytes in the selected clips")
            seen_images.add(frame["rgb_sha256"])
            clip["frames"].append(frame)
    metadata = dict(dataset="A2D2", clip_count=len(clips), frame_count=len(jobs),
                    allowed_captures=CAPTURES, reference_palette_sha256=sha(class_payload),
                    road_classes=sorted(ROAD), background_classes=sorted(BACKGROUND),
                    scope="development", license="CC BY-ND 4.0", clips=clips)
    (output / "manifest.json").write_text(json.dumps(metadata, indent=2) + "\n")
    print(f"Frozen {len(clips)} clips, {len(jobs)} source-bound exposures", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    run(parser.parse_args().output)
