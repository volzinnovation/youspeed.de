{country} · Reconcile the full legal sign set with Mapillary, OSM and app semantics

## Outcome

Account for every legally prescribed sign or family in force on the chosen date, including those outside camera or app scope. {jurisdictions}

{signs}

## Repositories and dependencies

Lead **opensign-core**. Survey and Inspector receive the catalogue, Analytics and YouSpeed receive pinned snapshots. Use the shared national catalogue work and the country's legal review.

{sign_links}

## Acceptance criteria

- [ ] Enumerate all instruments, schedules, figure and variant identifiers, amendments, authorisations, temporary works, panels, markings, light signals and legacy transition periods. Preserve original terms. Record parameter domains for open-ended designs. Reconcile independently extracted source totals per section with unique national rows, aliases, exceptions and unresolved locators. Flag any inaccessible scope instead of claiming completeness.
- [ ] Implement `sign-mappings/{iso2}.csv` and `sources.json` with durable IDs. Verify provenance, reuse rights, official SVG and transparent PNG hashes for each displayable face. Separate specimens from exact matches. Keep the numeric speed UI exception. No lookalike or German placeholder.
- [ ] Join [Mapillary detections](https://help.mapillary.com/hc/en-us/articles/115000967191-Object-detections) and [sign taxonomy at a pinned revision](https://github.com/mapillary/mapillary_sprite_source) in both directions. Keep literal IDs, variant, unit, match basis, exact, family, ambiguous, excluded and unmapped cases. An automatic detection alone supplies no verified training label.
- [ ] Verify actual local [OSM conventions](https://wiki.openstreetmap.org/wiki/Key:traffic_sign) against a dated extract. Record physical node and direction, Panoramax image tag, way effect, validity and end condition separately. No inferred tag simply from a national ID. Test a reversed way, stacked plate, unknown variant and sign without a road speed effect.
- [ ] Map to annotation, optional checkpoint index, semantic action, display, reviewed speech, OCR and passage eligibility separately. Regenerate and run Core build `--report` and `--check`. Test reference-only and ambiguous rows in receiving clients without granting live authority.

## Handoff

Supply source reconciliation totals, gap list, review and licence evidence, Core revision, consumer digests and round-trip tests. Distinguish statutory coverage from artwork, model recall and activation.
