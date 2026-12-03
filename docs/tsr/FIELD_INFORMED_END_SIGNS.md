# Field-trained German end signs

**3 December 2026. All 15 printed classes remain on hold for historic replacement.** The new classifier made more correct proposals for end-of-80 signs and stopped the observed wrong-speed substitutions. It also withheld six of eight end-sign faces at the fresh test sites, including every numbered face there. The results below distinguish a correct printed code, a wrong printed code, and an abstention. [Qualification #20](https://github.com/volzinnovation/streetshots-inspector/issues/20) · [Provider preview #13](https://github.com/volzinnovation/streetshots-inspector/issues/13)

## Training and separation

The owner authorized internal training on the reviewed StreetShots crops. The separate grant binds the original export and its verified pixel ledger. Of the 56 reviewed faces, 45 entered training and all 11 December site representatives were reserved with their four recording sequences. An additional 142 licensed Panoramax crops received direct visual labels. The resulting 187 field crops represent 131 conservative site groups. The nearest fitting camera was 6.46 km from a reserved December camera. Training excluded the Bochum benchmark region and buffered the external test locations. Original review decisions and image rights are in the private intake.

| Printed training class | Real faces | Site groups |
| --- | ---: | ---: |
| DE:282 | 27 | 24 |
| DE:278-30 | 16 | 10 |
| DE:278-50 | 13 | 4 |
| DE:278-60 | 11 | 9 |
| DE:278-70 | 59 | 38 |
| DE:278-80 | 7 | 4 |
| DE:278-100 | 2 | 2 |

The 52 real controls included 15 DE:280, five DE:281, active limits and crossing/warning signs. All 15 target codes also received 500 synthetic crops each. A further 432 synthetic control crops trained a reject output. The 5, 10, 20, 40, 90, 110, 120 and 130 endings had synthetic training examples only. The 48-pixel classifier was trained once with fixed sampling by class and site. The operational decision requires a native side of at least 24 pixels, score of at least 0.90 and a margin of at least 0.30. A confident unrelated base classification vetoes an end-sign proposal. The raw top prediction and rejected cases are present in the receipt.

## Paired field results

| Ground truth and evidence | Target faces | First specialist correct / wrong / abstained | New specialist correct / wrong / abstained |
| --- | ---: | ---: | ---: |
| Primary fresh external photographs | 8 | 5 / 0 / 3 | 2 / 0 / 6 |
| Four reserved December routes | 6 | 3 / 0 / 3 | 4 / 0 / 2 |
| GTSDB publisher scenes | 27 | 14 / 4 / 9 | 22 / 0 / 5 |
| GTSRB official final test | 210 | 47 / 31 / 132 | 89 / 0 / 121 |
| GTSRB publisher tracks, 22 physical signs | 660 | 309 / 104 / 247 | 300 / 0 / 360 |
| Additional Überlingen sign, registry attests the family | 1 | 0 / 0 / 1 | 0 / 0 / 1 |

Every model saw the same original face. The c7 incumbent alone emitted no exact printed end codes. GTSDB shares capture material with GTSRB. The exposure audit found identical sign crops across the two archives. Grouped GTSDB results also count repeated motorway exits and paired shoulder signs as one site. These benchmark and field results are reported separately because their denominators overlap or have different levels of independence. [Publisher and original data](https://github.com/houbensebastian/GermanTrafficSignBenchmarks)

- **Blank vs numbered.** On the GTSRB final test the new classifier correctly identified 32/60 DE:282 and 57/150 DE:278-80. Its remaining 121 decisions were abstentions. The first specialist misread two 80-ending images as DE:282. Both (`00537.ppm`, `01819.ppm`) now abstain below the 24-pixel threshold. On the separate track archive the new classifier got 111/240 plain and 189/420 numbered faces correct. Its zero wrong proposals accompanied a drop in correct plain-sign frames from 202 to 111.
- **New sites.** Four primary DE:282 installations yielded two correct proposals and two abstentions. The first specialist identified three. The new specialist abstained at both end-of-20 installations and both faces at one end-of-120 motorway site. It issued zero end codes on four ordinary signs at three independent control sites. In the reserved human-reviewed December cohort it accepted all four 70 endings and abstained on both DE:282 signs. It rejected all five posted-speed controls as end signs.
- **Limits of the site evidence.** The Commons selection contains 15 crops from ten available original photographs. The unlocated end-of-120 face, the Bernau DE:282 with uncertain previous exposure, and the blurred Saarlouis face were excluded from primary denominators before scoring. All remain in per-face output. A later audit regenerated every Commons crop from its original, found no image overlap with the 187 fitted faces, and placed the nearest archived R07 candidate camera 99.4 km away. Bernau retained its pre-scoring diagnostic status. Four original control photographs were unavailable during the freeze. Unknown upstream training imagery and unavailable older slope-model pixels limit exposure certification. The Saarlouis face received a 100-ending proposal with score 0.977, but its exact digits were independently judged unreadable. It remains unresolved. [Original Saarlouis photograph](https://commons.wikimedia.org/wiki/File:Autobahndreieck_Saarlouis_(Motorway_Junction)_-_geo.hlipp.de_-_23103.jpg)
- **All outputs.** The assessment processed 3,935 inputs. On 3,934 with a class reference it emitted 418 correct exact proposals and zero wrong ones. These frame counts include repeated sites and thousands of negative controls. The 30, 50, 60 and 100 endings had real training examples but no primary fresh positive test site. Eight other outputs lacked real training faces. Each of the 15 codes has an individual denominator, confusion table and hold reason in the private results.

## Qualification decision and provider check

The pre-fit criterion for a bounded, reviewer-supervised preview was five fresh positive sites for a class, three opposite sites, three controls, at least 50% correct positive sites, no wrong accepted proposals touching that class and no drop in correctly recognized sites versus the first specialist. The previously examined boards and benchmarks could reject a candidate but could not supply fresh coverage. No class met all criteria.

On the provider’s 28 frozen historic model records the qualification filter left all 28 uncertain before human review. After replaying 29 recorded human decisions, all 28 eligible model rows preserved their human codes. The invalid original label on face 17 kept it outside the model batch, and its reviewed 50 ending remained recorded. On training-exposed history, skipping the qualification filter would have yielded 22 changes, two unchanged, four abstentions. No live database was modified. [Fresh-site follow-up #21](https://github.com/volzinnovation/streetshots-inspector/issues/21)

## Reproduction

The private artifacts are under `output/tsr/vzkat-expansion-20261203/issue20`. The fitted weights SHA-256 is `723a438297f3808d6d9e8cd295daef0a7a26d9cec3bd50f661c4ffbd1acf047b`. The candidate manifest SHA-256 is `6a629a9fa851d4f26461a51c5c1a949b005e60a45587e3e2390f3a38fd0c97f3`. Preserve the legacy c7 weights, the first specialist and frozen publisher archives referenced in the [original field check](GTSRB_FIELD_CHECK.md). From the YouSpeed repository, set `ISSUE` to that private issue20 directory, `WEIGHTS` to the verified c7 root, and `RESULT` to a new directory. Use the same CPU PyTorch environment as the training receipt.

```sh
python -m scripts.tsr.train_de_field_end_specialist \
  --intake "$ISSUE/intake/train.jsonl" --seal "$ISSUE/partition.json" \
  --intake-sha256 45749f767e429acc641dd333e17d0fe6f8593ebd3c8ded767e767331a3db6739 \
  --seal-sha256 f986e494badb2bda6a2b2d10efa008b9be3ec5d547517617a3ef77b9b64c6d5e \
  --synthetic "$ISSUE/../synthetic/manifest.json" \
  --synthetic "$ISSUE/control-synthetic/manifest.json" \
  --inspector ../streetshots-inspector --output "$ISSUE/candidate-repeat"

python -m scripts.tsr.qualify_de_field_end_specialist \
  --issue "$ISSUE" --weights "$WEIGHTS" --core ../opensign-core \
  --inspector ../streetshots-inspector --output "$RESULT"
```

Qualification reads the originally locked `$ISSUE/candidate`. The protocol, image-membership manifests, original references, pre-scoring geographic audit and hash-bound class decisions accompany the private results. Output predictions SHA-256 is `9d1269aba3e4e97594a3858407f79986395b08d7d098011ea0fbe0b1eec529cc`. Evaluation SHA-256 is `99df9f91a8c9735d3bb28ae039379819e59336672d5a29495c3de6319c375c51`. Provider replay receipt SHA-256 is `fa6c18f2b23b917d90aaf8f40d6c23915cf99be228392ecefac7785d9dd5d8aa`.
