# Planning paired road tests

## First visit

Use one car, one driver and an observer, paired and mounted iPhone and Android builds, an already prepared offline package and a reviewed candidate. Allow two different daylight drives of about 90 minutes per productive day plus setup, breaks, parked verification, secure backup and triage. The initial profiles propose short regional pilots. Validate daylight, legal permissions, safe stopping places, weather, local travel and availability before fixing dates. The times are planning assumptions.

| Market | Productive | Flexible | Internal transfers | In-country total | Scope |
|---|---:|---:|---:|---:|---|
| UK | 6 | 2 | 2 | 10 | England 2, Wales 1, Scotland 1, Northern Ireland 2. Allow one repositioning day in Great Britain and one for the Northern Ireland leg. |
| Spain | 4 | 1 | 0 | 5 | Mainland urban, motorway, conventional and regional-language border corridors |
| Italy | 4 | 1 | 0 | 5 | Northern urban, interurban, motorway and Alpine routes |
| Austria | 3 | 1 | 0 | 4 | City, environmental or variable corridor and Alpine border routes |
| Total | 17 | 5 | 2 | 24 | Excludes international travel, rest, development, review and later qualification |

Treat these as independent trips. For a combined Austria and Italy trip, one crossing can exercise both transitions. Count a shared drive once. Keep the spare day unless both devices have verified evidence. A Great Britain-only visit leaves Northern Ireland untested. No national coverage claim follows from a regional pilot.

## Pilot decision

Before departure test a short paired run with actual road context, camera availability where authorized, and export. The Belgium pilot had 3,018 unknown decisions (`docs/TSR_APPLICABILITY_BELGIUM_PILOT.md`). The 28 September France–Germany run lost iPhone comparability after restart (`docs/FR_DE_DRIVE_REVIEW_2026-09-28.md`). The October BW drive logged position but no usable camera frames (`docs/MOBIDATA_BW_V1_5_DRIVE_REVIEW_2026-10-21.md`). Verify usable samples on both devices at the first stop. Raw photo or event counts do not estimate reviewed encounters.

Maintain a private ledger by block, candidate hashes, jurisdiction, device pair, independent route group, daylight/camera state, known/unknown outcomes, km, hours, reviewed sites, missing scenarios, failures, retest disposition and evidence hash. Use the [field checklist](issues/field.md). Record the legal basis per processing purpose and country. If camera operation or retention is unresolved, narrow field objectives to permitted observations and use licensed replay for camera gaps. Never invent ground truth from the app's prediction.

## Separate qualification forecast

Read `shared/tsr/applicability/qualification-gates-v1.json` again. It describes an engineering benchmark for sign applicability. Applying it **per market** is a planning choice. It does not impose a new legal, product or release rule. The script calculates the maximum of each ceiling of required volume divided by usable volume per day. At two independent drives, three hours, 100 km and 100 usable reviewed encounters daily the 20-drive, 10-hour, 500-km and 1,000-encounter minima take 10, 4, 5 and 10 productive days respectively. At 60 usable encounters the maximum becomes 17. These are sensitivity cases, with no measured local yield yet. Zero rate means no finite estimate.

Reforecast using actual eligible volume after day one. For each measure use the remaining deficit after excluding development and duplicate material. Also divide each missing scenario count by its own observed yield. The current minimum is 30 encounters per scenario. If no examples appear, plan a targeted route or report the gap. A shared physical site, repeated drive or second phone does not supply independent evidence. Do not double-count the pilot against a later campaign unless the protocol and candidate were frozen beforehand and the data remained untouched.

Report confidence bounds and every gate including wrong-way, duplicates, device profiles and holdout identity. A null threshold, missing approval or inadequate stratum blocks qualification. Budget separate time for review and remediation. A passed benchmark alone grants no permission to enable behavior.
