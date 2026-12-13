# YouSpeed website

Quellordner fuer die Kunden-Website des Forschungsprojekts.

- Quelle: `Web/`
- Publish-Ziel: `sites/` (fuer GitHub Pages)

Lokaler Publish-Lauf:

```bash
./scripts/web/publish_web_to_sites.sh
```

Statischer Smoke-Test nach dem Publish:

```bash
node ./scripts/web/check_static_site.mjs sites
```

Der Test prueft lokale Links, referenzierte Assets und In-Page-Anker im GitHub-Pages-Artefakt.

## Version 1.5 website

The App Store and Google Play releases were confirmed on 13 December 2026. Both store links remain primary. The Android download alternative links to the signed 1.5 GitHub release. Minimum versions are iOS 17 and Android 14.

- Edit the four languages in `scripts/web/release-1.5.json` and the shared banner in `scripts/web/reference-copy.json`. Run `node scripts/web/build_localized_site.mjs` to recreate the homepages, structured data, manifest and country pages. The release notes for build 10120 are in `fastlane/metadata/android/<locale>/changelogs/10120.txt`.
- The live display at `#warnstufen` follows the hero. The gallery at `#launch` shows the dashcam first and the optional local trip journal second. The next gallery shows an upcoming lower limit, an inactive time restriction and a wildlife warning. The screenshot links work without JavaScript. The viewer adds a zoom control for wide images on narrow screens.
- The web-ready files in `Web/assets/release-1.5/` are checked in. The iPhone captures come from an isolated simulator build of 1.5 (10119, source at `android-v1.5`) on an iPhone 16 Pro Max. The native trip history table uses four fictional journeys in the debug preview. No personal trip data is included. The dashboard uses the screenshot mode with the upcoming limit and dashcam enabled. Its simulated camera input is the real road frame from `store/artwork/source/real-dashcam-5.5s.png` documented in `store/artwork/dashcam-preview.json`. These are demonstrations, not footage of the displayed journeys.
- Landscape captures were oriented for display and scaled to 1912 × 880, portrait to 660 × 1434. The three Android views use the native 1.5 store screenshots 06–08 from `store/artwork/release-1.5/android/`, scaled to 540 × 960. The source files are identical across the four website locales.
- `python3 scripts/web/render_social_assets.py` maintains the icons, social previews, road backdrop, film poster and earlier store artwork. Existing `assets/release-1.3/` URLs are kept stable. The Android download illustration uses the store demo with the road frame. The earlier film has a version-neutral title.

## Country references and film

- `scripts/web/build_reference_pages.mjs` generates 76 static reference pages in DE/EN/FR/NL: two country indexes, five sign catalogues and twelve penalty tables per language. They use the app’s shared renderers and JSON sources, keeping road contexts, spoken names and missing values consistent with the app.
- `scripts/web/reference-copy.json` contains the localized reference headings, store banners and film text. `Web/reference.js` adds catalogue search; catalogue content remains accessible without JavaScript.
- Pictograms are copied unchanged from `shared/tsr/sign-pictograms/`, with per-image attribution. Swiss artwork with pending redistribution review is omitted; codes and spoken names remain available with a link to ASTRA.
- `sitemap.xml` includes all 82 pages. Reference pages have canonical URLs, language alternates and breadcrumb structured data. Every page, including the homepages, has a fixed yellow banner with the app icon and both official store links. The primary navigation and the reference section link to both reference indexes. The desktop and mobile menus and footer link to StreetShots.
- The homepage film uses the video ID in `store/android/metadata/youtube-preview-1.3.json` and a local poster. The YouTube player loads only after a click; the direct YouTube link is always available.
- Validate reference sources with `node tests/penalty-documentation.test.cjs` and `node tests/traffic-sign-documentation.test.cjs`, alongside the static site smoke test above.

The local publish script regenerates pages and assets before copying `Web/` to `sites/`. This prepares the deployment artifact; pushing it to the Pages branch can deploy the public website and requires explicit approval under the repository guidance.
