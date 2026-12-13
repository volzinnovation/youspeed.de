#!/usr/bin/env python3
"""Run offline teachers and score a frozen development-only road-label cohort."""

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
from time import perf_counter

import cv2
import numpy as np
from PIL import Image

if __package__:
    from .select_d4_l1_label_clips import CAPTURES, FRAMES
else:
    from select_d4_l1_label_clips import CAPTURES, FRAMES

YOLO_SHA = "cd66a3e0087a7258ae07768cc02cb742eed93865727ae4c9baf969b8fa190696"
SAM2_SHA = "48c14467e5cf9e51870511feb72c89688e82dd74523142c0538b663e193ac2a7"
SAM3_REVISION = "3c879f39826c281e95690f02c7821c4de09afae7"
YOLO_ADMIT_CONFIDENCE = 0.70
REDETECT_IOU = 0.45


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def ensure_sha(path, expected):
    if digest(path) != expected:
        raise ValueError(f"Incorrect bytes for {path.name}")


def load_cohort(root):
    manifest_path = root / "manifest.json"
    manifest = json.loads(manifest_path.read_text())
    clips = manifest["clips"]
    membership = Counter(clip["capture"] for clip in clips)
    if manifest["scope"] != "development" or membership != CAPTURES or len(clips) != sum(CAPTURES.values()):
        raise ValueError("Expected the frozen development cohort only")
    for ordinal, clip in enumerate(clips, start=1):
        clip_id = f"clip-{ordinal:02}"
        if clip["id"] != clip_id or clip["anchor_index"] != 0 or len(clip["frames"]) != FRAMES:
            raise ValueError("Invalid frozen clip membership or anchor")
        for index, frame in enumerate(clip["frames"]):
            expected = {kind: f"{clip_id}/{kind}-{index:02}.png" for kind in ("image", "reference")}
            if frame["index"] != index or frame["paths"] != expected:
                raise ValueError("Frame artifact is outside the frozen clip or frame order")
    return clips, digest(manifest_path)


def asset(root, row, kind):
    path = root / row["paths"][kind]
    ensure_sha(path, row["artifact_sha256"][kind])
    with Image.open(path) as image:
        return np.array(image)


def result_path(output, clip, index):
    return output / clip / f"{index:02}.png"


def save_probability(path, probability):
    if not np.isfinite(probability).all() or probability.ndim != 2:
        raise ValueError("Invalid prediction")
    encoded = np.rint(np.clip(probability, 0, 1) * 65535).astype(np.uint16)
    Image.fromarray(encoded).save(path)


def probability(path):
    with Image.open(path) as image:
        return np.asarray(image, dtype=np.float32) / 65535


def sigmoid(values):
    return 1 / (1 + np.exp(-np.clip(values, -30, 30)))


def yolo(root, clips, output, weights):
    import onnxruntime as ort

    ensure_sha(weights, YOLO_SHA)
    options = ort.SessionOptions()
    options.intra_op_num_threads = 4
    session = ort.InferenceSession(str(weights), sess_options=options, providers=["CPUExecutionProvider"])
    mean = np.array([.485, .456, .406], dtype=np.float32)
    std = np.array([.229, .224, .225], dtype=np.float32)
    for clip in clips:
        (output / clip["id"]).mkdir()
        for frame in clip["frames"]:
            rgb = asset(root, frame, "image")
            h, w = rgb.shape[:2]
            scale = min(640 / h, 640 / w)
            rh, rw = round(h * scale), round(w * scale)
            top, left = (640 - rh) // 2, (640 - rw) // 2
            canvas = np.full((640, 640, 3), 114, dtype=np.uint8)
            canvas[top:top + rh, left:left + rw] = cv2.resize(rgb, (rw, rh), interpolation=cv2.INTER_AREA)
            tensor = ((canvas.astype(np.float32) / 255 - mean) / std).transpose(2, 0, 1)[None]
            scores = session.run(["drive_area_seg"], {"images": tensor})[0][0]
            if scores.shape != (2, 640, 640) or scores.min() < 0 or scores.max() > 1:
                raise ValueError("Unexpected YOLOP road-output shape or score range")
            scores = scores[:, top:top + rh, left:left + rw]
            score = 0.5 + 0.5 * (scores[1] - scores[0])
            save_probability(result_path(output, clip["id"], frame["index"]), cv2.resize(score, (w, h)))
        print(f"YOLOP {clip['id']}", flush=True)
    return dict(model="hustvl/YOLOP", revision="8d8f68df318c71f01d6f813c024df646c7d1978f",
                weights_sha256=YOLO_SHA, runtime=f"ONNX Runtime {ort.__version__}", device="cpu",
                preprocessing="640-square RGB gray-114 letterbox, ImageNet normalization; source canvas unpadded",
                scores="argmax and margin of the two sigmoid scores; uncalibrated")


def track(model, processor, video, mask, device):
    state = processor.init_video_session(video=video, inference_device=device, processing_device="cpu")
    processor.add_inputs_to_inference_session(inference_session=state, frame_idx=0, obj_ids=1, input_masks=mask)
    scores = {}
    for prediction in model.propagate_in_video_iterator(state, start_frame_idx=0):
        logits = processor.post_process_masks([prediction.pred_masks.cpu()], [mask.shape], binarize=False)[0]
        scores[prediction.frame_idx] = sigmoid(logits.reshape(mask.shape).float().numpy())
    if set(scores) != set(range(len(video))):
        raise ValueError("Incomplete tracker propagation")
    return scores


def overlap(a, b):
    union = np.count_nonzero(a | b)
    return np.count_nonzero(a & b) / union if union else 1.0


def rediscover(video, scores, yolo_masks, model, processor, detector, concepts, device):
    for index in range(1, len(video)):
        base = yolo_masks[index]
        if not base.any() or overlap(scores[index] >= 0.5, base) >= REDETECT_IOU:
            continue
        inputs = concepts(images=Image.fromarray(video[index]), text="drivable road surface",
                          return_tensors="pt").to(device)
        detected = concepts.post_process_instance_segmentation(
            detector(**inputs), threshold=0.5, mask_threshold=0.5, target_sizes=[base.shape])[0]
        masks = detected["masks"].cpu().numpy().astype(bool)
        winner = max(masks, key=lambda candidate: overlap(candidate, base), default=None)
        if winner is None or overlap(winner, base) < REDETECT_IOU:
            return dict(frame=index, accepted=False)
        updated = track(model, processor, video[index:], winner, device)
        scores.update({index + offset: value for offset, value in updated.items()})
        return dict(frame=index, accepted=True)
    return None


def sam(root, clips, output, model_dir, device, arm, yolo_dir=None, sam3_sha=None):
    import torch
    import transformers

    torch.set_num_threads(4)
    if arm == "sam2":
        from transformers import Sam2VideoModel as Tracker, Sam2VideoProcessor as Processor
        repository, revision, weights_sha = "facebook/sam2.1-hiera-tiny", "de431c4043854a71d8101e17995dfe596bf101a5", SAM2_SHA
    else:
        from transformers import Sam3Model, Sam3Processor
        from transformers import Sam3TrackerVideoModel as Tracker, Sam3TrackerVideoProcessor as Processor
        repository, revision, weights_sha = "facebook/sam3", SAM3_REVISION, sam3_sha
    ensure_sha(model_dir / "model.safetensors", weights_sha)
    model = Tracker.from_pretrained(model_dir, local_files_only=True).to(device).eval()
    processor = Processor.from_pretrained(model_dir, local_files_only=True)
    if arm == "sam3":
        detector = Sam3Model.from_pretrained(model_dir, local_files_only=True).to(device).eval()
        concepts = Sam3Processor.from_pretrained(model_dir, local_files_only=True)
    redetections = {}
    with torch.inference_mode():
        for clip in clips:
            (output / clip["id"]).mkdir()
            video = np.stack([asset(root, frame, "image") for frame in clip["frames"]])
            mask = asset(root, clip["frames"][0], "reference") == 1
            if not mask.any():
                raise ValueError(f"{clip['id']} has no positive pixels in its frozen mask prompt")
            scores = track(model, processor, video, mask, device)
            if arm == "sam3":
                prior = [probability(result_path(yolo_dir, clip["id"], i)) >= 0.5 for i in range(len(video))]
                redetections[clip["id"]] = rediscover(video, scores, prior, model, processor, detector, concepts, device)
            for index, value in scores.items():
                save_probability(result_path(output, clip["id"], index), value)
            print(f"{arm.upper()} {clip['id']}", flush=True)
    return dict(model=repository, revision=revision, weights_sha256=weights_sha,
                runtime=f"Transformers {transformers.__version__}, PyTorch {torch.__version__}",
                device=device, preprocessing="Official video processor; one source-semantic mask at frame 0",
                redetections=redetections,
                scores="sigmoid of propagated mask logits; uncalibrated")


def counts(reference, proposed, admit):
    known = reference != 255
    road = reference == 1
    accepted = admit & known
    return np.array([
        np.count_nonzero(road & proposed & accepted),
        np.count_nonzero(~road & proposed & accepted),
        np.count_nonzero(road & ~proposed & accepted),
        np.count_nonzero(road & ~accepted),
        np.count_nonzero(accepted),
        np.count_nonzero(known),
        np.count_nonzero(road),
    ], dtype=np.int64)


def metrics(values):
    tp, fp, wrong_bg, road_abstain, accepted, known, road = map(int, values)
    return dict(known_pixels=known, accepted_pixels=accepted, road_pixels=road,
                wrong_road_pixels=fp, wrong_background_pixels=wrong_bg, road_abstain_pixels=road_abstain,
                coverage=accepted / known, error_on_accepted=(fp + wrong_bg) / accepted if accepted else None,
                iou=tp / (tp + fp + wrong_bg + road_abstain) if tp + fp + road else None)


def ranked_admission(confidence, size, reference):
    valid = np.flatnonzero(reference != 255)
    rank = np.argsort(-confidence.flat[valid], kind="stable")[:size]
    result = np.zeros(reference.shape, dtype=bool)
    result.flat[valid[rank]] = True
    return result


def score(root, clips, cohort_sha, prediction_dirs, report_path):
    predictions = {}
    for directory in prediction_dirs:
        receipt = json.loads((directory / "run.json").read_text())
        if receipt["cohort_sha256"] != cohort_sha or receipt["arm"] in predictions:
            raise ValueError("Predictions must belong to distinct arms on the same frozen cohort")
        predictions[receipt["arm"]] = directory
    if "yolo" not in predictions:
        raise ValueError("YOLO-only is the paired baseline")
    by_capture, by_clip = defaultdict(lambda: defaultdict(lambda: np.zeros(7, dtype=np.int64))), {}
    temporal = {}
    for clip in clips:
        totals = defaultdict(lambda: np.zeros(7, dtype=np.int64))
        spans = defaultdict(list)
        for frame in clip["frames"]:
            index = frame["index"]
            if index == clip["anchor_index"]:
                continue
            ref = asset(root, frame, "reference")
            p = probability(result_path(predictions["yolo"], clip["id"], index))
            label = p >= 0.5
            confidence = np.maximum(p, 1 - p)
            eligible = confidence >= YOLO_ADMIT_CONFIDENCE
            values = {"yolo_raw": counts(ref, label, np.ones_like(label)),
                      "yolo": counts(ref, label, eligible)}
            for arm, directory in predictions.items():
                if arm == "yolo":
                    continue
                tracker = probability(result_path(directory, clip["id"], index)) >= 0.5
                admitted = eligible & (label == tracker)
                values[arm] = counts(ref, label, admitted)
                values[f"{arm}_yolo_at_matched_coverage"] = counts(
                    ref, label, ranked_admission(confidence, values[arm][4], ref))
                values[f"{arm}_tracker_raw"] = counts(ref, tracker, np.ones_like(tracker))
            for name, result in values.items():
                totals[name] += result
                spans[name].append((frame["camera_us"], metrics(result)["iou"]))
        by_clip[clip["id"]] = {arm: metrics(total) for arm, total in totals.items()}
        temporal[clip["id"]] = {}
        for arm, timed in spans.items():
            start = None
            longest = 0
            for time, iou in timed:
                if iou is None or iou >= .5:
                    start = None
                    continue
                start = time if start is None else start
                longest = max(longest, time - start)
            temporal[clip["id"]][arm] = longest / 1e6
        for arm, total in totals.items():
            by_capture[clip["capture"]][arm] += total
    pooled = {arm: metrics(sum(groups[arm] for groups in by_capture.values()))
              for arm in next(iter(by_capture.values()))}
    report = dict(cohort_sha256=cohort_sha, clips=len(clips), scored_frames=sum(len(c["frames"]) - 1 for c in clips),
                  sources={arm: json.loads((directory / "run.json").read_text())
                           for arm, directory in predictions.items()},
                  coverage_matched_control="Retains highest YOLO scores at the exact same reference-known per-frame coverage",
                  below_half_iou_observed_span_seconds=temporal, pooled=pooled, by_clip=by_clip,
                  by_capture={g: {arm: metrics(rows) for arm, rows in arms.items()} for g, arms in by_capture.items()})
    report_path.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
    print(json.dumps(pooled, indent=2, allow_nan=False))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cohort", type=Path)
    subcommands = parser.add_subparsers(dest="action", required=True)
    for arm in ("yolo", "sam2", "sam3"):
        command = subcommands.add_parser(arm)
        command.add_argument("weights", type=Path)
        command.add_argument("output", type=Path)
        if arm != "yolo":
            command.add_argument("--device", default="cpu", choices=("cpu", "mps", "cuda"))
        if arm == "sam3":
            command.add_argument("--yolo", type=Path, required=True)
            command.add_argument("--weights-sha256", required=True)
    command = subcommands.add_parser("score")
    command.add_argument("report", type=Path)
    command.add_argument("predictions", type=Path, nargs="+")
    args = parser.parse_args()
    clips, cohort_sha = load_cohort(args.cohort)
    if args.action == "score":
        score(args.cohort, clips, cohort_sha, args.predictions, args.report)
        return
    if args.action == "sam3":
        yolo_run = json.loads((args.yolo / "run.json").read_text())
        if yolo_run["arm"] != "yolo" or yolo_run["cohort_sha256"] != cohort_sha:
            parser.error("SAM 3 re-detection needs the YOLO run for this exact cohort")
    args.output.mkdir()
    began = perf_counter()
    if args.action == "yolo":
        model = yolo(args.cohort, clips, args.output, args.weights)
    else:
        model = sam(args.cohort, clips, args.output, args.weights, args.device, args.action,
                    getattr(args, "yolo", None), getattr(args, "weights_sha256", None))
    model.update(arm=args.action, cohort_sha256=cohort_sha, elapsed_seconds=perf_counter() - began)
    (args.output / "run.json").write_text(json.dumps(model, indent=2) + "\n")


if __name__ == "__main__":
    main()
