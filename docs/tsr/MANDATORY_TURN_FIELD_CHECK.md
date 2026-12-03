# Mandatory turns on independent German field signs

OpenSign Core identifies the curved mandatory right arrow as `DE:209` and the curved left arrow as `DE:209-10`. GTSRB publisher classes 33 and 34 have those respective meanings. GTSIGN-220 class 36 combines both with the straight-ahead sign. Its publisher label alone cannot determine the arrow direction. [Core GTSRB mapping](https://github.com/volzinnovation/opensign-core/blob/f7773281d4fcbdbe4ed2691151056d9f1646b258/sign-mappings/sources/gtsrb-final-field-classes.csv) · [Core GTSIGN mapping](https://github.com/volzinnovation/opensign-core/blob/663804f/sign-mappings/sources/gtsign-220-vzkat.json)

## Origin of the reversals

The first ten unreflected publisher crops in each direction visibly match the expected class. The PyTorch, Android LiteRT and iOS Core ML versions of c7 gave identical top predictions on all 330 publisher turn crops on the host CPU. They agreed on the class indices, unmirrored 96 × 96 RGB input, bilinear resizing and the wrong-side predictions. The c6 teacher already reversed 113 of 210 right arrows and 84 of 120 left arrows. The S1 parent and c7 agreed on every one of the 330 faces. S1 augmentation included positive scaling, translation and intensity changes. Its documented recipe has no horizontal flips.

Of 40 distinct S1 training groups inspected in hash order, six had visibly incorrect directional labels. These six came from model-generated labels, including Panoramax model outputs. This sample establishes that wrong labels reached training. It cannot establish how common the errors were across the 581 turn-labelled examples. [Original orientation and lineage audit](https://github.com/volzinnovation/streetshots-inspector/issues/19#issuecomment-7392962649)

## Fit and holdout

The internal verifier trained on two agreeing face readings per source. Its 205 independent sites comprise 62 right arrows, 54 left arrows and 89 controls. It used 68 native GTSIGN crops and 137 additional Mapillary crops. GTSIGN contributed 14 right arrows, six left arrows and 48 controls. All 205 sites were sampled. The frozen 32-epoch fit used unmirrored crops and three candidate outputs. The verifier runs only when c7 chooses one of its two mandatory-turn outputs. An exact-code suggestion requires a native short side of at least 24 pixels and agreement across three image views, each with a probability of at least 0.95 and margin of at least 0.35. When it abstains, the composed classifier retains the raw c7 label.

The fresh test consisted of 129 field sites on distinct routes, including 31 right arrows, 25 left arrows and 73 controls. Seven additional diagnostic crops exercised repeated routes and non-sign regions. Source photographs came from northern Hessen, southeastern Baden-Württemberg and German Panoramax sequences. Each native crop was checked against its registered parent photograph. The closest training and test locations were 26.4 km apart. The image audit compared available ancestor pixels and both GTSRB splits. For 855 older S2 training items only an archived hash remained available. The publisher benchmark reports image counts because multiple views can depict one sign. [Frozen acceptance rules](https://github.com/volzinnovation/streetshots-inspector/issues/19#issuecomment-7395890928)

## Results

Both directions met the frozen criteria for reviewer-supervised suggestions. All 46 suggestions on fresh targets were correct. The 73 fresh controls and seven diagnostics received no turn suggestions.

| Panel and printed face | Signs or images | Correct exact suggestions | Abstentions | Correct c7 output | Correct with c7 fallback |
| --- | ---: | ---: | ---: | ---: | ---: |
| Fresh right, DE:209 | 31 sites | 27 | 4 | 9 | 29 |
| Fresh left, DE:209-10 | 25 sites | 19 | 6 | 7 | 20 |
| GTSRB right | 210 images | 105 | 105 | 28 | 127 |
| GTSRB left | 120 images | 78 | 42 | 44 | 114 |

Zero accepted suggestions were wrong across all 12,766 inputs. The 12,300 other GTSRB images received no directional suggestions. The incumbent and composed labels agreed on all fresh controls, including 15/15 correct curve warnings, 12/12 straight-or-turn, 15/15 keep-side and 6/6 straight-ahead. For eight immediate arrows, six had a comparable exact c7 label and all six were correct. On the publisher benchmark the two models each got 150/150 curve warnings, 174/180 straight-or-turn and 719/780 keep-side images correct.

Ten fresh target sites received no suggestion. One native face was too small, six fell below the three-view confidence rule and c7 classified three left-turn faces as slopes, bypassing the verifier. Falling back to c7 leaves seven incorrect fresh targets. Among the 330 publisher turn images, the composed model still reversed 81 right arrows and three left arrows, down from 180 and 73. These outcomes support displaying an unverified state on abstention.

A separate evaluator decoded the field photos and all GTSRB originals, implemented the translated views and decision rule independently, and reproduced all 12,766 outcomes and all 867 per-view confidence and margin values exactly. The evaluation SHA-256 is `3d41c67333641c23cd8945bce48a6afe832cef485120fae52aa73bacf0b44671`, the face predictions are `f99e9c6bda12ccd9682081bb6787a8037517bea38571c7d5ad94a70e31a93fd0`, and the independent comparison is `5b9ae6c39481a885b91b1aede1630d2aac6c6eede2917f73a27edb542796cc0b`.

## Reproduction

The command runs against the internally retained manifests, original field images, checkpoint and publisher archives. It verifies source hashes and native ROI pixels, checks the trained candidate and site partition, reproduces 2,790 prior c7 results and checks all 330 native-runtime turn decisions. Use a new output directory. Detailed face predictions remain in the private evidence workspace.

```sh
ROOT=output/tsr/vzkat-expansion-20261203
PYTHON=../ws26_hspf_imo_solution/work/.venv/bin/python
"$PYTHON" -m scripts.tsr.qualify_de_mandatory_turn \
  --issue "$ROOT/issue19" --core ../opensign-core --inspector ../streetshots-inspector \
  --weights /private/tmp/survey-b52-s2/candidate2 \
  --candidate-sha a312f33a3d48d69cf3cc1fa0dca08c68e883fa59b4985aff0a864e68fb170fed \
  --output "$ROOT/issue19/reproduced"
```

The registered training split is `2afab1ca516eae939c06fcdeb803a81843f59d7affd33c9a4bf4ca0ead1e29d1`. The held-out manifest is `b991f331045bfae34c5d986306dd499603c8ec97b18e269d42da875b9b71acd7`. The fitted weights are `a8092384dd02b599039200bc18951d6b9fab92a34005c69aaf9ef37591b32610`.
