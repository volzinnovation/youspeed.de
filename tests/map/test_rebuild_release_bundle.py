"""Check downloadable bundle bytes and publication gates without network access."""

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from urllib.parse import quote


SCRIPT_DIR = Path(__file__).resolve().parents[2] / "scripts/map"
with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
    spec = importlib.util.spec_from_file_location("rebuild_release_bundle", SCRIPT_DIR / "rebuild_release_bundle.py")
    rebuild = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(rebuild)


class VerifyPackageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.manifest = {
            "db": self.artifact("versioned_speeds.sqlite.gz", b"downloaded gzip bytes", logical="logical_speeds.sqlite"),
            "coverage": {"poly": self.artifact("versioned.poly", b"coverage")},
            "delta_index": self.artifact("versioned_delta_index.json", b'{"entries":[]}'),
            "penalty_rules": self.artifact("versioned_CHE-rules.json", b'{"country_code":"CHE"}'),
        }
        self.manifest["db"].update(compression="gzip", uncompressed_bytes=123456, uncompressed_sha256="0" * 64)

    def artifact(self, name, content, logical=None):
        (self.directory / name).write_bytes(content)
        return {
            "file": logical or name,
            "url": "https://github.com/owner/repo/releases/download/rolling/" + quote(name),
            "bytes": len(content), "sha256": hashlib.sha256(content).hexdigest(),
        }

    def test_compressed_database_uses_download_url_name_and_compressed_digest(self):
        self.assertFalse((self.directory / "logical_speeds.sqlite").exists())
        rebuild.verify_package(self.directory, self.manifest)

    def test_split_parts_are_checked_without_materialized_or_unsplit_database(self):
        self.manifest["db_parts"] = [
            self.artifact("versioned_speeds.sqlite.gz.part000", b"downloaded "),
            self.artifact("versioned_speeds.sqlite.gz.part001", b"gzip bytes"),
        ]
        self.manifest["db"]["url"] = None
        (self.directory / "versioned_speeds.sqlite.gz").unlink()
        rebuild.verify_package(self.directory, self.manifest)
        (self.directory / "versioned_speeds.sqlite.gz.part001").unlink()
        with self.assertRaisesRegex(ValueError, "Missing or wrong-sized release asset.*part001"):
            rebuild.verify_package(self.directory, self.manifest)

    def test_missing_rule_prevents_publication_verification(self):
        (self.directory / "versioned_CHE-rules.json").unlink()
        with self.assertRaisesRegex(ValueError, "Missing or wrong-sized release asset.*CHE-rules"):
            rebuild.verify_package(self.directory, self.manifest)

    def test_wrong_size_fails_for_every_required_artifact(self):
        for label, artifact in [
            ("database", self.manifest["db"]),
            ("coverage", self.manifest["coverage"]["poly"]),
            ("delta_index", self.manifest["delta_index"]),
            ("rules", self.manifest["penalty_rules"]),
        ]:
            with self.subTest(artifact=label):
                original = artifact["bytes"]
                artifact["bytes"] += 1
                with self.assertRaisesRegex(ValueError, "Missing or wrong-sized release asset"):
                    rebuild.verify_package(self.directory, self.manifest)
                artifact["bytes"] = original

    def test_matching_size_with_wrong_hash_fails(self):
        (self.directory / "versioned_speeds.sqlite.gz").write_bytes(b"changed___ gzip bytes")
        self.assertEqual((self.directory / "versioned_speeds.sqlite.gz").stat().st_size, self.manifest["db"]["bytes"])
        with self.assertRaisesRegex(ValueError, "Release asset hash mismatch.*speeds"):
            rebuild.verify_package(self.directory, self.manifest)

    def test_split_part_matching_size_with_wrong_hash_fails(self):
        self.manifest["db_parts"] = [self.artifact("part000", b"good")]
        (self.directory / "part000").write_bytes(b"evil")
        with self.assertRaisesRegex(ValueError, "Release asset hash mismatch.*part000"):
            rebuild.verify_package(self.directory, self.manifest)

    def test_optional_rules_can_be_absent_from_manifest(self):
        self.manifest.pop("penalty_rules")
        rebuild.verify_package(self.directory, self.manifest)

    def test_url_encoded_asset_basename_is_supported(self):
        self.manifest["penalty_rules"] = self.artifact("rules with spaces.json", b"{}")
        rebuild.verify_package(self.directory, self.manifest)

    def test_url_encoded_path_traversal_is_rejected(self):
        self.manifest["penalty_rules"]["url"] = "https://example.org/%2e%2e%2Fsecret.json"
        with self.assertRaisesRegex(ValueError, "Invalid asset name"):
            rebuild.verify_package(self.directory, self.manifest)


class ReleaseGateTests(unittest.TestCase):
    def test_prefetched_extract_assembles_exact_bytes_from_pinned_assets(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            plan = {'region_slug': 'fixture', 'pbf_url': 'https://example.org/extract.osm.pbf',
                    'poly_url': 'https://example.org/extract.poly', 'input_pbf_path': root / 'raw/extract.osm.pbf',
                    'input_poly_path': root / 'raw/extract.poly'}
            payloads = {'extract.osm.pbf.part000': b'first', 'extract.osm.pbf.part001': b'second',
                        'extract.poly': b'outline'}
            parts = [name for name in payloads if name.endswith(('000', '001'))]
            joined = b''.join(payloads[name] for name in parts)
            source = {'target': 'fixture', 'pbf': {'url': plan['pbf_url'], 'parts': parts,
                                                  'sha256': hashlib.sha256(joined).hexdigest()},
                      'poly': {'url': plan['poly_url'], 'file': 'extract.poly',
                               'sha256': hashlib.sha256(payloads['extract.poly']).hexdigest()}}
            assets = {name: {'name': name} for name in payloads}

            def stage_asset(_repo, asset, destination):
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes(payloads[asset['name']])
                return destination

            with patch.object(rebuild, 'download_asset', side_effect=stage_asset):
                pinned = rebuild.materialize_pinned_source('owner/maps', plan, source, assets, root / 'work')
            self.assertEqual(pinned, [assets[name] for name in parts])
            self.assertEqual(plan['input_pbf_path'].read_bytes(), joined)
            self.assertEqual(plan['input_poly_path'].read_bytes(), payloads['extract.poly'])

    def test_failed_structural_validation_never_invokes_release_publisher(self):
        for region, iso2, country in [("switzerland", "CH", "CHE"), ("baden-wuerttemberg", "DE", "DEU")]:
            with self.subTest(region=region):
                self.check_failed_validation(region, iso2, country)

    def check_failed_validation(self, region, iso2, country):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fake_script = root / "scripts/map/rebuild_release_bundle.py"
            commit = "a" * 40
            version = "2026-09-28-test"
            plan = {
                "region_slug": region, "iso2": iso2, "country_code": country,
                "input_pbf_path": f"mapdata/raw/{region}.osm.pbf", "pbf_url": "https://example.org/source.pbf",
                "input_poly_path": f"mapdata/raw/{region}.poly", "poly_url": "https://example.org/source.poly",
                "bundle_manifest_asset": f"{region}_manifest.json", "bundle_release_tag_default": f"{region}-latest",
                "bundle_release_title_default": region, "penalty_rules_source_path": "",
            }
            commands = []

            def fake_run(*args):
                args = list(map(str, args))
                commands.append(args)
                if args[0] == "curl":
                    Path(args[args.index("--output") + 1]).write_bytes(b"fake source bytes")
                elif "scripts/map/publish_v3_bundle.py" in args:
                    package = root / "mapdata/bundles/v3" / region / version
                    (package / plan["bundle_manifest_asset"]).write_text(json.dumps({"format": "youspeed.v3.bundle.manifest"}))

            class Reader:
                def __init__(self, _path):
                    pass

                def __enter__(self):
                    return self

                def __exit__(self, *args):
                    return False

                def header(self):
                    return {"osmosis_replication_timestamp": "2026-09-28T00:00:00Z"}

            original_directory = Path.cwd()
            try:
                with patch.object(rebuild, "__file__", str(fake_script)), \
                     patch.object(rebuild.subprocess, "check_output", return_value=commit), \
                     patch.object(rebuild, "resolve_country_release_plan", return_value=plan), \
                     patch.object(rebuild, "run", side_effect=fake_run), \
                     patch.object(rebuild, "validate_bundle", return_value={"ready": False, "errors": ["missing way links"]}), \
                     patch.dict(sys.modules, {"osmium": SimpleNamespace(io=SimpleNamespace(Reader=Reader))}):
                    with self.assertRaisesRegex(ValueError, "Bundle failed structural validation"):
                        rebuild.main(["--target", region, "--bundle-version", version,
                                      "--source-commit", commit, "--repo", "owner/repo"])
            finally:
                os.chdir(original_directory)
            self.assertTrue(any("scripts/map/publish_v3_bundle.py" in command for command in commands))
            self.assertFalse(any("scripts/map/publish_v3_release_assets.sh" in command for command in commands))
            build = next(cmd for cmd in commands if "scripts/map/build_spatialite_v3.py" in cmd)
            self.assertIn("--build-settlement-context", build)
            self.assertIn("--build-upcoming-path", build)
            self.assertNotIn("--traffic-sign-geojson", build)
            self.assertNotIn("--build-traffic-sign-runtime", build)
            self.assertEqual("--build-osm-town-runtime" in build, region == "baden-wuerttemberg")
            self.assertEqual(build[build.index("--corridor-mode") + 1], "paired" if iso2 == "DE" else "none")
            report = root / "mapdata/reports/full-refresh" / region / "validation.json"
            self.assertFalse(json.loads(report.read_text())["ready"])


if __name__ == "__main__":
    unittest.main()
