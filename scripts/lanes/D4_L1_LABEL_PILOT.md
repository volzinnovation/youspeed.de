# D4-L1 label pilot

This development experiment for [issue #38](https://github.com/volzinnovation/youspeed.de/issues/38)
compares a per-frame YOLOP road teacher with agreement against prompt-based
propagation. It uses existing Audi A2D2 pixel annotations and has no access to
the product holdout or the previously reserved A2D2 test captures.

## Frozen clips and reference

The cohort contains 24 nonoverlapping clips, 120 distinct source images and
120 paired semantic annotations from five previously used A2D2 development
captures. The planner samples around evenly spaced points in each recording,
then verifies and orders exposures from the original front-camera timestamps.
There are five frames per clip. Clip durations range from 2.70 to 6.47 seconds,
with 0.13–2.47 seconds between sampled frames. RGB, labels and camera metadata
are bound by object identity and hashes. The local cohort manifest SHA-256 is
`acaf89a63211c74217d109695aa610aa0ba8fd81950e2178cbeca2b50c7849f8`.

Contact-sheet review covered all clips and all 24 anchor overlays. They include
urban intersections, unmarked road, bends, vehicle occlusion, fog/glare and a
motorway exit. The scene checks did not change membership. The 24 first-frame
annotations are mask prompts. The other 96 reference masks are used only during
scoring. The binary proxy keeps visible normal street and drivable cobblestone.
Five explicit non-road classes define background. A2D2's other classes,
including paint and vehicles, are unknown for this score. The proxy describes
visible surface and omits vehicle-lane identity and sign applicability.

| A2D2 capture | Clips | Scored frames |
|---|---:|---:|
| 20180807_145028 | 5 | 20 |
| 20180810_142822 | 5 | 20 |
| 20181008_095521 | 5 | 20 |
| 20181016_082154 | 5 | 20 |
| 20181016_125231 | 4 | 16 |

## Paired results

YOLOP used its official 640-square ONNX export. A per-pixel score derived
from the margin of the two sigmoid outputs gates admission at 0.70.
SAM 2.1 Hiera Tiny receives one source annotation at the start of each clip.
SAM 3 uses the same initial mask. Each combined arm admits a YOLOP label
when its mask agrees with the propagated class. Low-confidence and disagreeing
locations stay unknown. Each per-frame matched-coverage YOLOP control keeps
the same number of reference-known pixels ranked by YOLOP confidence.
Confidence scores are uncalibrated.

| Arm | Coverage of known pixels | Error on admitted pixels | Road IoU | False-road pixels |
|---|---:|---:|---:|---:|
| YOLOP raw | 100.00% | 4.32% | 84.29% | 15,036 |
| YOLOP with confidence gate | 97.68% | 3.52% | 79.56% | 4,098 |
| YOLOP at SAM 2 arm coverage | 94.51% | 2.65% | 73.98% | 1,808 |
| YOLOP + SAM 2 | 94.51% | 0.61% | 79.35% | 662 |
| YOLOP at SAM 3 arm coverage | 94.61% | 2.66% | 74.21% | 1,937 |
| YOLOP + SAM 3 | 94.61% | 0.63% | 79.27% | 517 |
| SAM 2 propagation alone, diagnostic | 100.00% | 1.00% | 96.38% | 61,202 |
| SAM 3 before fusion, diagnostic | 100.00% | 0.94% | 96.58% | 35,147 |

Metrics pool 21,785,901 reference-known pixels across 96 exposures. The road
IoU denominator counts abstained road pixels as misses. SAM 2 reduces the
admitted error rate against its matched YOLOP control on all 24 clips. Both
combined arms improve against their matched controls on all five captures.
This is descriptive evidence from five reused recordings. Pixel counts are
correlated.

| A2D2 capture | YOLOP at SAM 2 coverage | YOLOP + SAM 2 error | YOLOP at SAM 3 coverage | YOLOP + SAM 3 error |
|---|---:|---:|---:|---:|
| 20180807_145028 | 2.15% | 0.47% | 2.17% | 0.49% |
| 20180810_142822 | 2.35% | 0.71% | 2.33% | 0.64% |
| 20181008_095521 | 2.25% | 0.68% | 2.26% | 0.67% |
| 20181016_082154 | 2.66% | 0.54% | 2.70% | 0.72% |
| 20181016_125231 | 4.11% | 0.67% | 4.10% | 0.65% |

### Same coverage across all three arms

The independent check takes the smallest count of accepted, reference-known
pixels on each frame and gives all three arms that count. Each arm retains
its own eligible pixels with the highest YOLOP margins. Ties use raster order.
The resulting coverage is 94.4533% for every arm.

| Arm | Error on admitted pixels | Road IoU | False-road pixels |
|---|---:|---:|---:|
| YOLOP | 2.6387% | 73.86% | 1,790 |
| YOLOP + SAM 2 | 0.6072% | 79.18% | 647 |
| YOLOP + SAM 3 | 0.6247% | 78.82% | 492 |

SAM 3 has fewer false-road pixels. SAM 2 has slightly fewer total errors.
SAM 3 has lower total error on 13 clips, higher error on 10 and ties on one.
The independent check recomputed counts from the saved 16-bit score maps
and verified that the previous YOLOP and SAM 2 scores reproduced exactly.

### Difficult scenes and re-detection

The three arms have a 1.80-second observed span of consecutive scored
frames below 0.50 road IoU in clip 22. Nearby cars occlude the approach to a
traffic light. Both combined arms leave much of the source-labeled road
unknown there. SAM 3 attempted text-guided re-detection in clip 22 at frame 1
and clip 23 at frame 3, with zero re-detection masks accepted. The SAM 3
metrics therefore describe mask propagation and YOLOP agreement on this cohort.
Sparse sampling places bounds only at observed timestamps. Independent label
adjudication and human review time and corrections per clip remain unmeasured.

## Reproduction

The source is [Audi A2D2](https://a2d2-dataset.github.io/) under CC BY-ND 4.0.
Keep the source and derived media local. This run used Python 3.13,
NumPy 2.5.5, OpenCV 5.1.0, Pillow 13.0.0, ONNX Runtime 1.26.0,
PyTorch 2.15.0 and Transformers 5.13.0. Use a new external working directory
as `D4_LABEL_RUN`. The two model directories and local ONNX path must point
to the pinned releases:

- [YOLOP model and preprocessing, MIT repository](https://github.com/hustvl/YOLOP/tree/8d8f68df318c71f01d6f813c024df646c7d1978f).
- [SAM 2.1 Hiera Tiny, Apache 2.0](https://huggingface.co/facebook/sam2.1-hiera-tiny/tree/de431c4043854a71d8101e17995dfe596bf101a5).
- [SAM 3 model and access](https://huggingface.co/facebook/sam3/tree/3c879f39826c281e95690f02c7821c4de09afae7).
  Verified checkpoint SHA-256 `6d06f0a5f84e435071fe6603e61d0b4cc7b40e0d39d487cfd4d67d8cc11cc14a`.

```sh
python3 scripts/lanes/select_d4_l1_label_clips.py "$D4_LABEL_RUN/cohort"
python3 scripts/lanes/run_d4_l1_label_pilot.py "$D4_LABEL_RUN/cohort" \
  yolo "$D4_LABEL_RUN/yolop-640-640.onnx" "$D4_LABEL_RUN/yolo"
python3 scripts/lanes/run_d4_l1_label_pilot.py "$D4_LABEL_RUN/cohort" \
  sam2 "$D4_LABEL_RUN/sam2-model" "$D4_LABEL_RUN/sam2" --device mps
python3 scripts/lanes/run_d4_l1_label_pilot.py "$D4_LABEL_RUN/cohort" \
  score "$D4_LABEL_RUN/paired-results.json" "$D4_LABEL_RUN/yolo" "$D4_LABEL_RUN/sam2"
```

The SAM 3 path uses the same initial mask prompt. At the first frame where
the tracker and current YOLOP mask have IoU below 0.45, it attempts one
SAM 3 concept re-detection using the phrase `drivable road surface`.
It restarts propagation there only if a detected mask overlaps the current
YOLOP mask at IoU 0.45 or above. The trigger and update use only model
predictions. The run receipt records each attempt and decision. The official
checkpoint completed inference locally on Metal with all 120 score maps.

```sh
python3 scripts/lanes/run_d4_l1_label_pilot.py "$D4_LABEL_RUN/cohort" \
  sam3 "$D4_LABEL_RUN/sam3-model" "$D4_LABEL_RUN/sam3" --device mps \
  --yolo "$D4_LABEL_RUN/yolo" --weights-sha256 "$SAM3_SHA256"
python3 scripts/lanes/run_d4_l1_label_pilot.py "$D4_LABEL_RUN/cohort" \
  score "$D4_LABEL_RUN/three-way-results.json" \
  "$D4_LABEL_RUN/yolo" "$D4_LABEL_RUN/sam2" "$D4_LABEL_RUN/sam3"
```

**Decision.** Keep the SAM 2 agreement rule as the offline baseline. Retain
SAM 3 as a candidate for reducing false road where that error matters most.
Labeling scale-up still requires measured human review effort. Evaluation
on an independent holdout remains a later gate.

## Human correction effort

The local blinded review package uses the same 24 development clips and
the four scored frames per clip. Three review lists give each reviewer one
variant per clip and eight clips per variant. The lists cover all 72
clip–variant pairs. Each arm uses its original confidence and agreement
rules. The reviewer sees the starting mask and unlabelled source image.
The primary measurement is active review time per clip. Exports retain
the corrected pixel masks, editing actions, unresolved pixels and review
flags. Compare paired clip times and inspect the resulting mask quality
before drawing conclusions about labeling effort. Keep the existing
holdout outside the review package.

## Native device latency gate

Detection must take at most **200 ms** on each of iPhone and Android.
Measure from camera capture to availability of the matching detector output
on representative physical devices. For D4-L1, that output includes both
sign proposals and the road mask. Report the observed maximum and p95 on
each platform, plus capture drops and inference cadence in a sustained run
under realistic thermal conditions. The 200 ms ceiling applies to the
observed maximum per platform. Manual review time is a separate measurement.

## Preprocessing feasibility on the same development frames

App-style two-edge windows raised YOLOP road IoU from 84.29% to 85.36%.
False-road pixels increased from 15,036 to 69,771. Host CPU p95 for
preprocessing and YOLOP increased from 162 ms to 333 ms. Global luminance
contrast reduced road IoU to 83.39%.

The Swift and Kotlin lane replays agreed on all 96 stills. No native raw
corridor passed the 0.55 confidence gate. With a relaxed 0.30 gate,
localized luminance processing ran on five frames and raised pooled IoU
by 0.057 percentage points. Three of the five changed frames regressed.
The host run excludes native corridor extraction from timing and supplies
no mobile latency evidence. Keep full-frame input as the reference and use
the app's orientation and inverse geometry when testing future candidates.
The frozen manual-review masks use the original preprocessing.
