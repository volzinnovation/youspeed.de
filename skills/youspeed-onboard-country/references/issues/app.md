{country} · Integrate maps, sign recognition and warnings on iPhone and Android

**{iso2} / {iso3} · {side}-hand traffic · {unit} · {currency}**

{app}

## Acceptance criteria

- [ ] Inspect iPhone first. Trace ISO routing, `RoadSpeedDefaults`, V3 lookup, conditional interpretation, `TrafficSignPresentation.swift`, `TrafficSignDisplay.kt`, OCR language and speech on both platforms. Decouple road language from UI locale. Verify units and currencies from acquisition through dashboard, warnings, previews, trip output and spoken feedback.
- [ ] Verify reviewed catalogue, model indices and hashes. Use identical official SVG/transparent PNG assets, keeping numeric speed UI schematic. Test offline Info, search, labels, silence, notices and fallback. Review `scripts/web/build_reference_pages.mjs`, user guides and supported-market claims. Stage only.
- [ ] Test first fix, verified installation, metered-data opt-in, offline cold restore, missing or corrupt packs, installed vs bundled rules, update/rollback, border oscillation and return. Align country, road, rules, catalogue and model generation. A stale prediction or unsupported country must never inherit an unrelated national model or legal result.
- [ ] Replay numeric, zone, end, town, supplementary and advisory cases including simultaneous valid and wrong-road signs. Contrast immediate display, spoken output, finalized passage, durable assertion, correction and observation. Exercise OCR ambiguity and time changes. Keep applicability in shadow. Coordinate with #37 without changing the owner-locked state machine or interpreter semantics.
- [ ] Run native tests, `node --test tests/traffic-sign-documentation.test.cjs tests/penalty-documentation.test.cjs`, `python3 scripts/speed_limit_reference/check.py` and the country-pack/asset tests. Compare common fixtures and sustained device results on iPhone and Android including accelerator fallback, camera coexistence, start latency, thermals and battery.
- [ ] Attach the exact candidate revisions, manifest digests, device results and redacted field verdict for each capability. Leave unvalidated functions off. Preserve marketing version 1.5. Release, signing and deployment need separate authorization.

A catalogue entry, map package and evaluation pack each prove different things. Report which are usable independently.
