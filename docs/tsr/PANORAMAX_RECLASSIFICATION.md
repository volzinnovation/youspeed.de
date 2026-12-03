# Panoramax historical reclassification pilot

Run the offline producer against a frozen Analytics export of up to 100 grade or end-limit sign faces. Each input row identifies the original picture, annotation and rendered crop. It also supplies the source fingerprint, render key, SHA-256 of the PNG, relative path, source classification and sign-face rectangle in native PNG pixels. Historical numbered labels such as `DE:108[10]` and `DE:278[50]` are accepted when the corresponding printed code appears in the Core catalogue. The frozen input retains the original spelling. The producer checks the PNG digest and rectangular bounds before passing the face to the classifier. The output binds the exact input file bytes and all three per-crop hashes.

From the YouSpeed repository, use the CPU PyTorch environment with torchvision, NumPy and Pillow. Set `WEIGHTS` to the verified c7 checkpoint directory, `SPECIALIST` to the fitted end-limit specialist directory, and `BATCH` to a new local directory for the reference fixture.

```sh
tool=scripts/tsr/predict_panoramax_reclassification.py
python "$tool" --inspector ../streetshots-inspector --specialist "$SPECIALIST" model-info
python "$tool" --inspector ../streetshots-inspector --specialist "$SPECIALIST" fixture "$BATCH"
python "$tool" --inspector ../streetshots-inspector --specialist "$SPECIALIST" predict \
  --weights "$WEIGHTS" "$BATCH/input.json" "$BATCH/predictions.json"
```

For a staged corpus batch, supply its frozen input to `predict` in place of the generated fixture. Freeze the `checkpoint_sha256` returned by `model-info` in that input. With a specialist this digest covers the base weights identity, specialist manifest, head, ordered classes, catalogue and ontology. The producer uses Inspector's existing verified checkpoint loaders and OpenSign Core's checkpoint-specific catalogue.

Both classifier stages require a top score of at least 0.70 and a margin of at least 0.15 over the runner-up. The end-limit specialist runs when the frozen source belongs to the end-limit family and the base prediction agrees. An exact prediction identifies a single printed output. Grade direction is recorded separately as the model label because c7 does not read the printed percentage. Weak family mappings retain a null printed code.

The seven-image fixture uses catalogue artwork. The 15-output end-limit specialist was fitted on synthetic training examples. The receipt marks these predictions as staging-only. Field qualification and training eligibility require independent evidence.

## Paired R07 field diagnostic

The R07 b003 handoff contains 29 registered Panoramax faces on 13 sequences. The command below uses the original face PNGs at native resolution. It checks each face against the frozen corpus row, annotation polygon, HD image digest and rectangular extraction. The receipt binds the separate teacher reference file by SHA-256. It rejects a different polygon, crop or registration. No detector is run on these preselected crops.

Set `PACKET` to the private `field-review/teacher-20261203` directory with its parent handoff, and choose a new `RESULT` directory. Use the same weights and specialist as above. Set `AUDIT` and `AUDIT_SHA256` to the separately frozen per-face c6/S1 training-lineage receipt and its expected digest.

```sh
python -m scripts.tsr.evaluate_end_limit_field \
  --packet "$PACKET" --weights "$WEIGHTS" --specialist "$SPECIALIST" \
  --inspector ../streetshots-inspector \
  --teacher-reference ../streetshots-inspector/inspector/review-data/end-limit-teacher-2026-12-03.csv \
  --exposure-audit "$AUDIT" --exposure-sha256 "$AUDIT_SHA256" \
  --output "$RESULT"
```

`predictions.json` retains each face identity, sequence, source and PNG hashes, raw incumbent label, both confidence margins, forced specialist code, gate decision and teacher reading. `evaluation.json` binds that file and records exact and coarse confusion counts. A numbered `DE:278-*` collapses to `maxspeed:end`. The unnumbered `DE:282` collapses to `no:end`. The latter legacy class is absent from this c7 checkpoint. The forced specialist always produces a class. The staged decision uses the historical source admission, the incumbent's family and confidence, and the specialist's confidence. The coarse fallback preserves the incumbent classification on abstentions.

On the December 3 teacher reference, 27 faces had a printed reading and two were unresolved. The incumbent predicted `maxspeed:end` for all 29 and matched 25 of the 27 coarse readings. The forced specialist matched 23 of the 27 printed readings. The staged decision emitted 19 printed proposals, with 18 matches, one 50→80 disagreement and eight abstentions among the 27. The two unresolved faces also produced abstentions. Both proposed all-restrictions signs were identified. Four of the 15 specialist outputs had readable references.

These counts describe agreement with the teacher on preselected faces, including repeat views. The separate training-lineage audit found all 29 pictures and all 13 sequences in c7’s S1 training history. Twenty-eight annotation IDs and six decoded face images matched training data. Qualified holdout size is zero and holdout accuracy is undefined.
