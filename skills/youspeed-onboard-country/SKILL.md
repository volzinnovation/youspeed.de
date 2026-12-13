---
name: youspeed-onboard-country
description: Plan, implement or reassess YouSpeed support for a country across StreetShots. Use for legal speed and penalty rules, complete sign catalogues, Mapillary and OSM mappings, offline maps, national vision packs, dual-platform acceptance, road-test budgets and linked GitHub work items.
---

# Onboard one YouSpeed country

Work from the YouSpeed checkout. Read its closest `AGENTS.md`, `README.md`, the sibling `../opensign-core/docs/STREETSHOTS_PORTFOLIO.md` and each affected repository's instructions before editing. Check remotes, active branch, real default branch, dirty files and consumer pins. Preserve existing work. Match the user's scope. Planning does not authorize implementation, publishing, device installs, uploads, paid jobs or bookings.

## Start with evidence

Identify ISO2 (signs and pack), ISO3 (rules), jurisdiction including subdivisions, territorial exclusions, effective date, car class, driving side, speed and distance units, currency, plate languages, UI locales and local clocks. Default planning scope is an ordinary passenger car without a trailer. Call out assumptions and excluded contexts.

From the YouSpeed root, use the script here or its absolute path in the installed skill.

```sh
python3 skills/youspeed-onboard-country/scripts/plan.py GB ES IT AT
python3 skills/youspeed-onboard-country/scripts/plan.py GB --issues
python3 skills/youspeed-onboard-country/scripts/plan.py /path/to/another-country.json --encounters 60
python3 -B skills/youspeed-onboard-country/scripts/test_plan.py
```

The read-only planner writes JSON to stdout. For a new country copy [one profile](references/countries/AT.json) to a fresh file, replace **every** country detail, remove irrelevant notes and verify all sources. Each route entry represents one productive day. Extra profiles need no script changes. Confirm unverified ISO pairs independently. Use `--drives`, `--hours`, `--km` and `--encounters` for the qualification forecast only. The pilot budget comes from the profile.

[GB](references/countries/GB.json), [ES](references/countries/ES.json), [IT](references/countries/IT.json) and [AT](references/countries/AT.json) contain December 2026 research leads. Reopen official texts for the target date before deriving any tariffs. Verify runtime support through installed and downloadable artifacts separately. File presence and historical tag percentages alone cannot establish it.

## Work in dependency order

Use the relevant issue checklists even for local work. Apply [repository and evidence guidance](references/implementation.md) for the concrete contracts, source-to-output trace and tests.

1. [Law](references/issues/law.md) and [national inventory](references/issues/signs.md) can start together. Keep statutory coverage, approved artwork, semantic interpretation, recognition and speed effects separately measurable.
2. Build [offline roads](references/issues/map.md) from verified legal predicates and real local tags. In parallel, prepare [vision candidates](references/issues/model.md) on reviewed independent data. A sign, an OSM road effect and a classifier prediction are three independent claims.
3. [Integrate both clients](references/issues/app.md) using the same reviewed inputs. Inspect iPhone first. Test safe absence, recovery, previous countries and transitions. Never change `shared/speed-limit-reference/` or interpreter semantics as a side effect. Record any need for an explicit product-owner decision separately.
4. [Plan and review field testing](references/issues/field.md) using [pilot and qualification guidance](references/fieldwork.md). Return days for scenarios, reserve and transfers separately. Do not equate time spent with passing a benchmark.

## Track and deliver

Use `--issues` to draft six tasks. Review their language, references, visibility and assumptions before posting. Publish GitHub issues only when requested. Search open and closed issues by jurisdiction, code and deliverable first. Reuse matching work and verify uncertain responses before retrying.

- Put rules, road packages and app parity in `volzinnovation/youspeed.de` under the relevant public initiative. Keep internal links, locations, identities and unreleased artifacts private. Check whether the reference to YouSpeed #37 still applies.
- Follow the private Inspector #3 queue and issue template. Track each cross-repository deliverable once in `volzinnovation/streetshots-inspector` with lead, receiver, dependency, success and failure tests, revision and evidence. Add the initiative and previous checkpoint to each draft. Reuse shared catalogue infrastructure and Survey → Inspector → Analytics handoff work. Link public tasks from the private field checklist. Have each parent point to its children. Read back titles, repositories, links and checklists.
- For each capability return status (missing, reference only, candidate, verified or held), source and build revisions, tested cases, unresolved risks and the next decision. Keep shadow, bundled trial, downloadable pack, production behavior and publication distinct. Revisit at amendments, model or map changes and before rollout.
