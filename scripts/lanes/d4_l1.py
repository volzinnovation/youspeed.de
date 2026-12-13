#!/usr/bin/env python3
"""Offline D4-L1 baseline: one frozen D4 forward pass and a compact road decoder."""

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
from time import perf_counter

import cv2
import numpy as np
from PIL import Image, ImageOps
import torch
from torch.nn import functional as F

if __package__:
    from . import train_a2d2_auxiliary as shared
    from .export_auxiliary_model import SharedDetectorAndLane
else:
    import train_a2d2_auxiliary as shared
    from export_auxiliary_model import SharedDetectorAndLane

ROOT = Path(__file__).resolve().parents[2]
D4_SHA256 = "f02bf99483c5ad2b79f254b1623b18593ed780c8f3c2df7051331633bb1a2a36"
INPUT_SIZE = 1024
FEATURE_LAYERS = (16, 19)
FEATURE_CHANNELS = (64, 128)
ROAD = 1
BACKGROUND = 0
UNKNOWN = 255
# Conservative A2D2 development targets. Occluders, paint, crossings and
# everything outside this mapping are ignored, including unlisted colors.
A2D2_ROAD = {"RD normal street", "Drivable cobblestone"}
A2D2_BACKGROUND = {"Sky", "Buildings", "Sidewalk", "Nature object", "Non-drivable street"}
SIGN_TENSOR_SHAPE = (1, 5, 21504)


def load_d4(checkpoint, device):
    if shared.sha256_file(checkpoint) != D4_SHA256:
        raise ValueError("Expected the pinned D4 source checkpoint used by YouSpeed 1.5")
    import ultralytics
    from ultralytics.nn.tasks import DetectionModel, yaml_model_load

    if ultralytics.__version__ != "8.4.56":
        raise ValueError("Use the pinned ultralytics==8.4.56 model definition")
    architecture = yaml_model_load("yolo26n.yaml")
    architecture["end2end"] = False
    detector = DetectionModel(architecture, nc=1, verbose=False)
    state = torch.load(checkpoint, map_location="cpu", weights_only=True)
    detector.load_state_dict(state["model"], strict=True)
    detector.names = {0: "sign"}
    return detector.to(device).eval().requires_grad_(False)


def make_head():
    # The earlier marking trial used this binary decoder. Here the feature taps
    # and supervision are road-area specific and the output has stride eight.
    return shared.AuxiliaryMarkingHead(channels=FEATURE_CHANNELS)


def full_frame(rgb):
    return shared.letterbox_rgb(rgb, size=INPUT_SIZE)


def targets(mask, transform):
    """Keep unknown pixels and letterbox padding outside the loss and metrics."""
    shape = (transform["originalHeight"], transform["originalWidth"])
    if mask.dtype != np.uint8 or mask.shape != shape or not np.isin(mask, [BACKGROUND, ROAD, UNKNOWN]).all():
        raise ValueError("Expected an aligned, single-channel road mask with values 0, 1, 255")
    width, height = transform["resizedWidth"], transform["resizedHeight"]
    left, top = transform["padLeft"], transform["padTop"]
    canvas = np.full((INPUT_SIZE, INPUT_SIZE), UNKNOWN, dtype=np.uint8)
    canvas[top:top + height, left:left + width] = cv2.resize(
        mask, (width, height), interpolation=cv2.INTER_NEAREST_EXACT)
    return torch.from_numpy(canvas == ROAD)[None], torch.from_numpy(canvas != UNKNOWN)[None]


def a2d2_colors(class_map):
    values = {}
    for names, target in ((A2D2_ROAD, ROAD), (A2D2_BACKGROUND, BACKGROUND)):
        if names - set(class_map.values()):
            raise ValueError(f"Unrecognized A2D2 classes: {sorted(names - set(class_map.values()))}")
        values.update({int(color[1:], 16): target for color, name in class_map.items() if name in names})
    return values


def a2d2_samples(path):
    _, objects, partitions, class_map = shared.validate_manifest(path)
    palette = a2d2_colors(class_map)
    for split in ("train", "validation"):
        for pair in partitions[split]:
            with Image.open(objects[pair["rgb"]]["local_path"]) as source:
                rgb = np.asarray(source.convert("RGB"))
            with Image.open(objects[pair["label"]]["local_path"]) as source:
                colors = np.asarray(source.convert("RGB"), dtype=np.uint32)
            packed = (colors[..., 0] << 16) | (colors[..., 1] << 8) | colors[..., 2]
            mask = np.full(packed.shape, UNKNOWN, dtype=np.uint8)
            for color, value in palette.items():
                mask[packed == color] = value
            yield split, pair["sequence"], rgb, mask


def cache_samples(samples, extractor, device):
    records = defaultdict(list)
    for split, group, rgb, mask in samples:
        image, transform = full_frame(rgb)
        target, valid = targets(mask, transform)
        if not bool(valid.any()):
            raise ValueError("Frame has no usable road or background supervision")
        features = extractor(image[None].to(device))
        records[split].append((group, tuple(feature.cpu() for feature in features), target, valid))
    for split in ("train", "validation"):
        known = sum(int(valid.sum()) for _, _, _, valid in records[split])
        road = sum(int(target.sum()) for _, _, target, _ in records[split])
        if not 0 < road < known:
            raise ValueError(f"{split} needs known road and known background")
    return records


@torch.no_grad()
def score(head, records, device):
    by_capture = defaultdict(Counter)
    for group, features, target, valid in records:
        logits = head(tuple(s.to(device) for s in features)).cpu()
        prediction = F.interpolate(logits, target.shape[-2:], mode="bilinear", align_corners=False)[0] >= 0
        by_capture[group].update(tp=int((prediction & target).sum()),
                                 fp=int((prediction & ~target & valid).sum()),
                                 fn=int((~prediction & target).sum()),
                                 tn=int((~prediction & ~target & valid).sum()),
                                 frames=1)
    return {
        group: dict(frames=c["frames"], counts={kind: c[kind] for kind in ("tp", "fp", "fn", "tn")},
                    road_iou=c["tp"] / (c["tp"] + c["fp"] + c["fn"])
                    if c["tp"] + c["fp"] + c["fn"] else None)
        for group, c in sorted(by_capture.items())
    }


def train_head(head, records, device, epochs, seed):
    optimizer = torch.optim.AdamW(head.parameters(), lr=0.001)
    rng = torch.Generator().manual_seed(seed)
    train = records["train"]
    for _ in range(epochs):
        for i in torch.randperm(len(train), generator=rng).tolist():
            _, features, target, valid = train[i]
            optimizer.zero_grad(set_to_none=True)
            logits = head(tuple(s.to(device) for s in features))
            loss = shared.masked_loss(logits, target[None].to(device, dtype=torch.float32),
                                      valid[None].to(device, dtype=torch.float32), 1.0)
            if not torch.isfinite(loss):
                raise ValueError("Road loss is non-finite")
            loss.backward()
            optimizer.step()


def edge_windows(width, height):
    # Geometry of TrafficSignDetectorWindow.twoEdges on the upright frame.
    whole = (0, 0, width, height)
    if width <= height:
        return [whole]
    edges = [(0, 0, height, height), (width - height, 0, width, height)]
    return edges + [whole] if width > 2 * height else edges


def decoded(output):
    signs = output[0] if isinstance(output, tuple) else output
    if signs.shape != SIGN_TENSOR_SHAPE or not bool(torch.isfinite(signs).all()):
        raise ValueError(f"Unexpected D4 sign output: {signs.shape}")
    return signs


@torch.inference_mode()
def compare_inputs(detector, head, inputs, device, repeats):
    joint = SharedDetectorAndLane(detector, head, FEATURE_LAYERS)
    rows = []
    for path in inputs:
        with Image.open(path) as source:
            rgb = np.asarray(ImageOps.exif_transpose(source).convert("RGB"))
        height, width = rgb.shape[:2]
        whole, transform = full_frame(rgb)
        whole = whole[None].to(device)
        crops = [full_frame(rgb[y0:y1, x0:x1])[0][None].to(device)
                 for x0, y0, x1, y1 in edge_windows(width, height)]
        for crop in crops:
            decoded(detector(crop))
        reference = decoded(detector(whole))
        signs, road = joint(whole)
        if not torch.equal(reference, decoded(signs)):
            raise ValueError("The added road head changed the D4 sign tensor on matched input")
        if road.shape != (1, 1, INPUT_SIZE // 8, INPUT_SIZE // 8) or not bool(torch.isfinite(road).all()):
            raise ValueError("Unexpected road score grid")

        timings = defaultdict(list)
        for repeat in range(repeats):
            arms = [
                ("v1_5_window_geometry", lambda: [detector(crop) for crop in crops]),
                ("full_frame_d4", lambda: detector(whole)),
                ("full_frame_d4_l1", lambda: joint(whole)),
            ]
            # Rotate order to spread cache/clock effects across the three arms.
            start = repeat % len(arms)
            for name, run in arms[start:] + arms[:start]:
                shared.synchronize(device)
                started = perf_counter()
                run()
                shared.synchronize(device)
                timings[name].append((perf_counter() - started) * 1000)
        rows.append({
            "image_sha256": shared.sha256_file(path),
            "transform": transform,
            "v1_5_window_top_scores": [float(decoded(detector(crop))[0, 4].max()) for crop in crops],
            "full_frame_top_score": float(reference[0, 4].max()),
            "matched_input_sign_tensor_identical": True,
            "road_logit_shape": list(road.shape),
            "forward_ms": dict(timings),
        })
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--detector", required=True, type=Path)
    parser.add_argument("--image", required=True, type=Path, action="append")
    parser.add_argument("--output-dir", required=True, type=Path)
    head_source = parser.add_mutually_exclusive_group()
    head_source.add_argument("--a2d2-manifest", type=Path)
    head_source.add_argument("--road-head", type=Path)
    parser.add_argument("--device", type=shared.training_device, default="cpu")
    parser.add_argument("--epochs", type=int, default=6)
    parser.add_argument("--repeats", type=int, default=5)
    parser.add_argument("--seed", type=int, default=38)
    args = parser.parse_args()
    if args.epochs < 1 or args.repeats < 1:
        parser.error("--epochs and --repeats must be positive")
    if any(not path.is_file() for path in args.image):
        parser.error("Every --image must be an existing image file")
    output = args.output_dir.resolve()
    if output.is_relative_to(ROOT) or output.exists():
        parser.error("Use a new output directory outside the repository")
    device, runtime = shared.configure_execution(args.device, args.seed)
    detector = load_d4(args.detector, device)
    original_state = shared.state_hash(detector)
    head = make_head().to(device)
    training = None
    head_sha256 = None
    if args.road_head:
        head_sha256 = shared.sha256_file(args.road_head)
        checkpoint = torch.load(args.road_head, map_location="cpu", weights_only=True)
        if checkpoint["detector_sha256"] != D4_SHA256 or checkpoint["feature_layers"] != FEATURE_LAYERS:
            raise ValueError("Road checkpoint is incompatible with the frozen D4 features")
        head.load_state_dict(checkpoint["head_state"], strict=True)
    if args.a2d2_manifest:
        extractor = shared.FrozenYOLOFeatures(detector, FEATURE_LAYERS)
        try:
            records = cache_samples(a2d2_samples(args.a2d2_manifest), extractor, device)
        finally:
            for handle in extractor.handles:
                handle.remove()
        before = score(head.eval(), records["validation"], device)
        train_head(head.train(), records, device, args.epochs, args.seed)
        training = {
            "manifest_sha256": shared.sha256_file(args.a2d2_manifest),
            "epochs": args.epochs,
            "train_frames": len(records["train"]),
            "validation_before_training": before,
            "validation_after_training": score(head.eval(), records["validation"], device),
            "road_classes": sorted(A2D2_ROAD),
            "background_classes": sorted(A2D2_BACKGROUND),
        }
    rows = compare_inputs(detector, head.eval(), args.image, device, args.repeats)
    if shared.state_hash(detector) != original_state:
        raise ValueError("D4 parameters or persistent buffers changed")
    output.mkdir(parents=True, exist_ok=False)
    if training is not None:
        torch.save({"head_state": head.cpu().state_dict(), "detector_sha256": D4_SHA256,
                    "feature_layers": FEATURE_LAYERS}, output / "road-head.pt")
        head_sha256 = shared.sha256_file(output / "road-head.pt")
    shared.write_json(output / "report.json", dict(
        scope="Offline development, host float32 forward timing only",
        detector_checkpoint_sha256=D4_SHA256, frozen_detector_state_sha256=original_state,
        feature_layers=FEATURE_LAYERS, road_parameters=sum(p.numel() for p in head.parameters()),
        runtime=runtime, training=training, road_head_sha256=head_sha256, input_controls=rows))


if __name__ == "__main__":
    main()
