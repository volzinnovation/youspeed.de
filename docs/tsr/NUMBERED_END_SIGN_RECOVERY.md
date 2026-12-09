# Distinguishing German 60 and 80 endings in field imagery

**DE:278-60 qualifies for the first time for reviewer-supervised suggestions in the historic pilot.** DE:278-80, DE:278-70 and DE:282 also passed for this checkpoint. The new model recovered four end-of-60 signs and four end-of-80 signs that #22 missed on the independent test. Neither model interchanged a 60 and an 80 or proposed an ending on any of the 20 active-limit and overtaking controls. [Inspector #23](https://github.com/volzinnovation/streetshots-inspector/issues/23) · [Historic pilot #13](https://github.com/volzinnovation/streetshots-inspector/issues/13)

| Printed class | Fresh sites | #22 correct | #23 correct | #23 wrong | #23 abstained |
| --- | ---: | ---: | ---: | ---: | ---: |
| End of 60 (DE:278-60) | 41 | 34 | **38** | 0 | 3 |
| End of 80 (DE:278-80) | 22 | 17 | **21** | 0 | 1 |
| End of 70 (DE:278-70) | 12 | 9 | **9** | 0 | 3 |
| End of speed and overtaking restrictions (DE:282) | 10 | 9 | **9** | 0 | 1 |

The #22 column counts its accepted model outputs on the same pixels. Its previous provider qualification withheld the 60 code. The single fresh end-of-50 received no proposal from either version. Seven of the 19 faces with uncertain print received one of the four qualified suggestions. Two of those suggestions were newly recovered. The private review page at `issue23/review-faces.html` pairs those seven native crops with their original photographs. Their printed classes remain unresolved and are excluded from the accuracy denominator.

| Fresh source | End-of-60 correct, #22 → #23 | End-of-80 correct, #22 → #23 |
| --- | ---: | ---: |
| Northern Hessen | 21 → 22 of 24 | 11 → 12 of 13 |
| Southeastern Baden-Württemberg | 13 → 15 of 15 | 5 → 8 of 8 |
| Panoramax OSM France, German scenes | 0 → 1 of 2 | 1 → 1 of 1 |

End-of-80 coverage also rose from 18/23 to **21/23** on the frozen #22 field panel and from 12/19 to **14/19** on #21. The four #21 GTSIGN 80s still all abstained. On these four, the verifier favored 60 below threshold once, rejected the sign family once, lost confidence on one translated view once and was never invoked once. The additional 13 correct 80 predictions in #20 came from previously used GTSRB tracks and final-test images. Coverage for DE:282 and 70 was preserved on both earlier panels. No incorrect accepted substitution touched any of the four codes on a face with verified truth. Two complete runs produced identical evaluations and per-face predictions.

## Independent test evidence

Before fitting, two separate visual reads of native sign faces established 41 end-of-60 sites, 22 end-of-80 sites, 12 end-of-70 sites, ten DE:282 sites, one end-of-50 site and 20 active-limit or overtaking controls. Each of the 106 scored signs comes from its own physical installation and recording sequence. Nineteen further faces had unresolved print. Four repeated installations or routes supplied diagnostic views. The fitting process excluded all 129 images.

The selection covered northern Hessen, German scenes in the Panoramax OSM France catalogue and southeastern Baden-Württemberg. In Baden-Württemberg, the search paired municipal inventory locations with field photographs. A publisher label or a location alone could nominate an image. An exact class required agreement on the printed face. Hessen supplied 24 end-of-60 signs, Baden-Württemberg supplied 15 and Panoramax supplied two. For end-of-80 the respective counts were 13, eight and one. Each original photograph, author, licence, source URL, crop bounds and pixel hashes are in the private manifest. [Mapillary imagery attribution](https://help.mapillary.com/hc/en-us/articles/115001770409-CC-BY-SA-license-for-open-data) · [Panoramax source](https://panoramax.openstreetmap.fr/)

The comparison checked original frame identity, native crop hashes, recording sequences, coordinates and perceptual similarity. The closest new site was 1.03 km from the known #22 sites, 1.15 km from the #21 sites, and 40.55 km from the Simmozheim historic crop. A near match to GTSRB involved a face already held out as unreadable. The old slope archive provided hashes only for 855 examples. The upstream training images of some ancestor models remain unknown. [Previous field test](PLAIN_END_SIGN_RECOVERY.md)

## Model and class decisions

The fitter added 108 field crops from 108 distinct installations and recording sequences, including 83 in southern Hessen and 25 in southern Rheinland-Pfalz. Source-blind visual reads confirmed 57 end-of-60 signs, 20 end-of-80 signs, ten end-of-70 signs, eleven DE:282 signs and ten active-limit or overtaking controls. With 253 earlier eligible field examples, the fixed 32-epoch fit sampled 361 field crops from 332 site groups and 3,226 distinct synthetic training examples. All 361 field crops were compared against all 129 held-out original faces. The closest pair was 3.662 km apart, and no shared image, route, installation or near-duplicate survived the split.

The new classifier predicts DE:278-60, DE:278-80 or other. It can add a proposal when #22 abstains and the base model recognizes the end-sign family. Either #22 or the first specialist must rank a 60 or 80 ending highest. The new classifier must agree on the same printed speed across the original view and two translated views. Each must reach 0.90 confidence and a 0.30 margin, with a minimum native side of 24 pixels. Every pre-existing accepted #22 decision is preserved. [Training and inference](../../scripts/tsr/train_de_60_80_recovery.py)

Each class needed at least five positive sites, three opposite plain/numbered sites, three control sites, at least 50% correct positive sites, coverage at least as high as both comparison specialists on the new panel and zero known wrong accepted substitutions touching the class across new and earlier evidence. The 60 and 80 endings also needed at least three new sites of the other speed. Changes in coverage are measured against #22 on identical native pixels. The earlier test sets retain their original denominators. [Qualification code](../../scripts/tsr/qualify_de_60_80_recovery.py) · [Pre-fit protocol, private Inspector #23](https://github.com/volzinnovation/streetshots-inspector/issues/23)

## Historic provider replay

On the frozen 28-row R07 batch, 17 qualified suggestions matched the actual human decisions. Twelve were 70 endings, three were 60 endings and two were DE:282. The provider would change 15 rows, retain two exact values and abstain on eleven. The three additional 60s had already been predicted by #22 and became eligible under #23's field qualification. After replaying all 29 human reviews and their duplicate retries, all 28 eligible rows were human-confirmed. Face 07 retained its human 50 ending, and the malformed archive record for face 17 retained its human 50 outside the machine batch. Seven staging tables were restored. Both provider runs made zero production writes.

The registered Simmozheim end-of-80 sign still received no exact suggestion. The original, left-shifted and right-shifted views favored 60 at 0.728, 60 at 0.863 and 80 at 0.650 respectively. These disagree and all fall below 0.90. The provider retained the source's broad DE:278 and restored all nine staging tables. Although the #23 fit excluded this sign, its identical crop appeared in the c5 training history of the base model. The replay verifies the behavior on a real registered crop. Only the separate field installations measure generalization. [Registered Inspector crop](https://inspector.streetshots.io/inspector/api/panoramax/crops/96e14e88-c48c-516e-ae10-35bf6bc6e4dc/image) · [Same installation from a second recording](https://www.mapillary.com/app/?pKey=1366585670390206)

## Reproduction

In the private YouSpeed workspace set `FIELD=output/tsr/vzkat-expansion-20261203`, `R=$FIELD/issue23` and `WEIGHTS` to the verified c7 base directory. The CPU PyTorch environment, the first specialist, the #20 and #22 model bundles, the synthetic training manifests and the private original images must be available. The frozen candidate is under `$R/candidate`. Use a new directory for the scoring output.

```sh
python -m scripts.tsr.train_de_60_80_recovery \
  --seal "$R/intake/split.json" --intake "$R/intake/train.jsonl" \
  --seal-sha256 723a570617d4ae0d57f9445780c50d627e26afee582c2e060cce96e56f2a304b \
  --field "$FIELD/issue20/candidate" --parent "$FIELD/issue22/candidate" \
  --test-partition "$R/holdout/manifest.json" \
  --synthetic "$FIELD/synthetic/manifest.json" --synthetic "$FIELD/issue20/control-synthetic/manifest.json" \
  --output "$R/reproduced-candidate"

python -m scripts.tsr.qualify_de_60_80_recovery --issue "$R" score \
  --inspector ../streetshots-inspector --core ../opensign-core --weights "$WEIGHTS" \
  --seal-sha256 469a4039e3ddf2df764b9bef566f5fafa6885f98fffb198367a0d8775f2f942f \
  --candidate-sha256 283e23c3e1ca4d6fe0054202b67f02237e4884a8b63818ec98ae559a11af663a \
  --output "$R/reproduced-qualification"
```

| Private artifact under `issue23/` | SHA-256 |
| --- | --- |
| `holdout/manifest.json` | `1941cd281255a814f082e02a7a1a7821a16eb73e7fece2a52c189ae05441878e` |
| `holdout/final-fit-audit.json` | `5bf69189188a8ff805a5928346fb9533789abeee99e7059bc30c3567cef66f5a` |
| `candidate/weights.pt` | `33d9d2e531043a82990d5d341e9a0c08044f53ee0c5ceb651df9f869be29d61d` |
| `qualification/evaluation.json` | `c2a19005babd3565d7065262e5cf1ac49d28827ad19f8e9cca3b52f0ce782fad` |
| `qualification/predictions.json` | `9350d4f44114c26e634165ffc2e468efa9a6a980e78ae05269e5bffebaf375e7` |
| `provider-preview/receipt.json` (R07) | `5422797647590cb48aa1be24fede4251229aa08cf014bc4f1bc2a2f0b5642747` |
| `provider-registered-23/receipt.json` (Simmozheim 80) | `9fdb973e601638b80fc29695127141b17bb6b9a23b792bf53e3ece313f284604` |
