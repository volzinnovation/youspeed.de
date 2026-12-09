# Recovering DE:282 on German field imagery

The #22 checkpoint qualifies **DE:282, DE:278-70 and DE:278-80 for reviewer-supervised suggestions** in the bounded historic pilot. On the earlier #21 test it recovered five of the nine missed DE:282 signs. On the new test it accepted 70 of 80 target signs, made zero wrong substitutions and withheld an end-code proposal on every active-limit and overtaking control. The other twelve end-sign codes remain on hold. [Inspector #22](https://github.com/volzinnovation/streetshots-inspector/issues/22) · [Historic pilot #13](https://github.com/volzinnovation/streetshots-inspector/issues/13)

## Results on independent physical signs

| Printed class | Fresh sites | First specialist correct | #20 correct | #22 correct | #22 wrong | #22 abstained |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| DE:282, end of speed and overtaking restrictions | 26 | 25 | 24 | **25** | 0 | 1 |
| DE:278-70, end of 70 | 31 | 14 | 27 | **27** | 0 | 4 |
| DE:278-80, end of 80 | 23 | 18 | 18 | **18** | 0 | 5 |

| Fresh field source | DE:282 correct / sites | DE:278-70 correct / sites | DE:278-80 correct / sites | Controls withheld |
| --- | ---: | ---: | ---: | ---: |
| Northern Hessen Mapillary imagery | 20 / 20 | 20 / 23 | 14 / 17 | 10 / 10 |
| German scenes from Panoramax OSM France | 5 / 6 | 7 / 8 | — | 7 / 7 |
| Southeastern Baden-Württemberg inventory matched to Mapillary images | — | — | 4 / 6 | — |

On the frozen #21 test, DE:282 improved from 26/35 to **31/35**. The first specialist had recognized all 35. The numbered results stayed at 33/47 for 70 and 12/19 for 80, including the four GTSIGN 80 sites where the model still abstained. The evaluation also reran all 3,935 #20 rows. No wrong proposal touched the three qualified codes on a face with verified truth across the three panels. Five of the 16 unlabelled new faces received suggestions, including three 80s, one 70 and one DE:282. These five need a reviewer before any correction. The private file `issue22/review-faces.html` includes the native crops and links to the originals.

## Training and test sites

The experiment added 129 newly verified sign crops from southern Hessen to the 187 real examples used in issue #20. The new sites contributed 51 plain DE:282 signs, 32 numbered 70 endings, 26 numbered 80 endings and 20 active-speed or overtaking controls. Visual readings of the original faces were checked against the discovery labels. Four more candidates were excluded for geographic overlap or perceptual similarity to older examples. Each admitted crop has a source image, bounds, capture sequence, photographer, licence and pixel digest. The fitter used the existing synthetic targets and controls alongside the field data. [Mapillary imagery attribution](https://help.mapillary.com/hc/en-us/articles/115001770409-CC-BY-SA-license-for-open-data)

One 24-epoch training run sampled all 316 field crops from 260 site groups and 2,855 distinct synthetic crops from the existing pool of 7,932. The new classifier checks for a face with diagonal bars and no printed digits when the #20 specialist abstains. The original specialist must also recognize DE:282. Both must satisfy the fixed 0.90 confidence and 0.30 margin criteria. The 24-pixel minimum native side and the c7 routing rule still apply. The model inherits the numbered outputs from #20. A wrong newly accepted plain proposal on a numbered sign counts against both printed codes in qualification. [Training and inference implementation](../../scripts/tsr/train_de_plain_recovery.py)

Before fitting, the independent team froze 114 original faces on 114 physical sites and 113 routes. The nearest new test site was 2.25 km from fitting and 1.00 km from every face set aside in #21. The eligible test included 26 plain DE:282, 31 DE:278-70, 23 DE:278-80 and 17 controls. The 80-ending sites included 17 northern Hessen installations and six from southeastern Baden-Württemberg. One control with a similarity hit against earlier data was kept as diagnostic. Sixteen faces had unresolved print or showed an unrelated object. They stayed in the predictions file. [Previous field test](INDEPENDENT_END_SIGN_SITES.md)

The class rule was set before fitting. Each code needed five fresh positive sites, three opposite sites, three controls, at least 50% correct coverage, zero known wrong substitutions touching that code and fresh coverage matching or exceeding both earlier specialists. The 70 and 80 classes also had to retain their #21 coverage, and DE:282 had to improve on 26/35. Unknown upstream training imagery and unavailable native pixels for 855 older slope examples limit the overlap check. Recorded hashes for those examples were available. [Qualification implementation](../../scripts/tsr/qualify_de_plain_recovery.py)

## Prior difficult cases

All nine #21 DE:282 abstentions were at least 44 pixels on their shorter side. Seven failed the field specialist's confidence test and two were classified outside the end-sign family. There were faded, oblique and low-contrast installations, as well as a large, clear backlit sign. The 18 previously unresolved faces were retained. Six ambiguous Hessen installations supplied 12 additional registered source views. Two sets established the overtaking subtype, one DE:280 and one DE:281. These supplemental labels were used only to check for wrong accepted codes. The #21 denominators were preserved. The historically disputed GTSIGN g064 face still has an unresolved exact code. [GTSIGN original](https://www.mapillary.com/app/?pKey=152984740172809)

Two further checks used adjacent frames after the test was sealed. On GTSIGN g026 the approach confirms an active DE:274-70. The model withheld an end-code proposal. At Freiburg-2439 the city inventory records a 70 ending, but the largest of three native views is only 36 × 35 pixels and the Panoramax copy has identical face pixels. Freiburg-2439 and g064 both received a 70-ending suggestion. Both remain flagged for review, particularly g064 where the publisher identifies DE:282. [GTSIGN g026](https://www.mapillary.com/app/?pKey=4635383303172817) · [Freiburg-2439](https://www.mapillary.com/app/?pKey=1139497264994213)

## Registered 80-ending crop

A read-only provider search located the October 2026 Simmozheim sign under the broad source annotation DE:278. The registered crop is `96e14e88-c48c-516e-ae10-35bf6bc6e4dc`, photograph `616e659e-b128-4510-b20a-b22596af2ab6`. The 120 × 130 face inside the registered PNG matches the source photograph pixel for pixel. Three separate 2018 Mapillary frames show an 80 ending at the same eastbound guardrail and bend. This sign was reserved from fitting and field qualification. Its source revision had no recorded human review. [Registered Inspector crop](https://inspector.streetshots.io/inspector/api/panoramax/crops/96e14e88-c48c-516e-ae10-35bf6bc6e4dc/image) · [Independent field view](https://www.mapillary.com/app/?pKey=1366585670390206)

The provider replay used the original image, face bounds and source revision `04116b56cddbb781fd4f0fdb9c5661f9e6c535afd8746b5fc4f03ac48a154349`. Both #21 and #22 ranked DE:278-60 first at 0.8746 and abstained below 0.90. The provider retained DE:278. Repeated plans matched and all nine staging tables were restored. This is a verified historic 80 that the qualified model still misses.

On the original R07 provider batch, #22 produced 12 changes to DE:278-70, confirmed the existing DE:282 on two more and abstained on 14. All 14 suggestions agreed with the actual human reviews. Replaying all 29 human decisions and their duplicate retries preserved the human value on all 28 eligible rows and kept face 17's corrected DE:278-50 outside the machine batch. All seven staging tables were restored. R07 had been exposed during fitting and measures provider behavior only. The two dry runs made zero production writes. [Provider adapter](../../scripts/tsr/preview_qualified_end_signs.py)

## Reproduction

The private YouSpeed workspace holds the inputs, weights, native review crops and receipts under `output/tsr/vzkat-expansion-20261203`. From the repository root, set `FIELD` to that directory, `R` to `$FIELD/issue22` and `WEIGHTS` to the verified c7 base directory. Use the CPU PyTorch environment from the original field experiments. The earlier #21 qualification reproduced byte for byte before fitting was assessed. Two #22 scoring runs produced identical evaluations and per-face predictions.

```sh
python -m scripts.tsr.train_de_plain_recovery \
  --seal "$R/intake/split.json" --intake "$R/intake/train.jsonl" \
  --seal-sha256 06ca47d9b5b13b78300b2be0466fbce52cb4fca4b6c97b544471167adb42289a \
  --parent "$FIELD/issue20/candidate" --test-partition "$R/holdout/manifest.json" \
  --synthetic "$FIELD/synthetic/manifest.json" --synthetic "$FIELD/issue20/control-synthetic/manifest.json" \
  --output "$R/reproduced-candidate"

python -m scripts.tsr.qualify_de_plain_recovery \
  --issue22 "$R" --inspector ../streetshots-inspector --core ../opensign-core --weights "$WEIGHTS" \
  --seal-sha256 38e148b16cb5395db78a2c30f39279bd283a8dd59bcf2a7309b03d3450f57ab9 \
  --candidate-sha256 20b83558e75e624420982589f1425cdfc9166ddeb08c8a298d02ca77dc613e0c \
  --output "$R/reproduced-qualification"
```

| Artifact under `issue22/` | SHA-256 |
| --- | --- |
| `candidate/weights.pt` | `0f04e7d3524b530d21724f6609510bcc3575b868218420fd6062f8ff0490d1fb` |
| `qualification/evaluation.json` | `6acfee63f30b47550491e982553ffc2b9532389969e05cedfa8c8ca5bc57007b` |
| `qualification/predictions.json` | `34e4e93a4d9344aeee711293459b316931138adf80d8f873457f95b72caec2ce` |
| `provider-preview/receipt.json` (R07) | `8502320ce8bffe051546f8828191c66590dc7a328b04df3dc0480307dfc1d7e8` |
| `provider-search/witness.json` (registered 80) | `4b71d8db95ef42a6c1812b8b66e59578a370aa3b7ce867edc3d8765edc0d4e08` |
| `provider-registered-22/receipt.json` (registered 80) | `11367fc0960f371951d352b251392295bace6b52fc8b91e50c1d42e747e13897` |
