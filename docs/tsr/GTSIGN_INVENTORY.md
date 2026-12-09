# GTSIGN-220 archive and training admission

The local archive at publisher revision `e235536c26486a42858602b146df40520a75be59` contains 75,538 JPEGs across 220 classes. The three publisher lists also cover 75,538 distinct paths, including 60,423 in train, 7,462 in validation and 7,653 in test. The publisher README reports 75,541 images. The JPEG and split inventories differ by one filename in each direction, giving 75,539 distinct paths across both. The archive has 73,250 unique JPEG digests. [Publisher snapshot and CC BY-SA 4.0 attribution](https://huggingface.co/datasets/miriamcarnot/GTSIGN-220/tree/e235536c26486a42858602b146df40520a75be59)

OpenSign Core's `sign-mappings/sources/gtsign-220-vzkat.json` supplies the exact German catalogue codes, alternatives and unresolved publisher values, including supplementary plates. The receipt pins the projection, publisher class table and source ontology by content hash. The full index has 41,195 source photo IDs, with 8,193 occurring in more than one publisher split.

| Mapping in Core | Publisher classes | Rows across archive and index |
|---|---:|---:|
| Single printed code | 137 | 26,923 |
| Multiple possible printed codes | 70 | 47,583 |
| Partially mapped | 5 | 649 |
| Unresolved | 8 | 384 |

## Reservation and review

The audit groups every crop from a source photo. Identical JPEG bytes link groups across photo IDs, including through chains of repeated files. Holding any frame reserves that entire group. Validation and test membership, an unlisted JPEG, or a missing indexed JPEG also prevent sibling crops from entering training. The following counts use the frozen issue 19–23 evaluation inputs in the command below. Each row has one disposition. The private receipt includes the same counts for each of the 220 publisher classes.

| First applicable disposition | Rows |
|---|---:|
| Archive or split mismatch | 2 |
| Reserved evaluation source or sibling | 112 |
| Reserved publisher group | 31,211 |
| Incomplete or unresolved mapping | 490 |
| Needs an independent visual class decision and site review | 27,581 |
| Needs site and face review | 16,143 |
| **Total** | **75,539** |

The archive-only path is `036/337134054688330_1_O_31.jpg`. The index-only path is `036/4634372543254105_1_S_33.jpg`. The reserve contains 455 distinct numeric Mapillary photo IDs, including 73 present in GTSIGN. For example, issue 21 held the end-of-70 crop `098/1573608876680672_1_S_135.jpg`. The archive contains another publisher-train crop from that photograph, `013/1573608876680672_2_S_21.jpg`. The training admission check rejects both paths.

The publisher's filenames supply source photo IDs. Independent physical installations require registration against the original provider, location and route checks, and visually verified sign faces. The separate issue 19 site audit compared all 205 final training crops against all 136 evaluation candidates including duplicate-route and unusable detections. The nearest pair was 26.37 km apart. Unknown upstream training imagery and unregistered sites remain limitations of the field evaluation.

Issue 19 admitted **68 GTSIGN training crops** comprising 6 curved left, 14 curved right and 48 other printed faces. Class 036 combines curved left, curved right and straight ahead. A target requires two matching unmirrored visual readings, a permitted catalogue alternative, an independently grouped site and a clean source group. A reviewed “other printed face” decision trains the turn verifier's negative class and leaves the exact catalogue subtype unresolved. The receiving workflow binds its final training ledger and held partition to the receipt and verifies the admitted members. Each reviewed PNG must match the specified region of the publisher JPEG pixel for pixel.

## Reproduce

Run from the YouSpeed repository with its TSR Python environment. The paths below assume adjacent checkouts of OpenSign Core and the course project. Use a fresh output directory for each run. Keep the detailed crop index, original photographs, training ledger and weights in the internal workspace.

```sh
FIELD=output/tsr/vzkat-expansion-20261203
SOURCE=../ws26_hspf_imo_solution/work
"$SOURCE/.venv/bin/python" -m scripts.tsr.inventory_gtsign \
  --archive "$SOURCE/downloads/GTSIGN-220-e235536.zip" \
  --metadata "$SOURCE/balanced142/gtsign/metadata" \
  --crosswalk ../opensign-core/sign-mappings/sources/gtsign-220-vzkat.json \
  --reserve "$FIELD/issue20/intake/reserved.jsonl" \
  --reserve "$FIELD/issue21/partition.json" \
  --reserve "$FIELD/issue22/partition.json" \
  --reserve "$FIELD/issue23/partition.json" \
  --reserve "$FIELD/issue19/holdout/manifest.json" \
  --train "$FIELD/issue19/train/intake.jsonl" \
  --output "$FIELD/issue24/inventory"
```

The reserves are the frozen source-image partitions. Issue 20's December holdout uses Panoramax UUIDs. Its separate GTSRB/GTSDB, Commons and Überlingen test assets do not supply Mapillary photo IDs; these are covered by the field workflow's pixel and geographic checks. A training list or a publisher discovery queue would incorrectly withhold additional source photos if passed as an evaluation partition.

The complete crop index hashes to `55790a1f011a35c1f317abf3fe8524c82fc43e1c83f93b97982dd4e5711200c6`. The receipt hashes to `460f5d4f1ec62735131709fe80a754e08fe63540e1e4d4928d92dbd9272912c9` for issue 19's 205-row intake `d3ad557addbc3b0b0e1fbc5cc384ff51d4a4069828063638625d9adba3ef53e4`. Omitting `--train` produces an inventory for planning review without a receiving-workflow admission receipt.

## Pedestrian-crossing drawings

The app uses one `pedestrian_crossing` class for DE:350-10 and DE:350-20. The two drawings indicate the installation side and have the same meaning for the app. OpenSign Core and Inspector retain both exact printed codes for voluntary field inventory. This product decision closes the proposed directional training and review work. [Decision in Inspector #25](https://github.com/volzinnovation/streetshots-inspector/issues/25)

GTSIGN publisher ID 134 covers both drawings. Its 2,197 archived JPEGs represent 1,335 source photographs. After the inventory exclusions, 1,078 crops from 705 photographs remained available for visual screening. The earlier 16 human-reviewed crossing candidates appeared in issues 20 and 22 as end-sign controls.

The completed pilot screened 24 unmirrored publisher crops. Two independent visual readings agreed on nine DE:350-10 and six DE:350-20, leaving nine uncertain. All 15 agreed faces were traced to their source photographs, each from a distinct route, and six were linked to mapped crossing features. The pilot provided source evidence only. Its source manifest SHA-256 is `3d00eaef1a7ebd0af4e28afd4d33153c088e8f1a957a8cca3c2fb4afecb485a4`. Its visual receipt is `a0cf1f464a8b87abd390842c939ea91f49fd63132fc58ae9f7c6583834074753` and its source-location receipt is `fb4891302864c6b295b31f5f6c17e5075fd3462c8042d654c22ac283a6c125d2`.
