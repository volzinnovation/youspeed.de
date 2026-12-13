{country} · Build and qualify a sign detector and classifier for both phones

## Outcome

Produce a reproducible {iso2} candidate and an independent comparison with the frozen baseline. State which classes remain unsupported. {vision}

## Repositories and dependencies

Lead **ws26_hspf_imo_solution** for training and evaluation. Use reviewed Survey/Inspector evidence, the Core catalogue and Analytics intake contract. Verify the exported pair in **YouSpeed**. Inspect the active checkpoint rather than inferring it from a display alias.

## Acceptance criteria

- [ ] Inventory rights, withdrawals, full scenes with boxes, panel crops, backgrounds, negative drives and per-class independent sites. Keep provider predictions, synthetic examples, reviewed labels, map approval and training eligibility separate. Quantify gaps and arrange lawful collection or licensed data where insufficient.
- [ ] Deduplicate original files, pixels and near duplicates across sources and prior training. Group repeated sites, sequences, routes and drives. Freeze hashed train, validation, calibration and untouched test lists before fitting. Pin dataset and model revisions separately, seeds, code, environment, preprocessing and exact class order.
- [ ] Benchmark a frozen shared detector on full scenes by size and road context. Fine-tune only if justified. Train or adapt the country classifier including rejection and hard negatives. Use `scripts/stage_s1_country.py` and `train_s1.py` as starting points after reviewing country constraints. Evaluate supplementary OCR separately. Do not select on the test set.
- [ ] Calibrate per supported action on independent evidence. Report class support, abstentions, confusion and dangerous substitutions, detector recall, encounter precision and recall with intervals, missed valid signs and false activations per km. Compare with old markets for regressions and report underpowered strata.
- [ ] Export Core ML and LiteRT from the same checkpoint. Check output order, normalized boxes, preprocessing, score drift, quantization and decisions on identical inputs. Exercise full-frame and temporal replay plus actual native latency, thermal and fallback tests. Preserve raw score semantics.
- [ ] Record model card, split digests, licence constraints, immutable artifact hashes, manifests, compatibility, Survey aliases if used, receiving registry and rollback tests. Reject mismatched or untrusted packs. Distinguish shadow, bundled trial and signed distribution.

## Handoff

Attach revision links, redacted reports, failure examples and native parity evidence. Record which decisions passed. No dataset publication, remote training spend, sign-off or runtime promotion is implied.
