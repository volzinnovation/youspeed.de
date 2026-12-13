{country} · Derive speed defaults and penalty warnings from primary law

**{iso2} / {iso3} · {unit} · {currency} · ordinary passenger car**

{jurisdictions}

{law}

## Legal evidence and implementation

- [ ] Pin the legal position on a named date. Record the official edition, sections and table cells, territorial extent, effective and repeal dates, amendments, retrieval date, source digest and independent review. Resolve commencement and local exceptions before enabling a row. Scope towing, novice, commercial, repeat and special vehicles explicitly.
- [ ] Build a trace from each rule to its predicate, input unit, posted or statutory limit, assessed speed, inclusive bounds, outcome and fixture ID. Separate enforceable limits, measurement corrections, enforcement choices and illustrative GPS warnings. No assumed tolerance. Keep ranges, fees, points direction, licence effects, court and criminal referrals distinct. Missing is different from zero.
- [ ] Review or create `shared/Rules/{iso3}-rules.json`, use one source for both clients and offline attribution. Check the ISO pair, currency and both engines starting with `SpeedPenaltyRules.swift` and `PenaltyCountrySelection.kt`. Propose a compatible extension where the existing schema loses meaning. Withhold unrepresentable amounts or applicability.
- [ ] Add `shared/penalty-rules-tests/{iso3}-cases.json` consumed by Swift and Kotlin. Exercise below/at/above every boundary, no excess, conflicting jurisdiction, absent road or driver context and local date changes. Test indicative text, placeholders, amounts, points, bans and silence in both apps and the shared Info renderer.
- [ ] Run `python3 scripts/check_mobile_rules.py` and `node --test tests/penalty-documentation.test.cjs`. Attach native case counts, byte comparison for built apps and a legal review record. Recheck at release and assign an amendment review date.

## Starting sources to consolidate

{law_links}

Deliver the reviewed rule digest and unresolved cases to the map and app work. Do not change the protected reference policy.
