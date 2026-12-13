import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


def _load_module(module_path: Path, module_name: str):
    spec = importlib.util.spec_from_file_location(module_name, module_path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load module at {module_path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    return module


REPO_ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO_ROOT / "scripts" / "map"))
MODULE = _load_module(
    REPO_ROOT / "scripts" / "map" / "generate_v3_country_bundles.py",
    "generate_v3_country_bundles",
)


class GenerateV3CountryBundlesPlanTests(unittest.TestCase):
    def _target(self, region="baden-wuerttemberg", country_name="Germany", iso2="DE", iso3="DEU"):
        return MODULE.BundleTarget(
            country_name=country_name, country_id=country_name.lower(), iso2=iso2, iso3=iso3,
            region_id=region,
            pbf_url=f"https://download.geofabrik.de/europe/{country_name.lower()}/{region}-latest.osm.pbf",
            poly_url=f"https://download.geofabrik.de/europe/{country_name.lower()}/{region}.poly", is_shard=True,
        )

    def test_settlement_context_is_separate_from_live_latest(self):
        target = self._target()
        MODULE._validate_settlement_context([target], enabled=True)
        commands = MODULE._bundle_commands(
            repo_root=REPO_ROOT, target=target, bundle_version="2026-09-14-settlement-pilot",
            max_geom_points=24, db_compression="gzip", release_tag="",
            skip_release_urls=True, build_settlement_context=True,
        )
        build = next(c for c in commands if any(x.endswith("build_spatialite_v3.py") for x in c))
        package = next(c for c in commands if any(x.endswith("publish_v3_bundle.py") for x in c))
        self.assertIn("--build-settlement-context", build)
        self.assertIn("--build-osm-town-runtime", build)
        self.assertNotIn("--traffic-sign-geojson", build)
        self.assertEqual(build[build.index("--country-code") + 1], "DE")
        self.assertEqual(package[package.index("--bundle-dir-name") + 1], "2026-09-14-settlement-pilot")
        self.assertNotIn("--github-release-tag", package)

    def test_french_settlement_bundle_includes_rules_and_supported_app_version(self):
        commands = MODULE._bundle_commands(
            repo_root=REPO_ROOT, target=self._target("corse", "France", "FR", "FRA"),
            bundle_version="2026-09-24-review", max_geom_points=24,
            db_compression="gzip", release_tag="corse", skip_release_urls=False,
            build_settlement_context=True,
        )
        self.assertEqual(commands[2][commands[2].index("--min-app-version") + 1], "1.1.1")
        self.assertEqual(commands[2][commands[2].index("--penalty-rules-file-name") + 1], "FRA-rules.json")
        self.assertIn(str(REPO_ROOT / "shared/Rules/FRA-rules.json"), commands[2])
        self.assertEqual(commands[1][commands[1].index("--country-code") + 1], "FR")
        self.assertIn("--build-way-links", commands[1])
        self.assertIn("--build-upcoming-path", commands[1])
        self.assertEqual(commands[1][commands[1].index("--way-links-schema") + 1], "detailed")

    def test_swiss_bundle_includes_detailed_links_and_rules_with_settlement_opt_in(self):
        for settlement in (False, True):
            with self.subTest(settlement=settlement):
                commands = MODULE._bundle_commands(
                    repo_root=REPO_ROOT,
                    target=self._target("switzerland", "Switzerland", "CH", "CHE"),
                    bundle_version="2026-09-27-swiss-test", max_geom_points=24,
                    db_compression="gzip", release_tag="switzerland",
                    skip_release_urls=True, build_settlement_context=settlement,
                )
                build, publish = commands[1:]
                self.assertIn("--build-way-links", build)
                self.assertEqual(build[build.index("--way-links-schema") + 1], "detailed")
                self.assertEqual("--build-settlement-context" in build, settlement)
                self.assertEqual(
                    publish[publish.index("--penalty-rules") + 1],
                    str(REPO_ROOT / "shared/Rules/CHE-rules.json"),
                )
                self.assertEqual(publish[publish.index("--penalty-rules-file-name") + 1], "CHE-rules.json")
                self.assertEqual(publish[publish.index("--country-code") + 1], "CHE")
                self.assertEqual(
                    publish[publish.index("--bundle-dir-name") + 1],
                    "2026-09-27-swiss-test" if settlement else "latest",
                )
                self.assertNotIn("--github-release-tag", publish)
                if settlement:
                    self.assertEqual(build[build.index("--country-code") + 1], "CH")
                    self.assertEqual(publish[publish.index("--min-app-version") + 1], "1.1")

    def test_swiss_mobile_targets_map_the_shared_penalty_rules(self):
        configs = [
            REPO_ROOT / "iphone/SpeedConsumerApp/BundleTargets.top10.json",
            REPO_ROOT / "android/app/src/main/assets/BundleTargets.top10.json",
        ]
        self.assertEqual(configs[0].read_bytes(), configs[1].read_bytes())
        for path in configs:
            with self.subTest(config=path):
                country = next(
                    row for row in MODULE._load_bundle_target_config(path)
                    if row.country_id == "switzerland"
                )
                self.assertEqual(country.iso2, "CH")
                self.assertEqual(country.country_code, "CHE")
                self.assertEqual(country.penalty_rules_file, "CHE-rules.json")
                self.assertEqual(country.penalty_rules_source, "shared/Rules/CHE-rules.json")
                rules = json.loads((REPO_ROOT / country.penalty_rules_source).read_text())
                self.assertEqual(rules["country_code"], country.country_code)

    def test_workflow_builds_swiss_detailed_links_without_enabling_settlement(self):
        workflow = (REPO_ROOT / ".github/workflows/generate_country_bundles.yml").read_text()
        build_script = workflow.split("          build_cmd=(", 1)[1].split(
            '\n          "${build_cmd[@]}"', 1
        )[0]
        build_script = 'build_cmd=(' + build_script + '\n"${build_cmd[@]}"\n'
        for iso2, settlement, expected_settlement, expected_links in (
            ("CH", False, False, True),
            ("CH", True, True, True),
            ("FR", False, True, True),
            ("NL", False, False, False),
        ):
            with self.subTest(iso2=iso2, settlement=settlement):
                script = build_script
                replacements = {
                    "steps.plan.outputs.region_slug": "test-region",
                    "steps.plan.outputs.input_pbf_path": "/tmp/test.osm.pbf",
                    "steps.plan.outputs.iso2": iso2,
                    "inputs.build_settlement_context": str(settlement).lower(),
                }
                for expression, value in replacements.items():
                    script = script.replace("${{ " + expression + " }}", value)
                self.assertNotIn("${{", script)
                # Intercept the actual workflow argv; do not build or publish data.
                result = subprocess.run(
                    ["bash", "-c", 'python3() { printf "%s\\n" "$@"; };\n' + script],
                    check=True, capture_output=True, text=True,
                )
                command = result.stdout.splitlines()
                self.assertEqual("--build-settlement-context" in command, expected_settlement)
                self.assertIn("--build-upcoming-path", command)
                self.assertEqual("--build-way-links" in command, expected_links)
                self.assertEqual(command[command.index("--country-code") + 1], iso2)
                if expected_links:
                    self.assertEqual(command[command.index("--way-links-schema") + 1], "detailed")

    def test_settlement_context_accepts_multiple_regions_and_countries(self):
        targets = [
            self._target("bayern"),
            self._target("utrecht", "Netherlands", "NL", "NLD"),
        ]
        MODULE._validate_settlement_context(targets, enabled=True)

    def test_plan_targets_splits_large_country_into_children(self) -> None:
        index_payload = {
            "features": [
                {
                    "properties": {
                        "id": "netherlands",
                        "name": "Netherlands",
                        "parent": "europe",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/netherlands-latest.osm.pbf",
                            "poly": "https://download.geofabrik.de/europe/netherlands.poly",
                        },
                        "iso3166-1:alpha2": ["NL"],
                    }
                },
                {
                    "properties": {
                        "id": "drenthe",
                        "name": "Drenthe",
                        "parent": "netherlands",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/netherlands/drenthe-latest.osm.pbf",
                        },
                    }
                },
                {
                    "properties": {
                        "id": "utrecht",
                        "name": "Utrecht",
                        "parent": "netherlands",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/netherlands/utrecht-latest.osm.pbf",
                            "poly": "https://download.geofabrik.de/europe/netherlands/utrecht.poly",
                        },
                    }
                },
                {
                    "properties": {
                        "id": "bermuda",
                        "name": "Bermuda",
                        "parent": "netherlands",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/north-america/bermuda-latest.osm.pbf",
                        },
                    }
                },
                {
                    "properties": {
                        "id": "romania",
                        "name": "Romania",
                        "parent": "europe",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/romania-latest.osm.pbf",
                            "poly": "https://download.geofabrik.de/europe/romania.poly",
                        },
                        "iso3166-1:alpha2": ["RO"],
                    }
                },
            ]
        }
        by_id, children = MODULE._build_index_maps(index_payload)
        ranking = [
            MODULE.RankingCountry(
                rank=1,
                country="Netherlands",
                iso2="NL",
                geofabrik_id="netherlands",
                pbf_url="https://download.geofabrik.de/europe/netherlands-latest.osm.pbf",
                pbf_size_bytes=1_300_000_000,
            ),
            MODULE.RankingCountry(
                rank=2,
                country="Romania",
                iso2="RO",
                geofabrik_id="romania",
                pbf_url="https://download.geofabrik.de/europe/romania-latest.osm.pbf",
                pbf_size_bytes=300_000_000,
            ),
        ]

        targets = MODULE.plan_targets_from_top_countries(
            ranking_rows=ranking,
            index_by_id=by_id,
            child_regions_by_parent=children,
            top_n=2,
            max_country_pbf_bytes=1_000_000_000,
        )

        self.assertEqual(len(targets), 3)
        self.assertEqual(targets[0].region_id, "netherlands/drenthe")
        self.assertEqual(targets[0].iso3, "NLD")
        self.assertEqual(
            targets[0].poly_url,
            "https://download.geofabrik.de/europe/netherlands/drenthe.poly",
        )
        self.assertTrue(targets[0].is_shard)
        self.assertEqual(targets[1].region_id, "netherlands/utrecht")
        self.assertTrue(targets[1].is_shard)
        self.assertEqual(targets[2].region_id, "romania")
        self.assertFalse(targets[2].is_shard)

    def test_plan_targets_for_country_prefers_shards_when_large(self) -> None:
        index_payload = {
            "features": [
                {
                    "properties": {
                        "id": "germany",
                        "name": "Germany",
                        "parent": "europe",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/germany-latest.osm.pbf",
                            "poly": "https://download.geofabrik.de/europe/germany.poly",
                        },
                        "iso3166-1:alpha2": ["DE"],
                    }
                },
                {
                    "properties": {
                        "id": "baden-wuerttemberg",
                        "name": "Baden-Wuerttemberg",
                        "parent": "germany",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/germany/baden-wuerttemberg-latest.osm.pbf",
                        },
                    }
                },
                {
                    "properties": {
                        "id": "bermuda",
                        "name": "Bermuda",
                        "parent": "germany",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/north-america/bermuda-latest.osm.pbf",
                        },
                    }
                },
            ]
        }
        by_id, children = MODULE._build_index_maps(index_payload)
        targets = MODULE.plan_targets_for_country(
            country_id="germany",
            index_by_id=by_id,
            child_regions_by_parent=children,
            max_country_pbf_bytes=1_000_000_000,
            country_pbf_size_bytes=4_000_000_000,
        )

        self.assertEqual(len(targets), 1)
        self.assertEqual(targets[0].region_id, "germany/baden-wuerttemberg")
        self.assertEqual(targets[0].iso3, "DEU")
        self.assertTrue(targets[0].is_shard)

    def test_plan_targets_for_country_keeps_single_bundle_when_small(self) -> None:
        index_payload = {
            "features": [
                {
                    "properties": {
                        "id": "romania",
                        "name": "Romania",
                        "parent": "europe",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/romania-latest.osm.pbf",
                            "poly": "https://download.geofabrik.de/europe/romania.poly",
                        },
                        "iso3166-1:alpha2": ["RO"],
                    }
                },
                {
                    "properties": {
                        "id": "bucharest",
                        "name": "Bucharest",
                        "parent": "romania",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/romania/bucharest-latest.osm.pbf",
                        },
                    }
                },
            ]
        }
        by_id, children = MODULE._build_index_maps(index_payload)
        targets = MODULE.plan_targets_for_country(
            country_id="romania",
            index_by_id=by_id,
            child_regions_by_parent=children,
            max_country_pbf_bytes=1_000_000_000,
            country_pbf_size_bytes=300_000_000,
        )

        self.assertEqual(len(targets), 1)
        self.assertEqual(targets[0].region_id, "romania")
        self.assertEqual(targets[0].iso3, "ROU")
        self.assertFalse(targets[0].is_shard)

    def test_plan_single_region_target_uses_iso_override(self) -> None:
        index_payload = {
            "features": [
                {
                    "properties": {
                        "id": "germany/bayern",
                        "name": "Bayern",
                        "parent": "germany",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/germany/bayern-latest.osm.pbf",
                            "poly": "https://download.geofabrik.de/europe/germany/bayern.poly",
                        },
                    }
                }
            ]
        }
        by_id, _ = MODULE._build_index_maps(index_payload)

        target = MODULE.plan_single_region_target(
            region_id="germany/bayern",
            index_by_id=by_id,
            iso2_override="de",
        )

        self.assertEqual(target.region_id, "germany/bayern")
        self.assertEqual(target.iso2, "DE")
        self.assertEqual(target.iso3, "DEU")
        self.assertEqual(target.country_id, "germany")

    def test_plan_single_region_target_country_id_for_country_level_region(self) -> None:
        index_payload = {
            "features": [
                {
                    "properties": {
                        "id": "romania",
                        "name": "Romania",
                        "parent": "europe",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/romania-latest.osm.pbf",
                        },
                    }
                }
            ]
        }
        by_id, _ = MODULE._build_index_maps(index_payload)
        target = MODULE.plan_single_region_target(
            region_id="romania",
            index_by_id=by_id,
            iso2_override="ro",
        )
        self.assertEqual(target.country_id, "romania")

    def test_load_bundle_target_config_and_plan_country_targets(self) -> None:
        index_payload = {
            "features": [
                {
                    "properties": {
                        "id": "germany",
                        "name": "Germany",
                        "parent": "europe",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/germany-latest.osm.pbf",
                        },
                    }
                },
                {
                    "properties": {
                        "id": "germany/bayern",
                        "name": "Bayern",
                        "parent": "germany",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/germany/bayern-latest.osm.pbf",
                        },
                    }
                },
                {
                    "properties": {
                        "id": "germany/berlin",
                        "name": "Berlin",
                        "parent": "germany",
                        "urls": {
                            "pbf": "https://download.geofabrik.de/europe/germany/berlin-latest.osm.pbf",
                        },
                    }
                },
            ]
        }
        by_id, _ = MODULE._build_index_maps(index_payload)
        payload = {
            "format": "youspeed.v3.bundle.targets",
            "schema_version": 1,
            "variant": "v3",
            "max_country_pbf_bytes": 1000000000,
            "countries": [
                {
                    "rank": 8,
                    "country_id": "germany",
                    "country_code": "DEU",
                    "iso2": "DE",
                    "mode": "regional_shards",
                    "include_in_top_country_sequence": False,
                    "regions": [
                        {"region_id": "germany/bayern"},
                        {"region_id": "germany/berlin"},
                    ],
                }
            ],
        }
        with tempfile.TemporaryDirectory(prefix="youspeed-target-config-") as td:
            path = Path(td) / "BundleTargets.top10.json"
            path.write_text(json.dumps(payload), encoding="utf-8")
            cfg = MODULE._load_bundle_target_config(path)

        self.assertEqual(len(cfg), 1)
        self.assertFalse(cfg[0].include_in_top_country_sequence)
        self.assertEqual(MODULE._top_country_sequence_config(cfg), [])
        targets = MODULE.plan_targets_for_country_from_config(
            config_country=cfg[0],
            index_by_id=by_id,
        )
        self.assertEqual([t.region_id for t in targets], ["germany/bayern", "germany/berlin"])
        self.assertTrue(all(t.is_shard for t in targets))

        forced_targets = MODULE.plan_targets_for_country_from_config(
            config_country=cfg[0],
            index_by_id=by_id,
            force_single_country=True,
        )
        self.assertEqual([t.region_id for t in forced_targets], ["germany"])
        self.assertFalse(forced_targets[0].is_shard)

    def test_top_country_sequence_config_keeps_opted_in_countries_only(self) -> None:
        config_countries = [
            MODULE.BundleTargetConfigCountry(
                rank=1,
                country_id="netherlands",
                country_code="NLD",
                iso2="NL",
                mode="single_country",
                regions=[MODULE.BundleTargetConfigRegion(region_id="netherlands")],
            ),
            MODULE.BundleTargetConfigCountry(
                rank=8,
                country_id="germany",
                country_code="DEU",
                iso2="DE",
                mode="regional_shards",
                regions=[MODULE.BundleTargetConfigRegion(region_id="germany/bayern")],
                include_in_top_country_sequence=False,
            ),
            MODULE.BundleTargetConfigCountry(
                rank=10,
                country_id="united-kingdom",
                country_code="GBR",
                iso2="GB",
                mode="single_country",
                regions=[MODULE.BundleTargetConfigRegion(region_id="united-kingdom")],
            ),
        ]

        filtered = MODULE._top_country_sequence_config(config_countries)

        self.assertEqual([row.country_id for row in filtered], ["netherlands", "united-kingdom"])

    def test_derive_poly_url_from_pbf_url(self) -> None:
        self.assertEqual(
            MODULE._derive_poly_url_from_pbf_url(
                "https://download.geofabrik.de/europe/netherlands-latest.osm.pbf"
            ),
            "https://download.geofabrik.de/europe/netherlands.poly",
        )

    def test_catalog_command_uses_country_latest_path(self) -> None:
        cmd = MODULE._catalog_command(
            repo_root=Path("/tmp/repo"),
            country_id="germany",
            bundle_version="2026-03-02",
            region_ids=["germany/bayern", "germany/berlin"],
        )
        self.assertIn("--manifest", cmd)
        self.assertIn(
            "/tmp/repo/mapdata/bundles/v3/germany-bayern/latest/germany-bayern_manifest.json",
            cmd,
        )
        self.assertIn(
            "/tmp/repo/mapdata/bundles/v3/germany-berlin/latest/germany-berlin_manifest.json",
            cmd,
        )
        self.assertEqual(
            cmd[-1],
            "/tmp/repo/mapdata/bundles/v3/germany/latest/germany_catalog.json",
        )

    def test_id_based_asset_name_helpers(self) -> None:
        self.assertEqual(MODULE._db_asset_name("germany"), "germany_speeds.sqlite")
        self.assertEqual(MODULE._manifest_asset_name("germany"), "germany_manifest.json")
        self.assertEqual(MODULE._db_asset_name("germany/bayern"), "germany-bayern_speeds.sqlite")
        self.assertEqual(MODULE._manifest_asset_name("germany/bayern"), "germany-bayern_manifest.json")


if __name__ == "__main__":
    unittest.main()
