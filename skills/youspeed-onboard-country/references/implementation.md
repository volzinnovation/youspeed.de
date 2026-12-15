# Repository and evidence guidance

All paths below start in YouSpeed unless the owner is named. Recheck the checkout and actual manifests. The December 2026 audit found BE, CH, DE, FR and NL sign snapshots, twelve penalty files and no GB, ES, IT or AT targets in either mobile BundleTargets list. The older UK result in `shared/packed-runtime/results/releases/united-kingdom/result.json` counted 16,419 sign nodes, 9,045 unassociated. It did not establish legal applicability. Verify the [UK extract extent](https://download.geofabrik.de/europe/united-kingdom.html) independently of both the phone's jurisdiction and the Northern Ireland legal scope.

## Law to tested warnings

Use the [law checklist](issues/law.md). Work back from the target date through official consolidated texts, original annexes, amending instruments and commencement orders. Verify the table visually where text extraction loses multi-level headers, merged cells or footnotes. Keep an auditable record with one row per distinct scope, interval and consequence. These are working evidence columns, not a proposed app schema.

| Record | Fields |
|---|---|
| Source | source ID, authority, language, URL, edition and digest, retrieval date, section, paragraph, table cell, effect from/to, territorial extent, reviewer |
| Default or override | predicate ID, source IDs, jurisdiction, vehicle, road type, built-up evidence, signs, exclusions, scheduled conditions, threshold in original units, unknown case |
| Penalty | predicate ID, measure (legal excess or assessed speed), posted limit, bounds and inclusivity, fine type, range and currency, fees, points direction, licence, procedure, discretion, repeat conditions, excluded contexts |
| Trace | source IDs → predicate → rule JSON path → native decoder and renderer → shared fixture ID → expected output and actual result on each client |

Use the same unit all the way to the legal comparison. Preserve the posted face separately from the normalized physical quantity. Test 30 mph at 48.28032 km/h, adjacent inputs and a unit change at the border. Round only for display. In OSM an unqualified numeric speed normally means km/h. Flag implausible local data for review, never reinterpret all bare numerals as mph. Inspect the existing GBR `min_delta_kmh` bands and `money_fine_eur` alias before reuse. Fix supported paths in both engines together. Where inputs cannot distinguish two legal outcomes, withhold the unsupported number and explain the dependency in every supported locale.

Use `shared/Rules/README.md`, `docs/PENALTY_DOCUMENTATION.md` and the CHE and NLD examples in `shared/penalty-rules-tests/`. Include both range endpoints, immediately outside, absent facts and zero. Verify packaged sources and downloaded override, including missing or wrong checksums, attribution, restored state, browser lookup and warning card. Prove a non-speed cancellation cannot cancel a speed limit.

## Legal sign to Mapillary, OSM and client

1. Reconcile a separately enumerated source index to **national** rows in OpenSign Core, never to the classifier class count. For variable designs enumerate legal combinations as bounded rules with examples. Count by jurisdiction, edition and section. Distinguish current, transition, retired, out of scope and unresolved. Report source rows, accounted IDs, duplicate or orphan IDs and gaps per section. Do not label an inaccessible annex complete.
2. Follow Core `sign-mappings/README.md`. The current `build.py` and `core/src/main/assets/tsr/sign_crosswalk.py` contain country lists and German-specific assumptions such as page limits, local language columns, OSM interpretation and artwork checks. Extend the producer before projections. Preserve legacy labels, never borrow a German Synset ID. Use full legal locators and local names. Keep the German DLP intact.
3. For each mapping carry jurisdiction + edition + legal ID + variant, source locator, valid dates, artwork and licence hashes, literal Mapillary label and revision, visual match basis, national codes, annotation ID, optional model checkpoint and index, sign and image tags, affected road tags and predicates, semantic action, display and speech eligibility, OCR support and authority status. Distinguish exact, numeric variant, family, ambiguous, excluded and unresolved. Validate forward and reverse mappings. Published examples, detections and regional counts cannot certify a particular face. Check provider terms independently for display, derivation, training and redistribution.
4. Distinguish a [physical sign](https://wiki.openstreetmap.org/wiki/Key:traffic_sign), an image annotation (`osm|traffic_sign=…`) and a [road speed](https://wiki.openstreetmap.org/wiki/Key:maxspeed). Compare the [Mapillary source vocabulary](https://github.com/mapillary/mapillary_sprite_source) with actual [detections](https://help.mapillary.com/hc/en-us/articles/115000967191-Object-detections). Retain feature, image, detection and sequence identities, direction convention and date. See `docs/tsr/TRAFFIC_SIGN_DISPLAY_MAPPING.md`. Test the current single 180° face-to-reader conversion, strict 30° boundary, heading reversal, last_seen_at freshness and missing/future evidence. A permitted secondary icon confers no speed authority.
5. Example test pair for GB after validating the regulation and local tagging convention. A reviewed diagram 670 showing 30 can describe a 30 mph face. Assert a road effect only with a valid directed attachment and scope. Diagram 671 lacks a printed number. Assert no numeric result without sufficient national-limit context. Test the same face on a parallel exit with a valid mainline sign.
6. Generate from Core with `python3 -B sign-mappings/build.py --report`, then `python3 -B sign-mappings/build.py --check`. Run `python3 -B -m unittest discover -s tests -p test_source_crosswalk.py`. Check the generated national inventory independently of `prolix-*-class-catalog-v1.json`. Every display-eligible nonnumeric sign needs an official-source SVG in originals and matching transparent PNG in png under shared pictograms. Missing rights or assets block display. Preserve the schematic numeric speed UI and review phrases separately.

## Ownership and evidence movement

| Lead | Artifact and receiving check |
|---|---|
| opensign-core | `sign-mappings/<CC>.csv`, `sources.json` and generated assets. Verify reviewed committed bytes and generator revision. |
| streetshots-survey (local opensignmap) | `core-source.lock.json`, `shared/assets/model-builds.json`, `python3 scripts/verify_core_lock.py`. Test national picker, native capture modes, panel order and ZIP round trip. |
| streetshots-inspector | Review each panel, crop and source in both maps. Keep original prediction and reviewer correction. `inspector/export_sign_groups.py` and `inspector/VZKAT_TRAINING.md` govern separate approval paths. Check the German assumptions in `scripts/inspector/vzkat_mapillary.py`. |
| Woladen.de-analytics | `commercial_backend/youspeed/crop_taxonomy/sign-assets.lock.json`, reverse mapping, intake and `scripts/youspeed/build_crop_registry.py`. Check exact native pack hashes, compatibility and update order offline. |
| streetshots-web | Review `scripts/build-verkehrszeichenkataster.mjs` if a national catalogue is intended for that site. The German projection is not a generic importer. |
| YouSpeed | `shared/tsr/sign-assets.lock.json`, `shared/traffic-sign-documentation/`, runtime manifests and `scripts/web/build_reference_pages.mjs`. Compare packaged digests with both native apps. |

Inspect each consumer's pinned revision independently. Within authorized consumer work use the reviewed Core `core/src/main/assets/tsr/sync_sign_crosswalk.py` with the destination and matching `--profile youspeed`, `inspector` or `analytics`. In YouSpeed and Inspector check `python3 -B shared/tsr/sync_sign_crosswalk.py . --verify-local`. Respect repository boundaries. Keep captured evidence and private checkpoints outside Git. Test mismatches, revoked approval, consent withdrawal and repeated import using disposable fixtures.

## Roads to offline bundles

Use [the map checklist](issues/map.md). Keep a matrix of observed tag combination, frequency, way IDs and source revision, resolved direction, legal predicate, expected value/unit or unknown reason, branch geometry and tests. Include explicit and symbolic speeds, `maxspeed:type`, `source:maxspeed`, `zone:maxspeed`, `maxspeed:forward/backward`, lanes, vehicle and [conditional tags](https://wiki.openstreetmap.org/wiki/Key:maxspeed:conditional). Include reversed geometry, one-way exceptions, junctions, bridges, tunnels, service lanes and variable signs without a live value. Test real examples with both travel directions. Report unsupported and conflicting values by region.

- Inspect `scripts/map/settlement_context.py`, `conditional_speed_rules.py`, `approved_sign_groups.py`, `build_traffic_sign_runtime.py`, `extract_packed_sign_nodes.py` and `build_upcoming_path.py`. Check five-country filters, hyphenated codes and German assumptions. A buffered extract, settlement polygon and legal boundary have different meanings. Never activate a Baden-Württemberg approval source in another jurisdiction.
- Review `shared/conditional-speed-rules/README.md` and the shared conformance cases. Extend geographically qualified time zones and local calendars. Preserve unresolved evidence, existing wet preview semantics and full-bundle delivery for conditional changes. Compare Swift and Kotlin adapters with DST folds, midnight, missing weather and ambiguous panels.
- Check `generate_v3_country_bundles.py`, `validate_v3_testing_bundle.py`, `build_packed_release.py` and `packed_catalog.py` under `scripts/map/`. Respect the current target PBF size budget. Pair each region with its ISO3 rule artifact. Reconcile `iphone/SpeedConsumerApp/BundleTargets.top10.json` and `android/app/src/main/assets/BundleTargets.top10.json`, generated `shared/RegionalCoverage/` and manual map polygons. See `docs/TSR_COUNTRY_PACK_DELIVERY.md`. Stage local artifacts only. Never fabricate a published catalog receipt.

## Vision, integration and testing

Use [the model checklist](issues/model.md). The dataset and model archives named `loffenauer/streetshots` have independent histories. Pin full SHAs separately. One consumer's build alias does not identify a checkpoint. Preserve every source licence, withdrawal, split hash and native digest.

- Inspect the training checkout `ws26_hspf_imo_solution/scripts/`. The S1 country staging and validation benchmark support specific older markets. Adapt `stage_s1_country.py`, `train_s1.py`, `benchmark_s1_country.py`, `export_s1_coreml.py` and `export_s1_litert.py` only after checking applicability. Compare a frozen detector against fine-tuning on full scenes. Evaluate the classifier and OCR on independently reviewed panels and end-to-end video.
- Inspect `scripts/tsr/group_splits_v2.py build --help` and validate the resulting manifest with its `validate` subcommand. Supply near-duplicate clusters and geographical links explicitly. Reserve validation within development, separate from calibration and untouched holdout. Compare across months, legacy data and teacher inputs. Report untraceable overlap risks.
- Check `shared/tsr/README.md`, pack, recognition and passage schemas, and `scripts/tsr/foreign-export/build_runtime_pack_metadata.py` for country and licence assumptions. Preserve separate source and exported score contracts. Test withdrawal, untrusted or corrupt input, interrupted switch and old-model callbacks. In `TrafficSignApplicability` inspect exit and access-road guards on **both** sides, including orientation, offside ramps and side-by-side mainline controls. Do not mirror signs or reverse OSM way order for left-hand traffic.
- Apply [the native checklist](issues/app.md). Compare identical cases in `SpeedConsumerTests.swift` and Android country tests, instrument physical devices only when authorized, then follow [fieldwork](fieldwork.md). Documentation and shadow results never unlock the owner-controlled state machine.

Run relevant existing checks and add cases for the new country. A green baseline alone cannot demonstrate onboarding.

```sh
python3 scripts/check_mobile_rules.py
node --test tests/penalty-documentation.test.cjs tests/traffic-sign-documentation.test.cjs
python3 -m pytest -q tests/map scripts/map/tests
python3 -m pytest -q tests/tsr/test_group_splits_v2.py tests/tsr/test_mapping_review.py tests/tsr/test_foreign_runtime_mappings.py tests/tsr/test_sign_pictogram_sets.py tests/tsr/test_country_pack_discovery.py tests/tsr/test_mobile_sign_catalog.py tests/tsr/test_applicability.py
python3 scripts/speed_limit_reference/check.py
```
