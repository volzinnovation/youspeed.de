# German end signs on real field crops

**3 December 2026. Hold the c7 end-limit specialist for historic relabelling.** The incumbent assigned the generic `maxspeed:end` label to 151 of the 210 target images on the published GTSRB final test. It produced no exact printed code. The staged candidate emitted 78 exact codes. Only 47 agreed with the publisher. Two signs ending an 80 km/h restriction were called the end of all restrictions. [Evaluation issue #12](https://github.com/volzinnovation/streetshots-inspector/issues/12) · [Replacement candidate #20](https://github.com/volzinnovation/streetshots-inspector/issues/20)

## Published final test

| Printed sign | Images | Correct exact proposal | Wrong exact proposal | Abstained |
| --- | ---: | ---: | ---: | ---: |
| DE:282 | 60 | 25 | 0 | 35 |
| DE:278-80 | 150 | 22 | 31 | 97 |

The 31 errors on DE:278-80 include 29 wrong speeds and two DE:282 proposals, on `00537.ppm` and `01819.ppm`. The specialist alone got 48/60 and 23/150 correct when forced to emit a code. The staged comparison also exercises the incumbent’s routing and both confidence checks. These are counts of frames. The final-test filenames do not identify physical signs.

All 2,580 control crops were offered to the end-sign classifier as if they carried the historic label. One emitted a wrong end code. The source was an end-of-truck-overtaking sign, DE:281 (`07949.ppm`), misread as DE:278-30. The remaining 13 printed outputs of the specialist have zero examples in the publisher’s final test. The receipt includes a row for each of the 15 outputs.

## Repeated views of physical signs

A separate run used every original publisher track for class 6 (DE:278-80) and class 32 (DE:282) in the GTSRB track-labelled archive. Each track supplies 30 frames of one sign. Track identity is the class and the publisher’s track number together. The frozen weights evaluated these images without training on them during this experiment. [Dataset authors and track description](https://github.com/houbensebastian/GermanTrafficSignBenchmarks)

| Printed sign | Sign tracks | Frames | Correct / wrong / abstained frames | Tracks with any wrong accepted frame | Tracks with a correct majority of all 30 frames |
| --- | ---: | ---: | --- | ---: | ---: |
| DE:278-80 | 14 | 420 | 107 / 103 / 210 | 13 | 4 |
| DE:282 | 8 | 240 | 202 / 1 / 37 | 1 | 7 |

All 103 errors on these numbered signs proposed another speed. One track of a blank DE:282 included a DE:278-30 proposal. A majority of all frames and the presence of a wrong accepted frame answer different operational questions. A historic annotation can be replaced on a single photograph.

## Other direction classes

The incumbent called 180/210 mandatory right turns left and 73/120 mandatory left turns right. PyTorch, native Android LiteRT and native Apple Core ML agreed on all 330 top predictions. Inspection found wrong-side field training examples in both labels. The same test correctly distinguished all 150 left/right curve warnings. Inspector tracks corrective training for the mandatory turns and a separate printed-face split for pedestrian crossings. [Mandatory turns #19](https://github.com/volzinnovation/streetshots-inspector/issues/19) · [Crossing faces #18](https://github.com/volzinnovation/streetshots-inspector/issues/18)

## Reproduction

Obtain the original `GTSRB_Final_Test_GT.zip`, `GTSRB_Final_Test_Images.zip` and, for the track check, `GTSRB_Final_Training_Images.zip` from the authors’ archive. Put them in a private local directory. OpenSign Core provides the shared GTSRB class mapping at commit `f777328`. Use the weights, specialist and environment from the Panoramax recipe. The composite checkpoint SHA-256 starts with `ded44119c977`. [Publisher archive](https://sid.erda.dk/public/archives/daaeac0d7ce1152aea9b61d9f1e19370/published-archive.html) · [Panoramax recipe](PANORAMAX_RECLASSIFICATION.md) · [OpenSign Core class mapping](https://github.com/volzinnovation/opensign-core/blob/f7773281d4fcbdbe4ed2691151056d9f1646b258/sign-mappings/sources/gtsrb-final-field-classes.csv)

```sh
python -m scripts.tsr.evaluate_gtsrb_end_limits \
  --archives "$ARCHIVES" --weights "$WEIGHTS" --specialist "$SPECIALIST" \
  --core ../opensign-core --inspector ../streetshots-inspector --output "$RESULT"

python -m scripts.tsr.evaluate_gtsrb_end_tracks \
  --archive "$ARCHIVES/GTSRB_Final_Training_Images.zip" --weights "$WEIGHTS" \
  --specialist "$SPECIALIST" --core ../opensign-core \
  --inspector ../streetshots-inspector --output "$TRACK_RESULT"
```

The final-test evaluator verifies both archive digests and the Core mapping, crops the registered inclusive rectangle, then runs the frozen base model and specialist on the native RGB face. It checks all 12,630 ground-truth filenames and evaluates all 2,790 images in the selected fourteen classes. Output includes a confusion table, per-image source and pixel hashes, a predictions digest and an image sheet for both false DE:282 proposals, the false end-sign control and the strongest mandatory-turn reversals. The threshold is 0.70 with a 0.15 margin at each stage. The repeat-run final-test predictions digest is `f66eea0309ac7fc8f65c1140c053c6a14165dc6635293beed60e9bd27ee46f96`.

The private exposure receipts cover the recorded c7 training lineage and archived splits. No identical final-test crops were found in the records checked. A near-copy scan also found zero matches against all 40,274 accessible c6 training images at the recorded thresholds. Some slope-training images and unknown upstream pretraining imagery were unavailable for pixel comparison. These checks support a field diagnostic; geographic independence of the GTSRB final-test images remains unknown. Keep these observed errors available for regression and freeze a fresh sign-level holdout before tuning the replacement.

The track evaluator verifies the publisher ZIP SHA-256 `d32ac4b5fa9a1cbd1994768413902e8193599d9434cf0a8eb9cfd00a6d3a290c` and the same Core mapping. It records each original class, track, frame index, decision and both score margins. A repeat reproduced identical face and track results. The only near-copy candidate in the track exposure screen showed a visibly numbered 70 in training and a blank DE:282 in the publisher archive.

The Analytics dry run then used 29 historic R07 source photos. One malformed source label was excluded. Of the 28 admitted, 17 would change, two would keep their class and nine remained uncertain. Replaying the same inputs gave the same report. Applied changes were zero. [Historic field preview](https://github.com/volzinnovation/streetshots-inspector/issues/13)
