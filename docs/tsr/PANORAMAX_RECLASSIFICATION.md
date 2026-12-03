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
