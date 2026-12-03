# Independent field check of German end signs

On 3 December 2026 the locked #20 specialist met the field criteria for reviewing **DE:278-70 and DE:278-80** suggestions on historic imagery. **DE:282 remains on hold.** The current specialist recognized nine fewer plain signs than the first specialist. The base c7 model alone supplied no exact printed code. [Inspector #21](https://github.com/volzinnovation/streetshots-inspector/issues/21) · [Historic pilot #13](https://github.com/volzinnovation/streetshots-inspector/issues/13)

## Results by physical sign

The primary test had 132 labelled face crops at 131 physical sites on 131 recording sequences. Opposite shoulders at one Freiburg control station counted once. Each positive site for the three target codes contributed one face.

| Printed code | Fresh sites | First specialist correct / wrong / abstained | Current specialist correct / wrong / abstained | Bounded preview |
| --- | ---: | ---: | ---: | --- |
| DE:278-70 | 47 | 14 / 18 / 15 | **33 / 0 / 14** | Eligible for human review |
| DE:278-80 | 19 | 12 / 4 / 3 | **12 / 0 / 7** | Eligible for human review |
| DE:282 | 35 | 35 / 0 / 0 | **26 / 0 / 9** | Hold for loss of coverage |

The current model made zero numbered-to-plain, plain-to-numbered or wrong-speed substitutions on the labelled field block. It withheld end-code proposals on all 31 active-speed and overtaking-control faces at 30 sites. The 18 additional labelled diagnostic crops yielded six correct codes and 12 abstentions. Eighteen more crops had no confirmed exact code at the freeze. They remain outside accuracy and site counts.

| Source selection | DE:278-70 correct / sites | DE:278-80 correct / sites | DE:282 correct / sites |
| --- | ---: | ---: | ---: |
| Northern Hessen Mapillary sign features | 12 / 14 | 11 / 12 | 11 / 12 |
| GTSIGN-220 traced to original field photographs | 14 / 25 | 0 / 4 | 9 / 15 |
| German scenes from the Panoramax OSM France instance | 5 / 6 | 1 / 3 | 2 / 4 |
| Stadt Freiburg inventory paired with field imagery | 2 / 2 | — | 4 / 4 |

End-of-80 performance varied across sources. Eleven of its twelve correct calls came from Hessen. This supports a bounded suggestion that a reviewer can check against the photograph. It offers limited evidence about expected coverage on another route.

## Sources and split

Discovery started from four separate selections. Original photographs, exact native face bounds, camera or sign coordinates, sequence, source attribution and pixel hashes are in the private manifests. The Hessen and Panoramax discovery labels were hidden during the visual readings. Three German 80 endings in Panoramax came from a French “end of 90” search. For GTSIGN the team traced the publisher crops to the original frames and used their native pixels. The Freiburg selection used independent city inventory records and matched sign faces. The four selections contain shared providers and do not represent four independent camera networks. [Mapillary detections](https://help.mapillary.com/hc/en-us/articles/115000967191-Object-detections) · [GTSIGN-220 publisher](https://huggingface.co/datasets/miriamcarnot/GTSIGN-220) · [Panoramax source](https://panoramax.openstreetmap.fr/) · [Freiburg inventory](https://mobidata-bw.de/dataset/vz-freiburg)

Before predictions, we joined all 168 faces by source image, decoded pixels, recorded installation and proximity within 250 m. A fresh face needed a readable printed identity and a disjoint source site and route from known earlier material. The nearest eligible camera or sign position was 3.29 km from the 187 fitted faces and 267 m from any geolocated ancestral or development example. The exact and perceptual comparison covered the field intake, 40,274 available ancestral crops, the GTSRB archives, 458 GTSDB faces and earlier reviewed panels. It found zero exact matches. One Freiburg face resembled two old GTSRB frames closely enough to move it to diagnostics before scoring. The screen could check the hashes of all legacy slope crops, but lacked native pixels for 55 real and 800 synthetic images. Upstream pretraining imagery of unknown provenance remains a limitation.

The decision rule was fixed before inference. Each code needed five fresh positive sites, three opposite sites, three control sites, at least 50% correct positive sites, zero wrong accepted proposals touching the code, and at least as many correct sites as the first specialist. Previously inspected data could veto a wrong code. Only new sites supplied support. The 0.90 confidence, 0.30 margin, 24-pixel minimum native side and c7 veto were unchanged. [Original protocol and field comparison](FIELD_INFORMED_END_SIGNS.md)

## Unresolved faces and provider replay

The model proposed a code on six of the 18 unresolved faces. Four proposals were for the held DE:282, including two crops from the same original photograph. Two proposed DE:278-70. The Freiburg city registry records an end of 70 near one, but the original crop does not resolve its digits. The GTSIGN publisher labels the other as DE:282. Its overexposed face did not support an independent exact reading at the freeze. A separate blind follow-up traced the same GTSIGN installation through three consecutive frames. All three are consistent with a plain sign. Two further recording passes gave no clearer front view. If the publisher is correct, this is a false 70-ending suggestion. Both unresolved proposals require human review. [Freiburg photograph](https://www.mapillary.com/app/?pKey=1139497264994213) · [GTSIGN photograph](https://www.mapillary.com/app/?pKey=152984740172809)

The provider dry run restored the real 28-row R07 snapshot in disposable PostgreSQL. With the two eligible output codes, it proposed 12 changes, all to DE:278-70. All 12 matched the actual human reviews. It abstained on 16. The batch contained no human-confirmed end of 80. A separate source check followed up seven visually verified 80 endings at four sites. None matched a registered picture, sequence or crop digest in the 26,396-row native provider archive or either 8,083-row R07 snapshot, so the 80-ending receiving-side case is still open. After replaying all 29 reviews, the 28 eligible rows retained their human decisions. The review of the malformed historic label was also recorded outside the model batch. Duplicate retries produced no additional reviews. Two cold-copy runs produced byte-identical receipts and restored all seven staging table digests. The R07 crops had been exposed during training and serve as a provider integration check. Production writes were zero. [DE:282 follow-up #22](https://github.com/volzinnovation/streetshots-inspector/issues/22)

## Reproduction

The ignored YouSpeed directory `output/tsr/vzkat-expansion-20261203/issue21` contains original sources, per-crop provenance, the frozen `partition.json`, `unresolved-faces.html`, and the #21 provider replay and source-check receipts. From the YouSpeed repository, set `FIELD` to the parent containing `issue20` and `issue21`, and `WEIGHTS` to the verified base c7 directory. Use the same CPU PyTorch environment as the original qualification.

```sh
python -m scripts.tsr.qualify_de_end_sign_block \
  --issue20 "$FIELD/issue20" --inspector ../streetshots-inspector --weights "$WEIGHTS" \
  --seal "$FIELD/issue21/partition.json" \
  --seal-sha256 4b0a4016cd070b60c6d7cc7b67008bb5b0421b57378d6addfd3b0bc4263e6ff8 \
  --output "$FIELD/issue21/reproduced-scores"
```

| Private artifact | SHA-256 |
| --- | --- |
| #20 weights | `723a438297f3808d6d9e8cd295daef0a7a26d9cec3bd50f661c4ffbd1acf047b` |
| #21 evaluation | `d5d945682adc1c790fe6a381abff05721161efbd3dde569c442257aed8b2556a` |
| Per-face predictions | `19a277f29ce0a9214a856afeedc8150857dc894da077d55bfd91cb90533104d1` |
| Provider replay | `d51307a6f8dbefe3b701e2a7705fce26d301c726acec28d2d1cbf580f6fdafd6` |
