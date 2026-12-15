import hashlib
import importlib.util
import json
import sqlite3
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
PACKER = REPO_ROOT / "scripts/map/pack_runtime_artifacts_pyosmium.py"
BUILD_V3 = REPO_ROOT / "scripts/map/build_spatialite_v3.py"
BUILD_V4 = REPO_ROOT / "scripts/map/build_spatialite_v4.py"
QUERY_V3 = REPO_ROOT / "scripts/map/query_speed_limit_v3.py"
QUERY_V4 = REPO_ROOT / "scripts/map/query_speed_limit_v4.py"

ALLOWED_CAR_HIGHWAYS = {
    "motorway",
    "trunk",
    "primary",
    "secondary",
    "tertiary",
    "unclassified",
    "residential",
    "service",
    "living_street",
    "motorway_link",
    "trunk_link",
    "primary_link",
    "secondary_link",
    "tertiary_link",
    "road",
}


def run_cmd(args, *, check=True):
    return subprocess.run(args, check=check, text=True, capture_output=True)


class SpatialiteV3V4PipelineTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmpdir_ctx = tempfile.TemporaryDirectory()
        cls.tmpdir = Path(cls.tmpdir_ctx.name)

        cls.input_osm = cls.tmpdir / "fixture.osm"
        cls.dist_v1 = cls.tmpdir / "dist_v1"
        cls.db_v3 = cls.tmpdir / "speeds_v3.sqlite"
        cls.db_v3_waylinks = cls.tmpdir / "speeds_v3_waylinks.sqlite"
        cls.db_v4 = cls.tmpdir / "speeds_v4.sqlite"
        cls.dist_v1.mkdir(parents=True, exist_ok=True)
        cls.input_osm.write_text(cls._fixture_osm(), encoding="utf-8")

        run_cmd(
            [
                sys.executable,
                str(PACKER),
                str(cls.input_osm),
                str(cls.dist_v1 / "ways.idx"),
                str(cls.dist_v1 / "ways.meta"),
                str(cls.dist_v1 / "areas.idx"),
                str(cls.dist_v1 / "ways.lookup"),
                str(cls.dist_v1 / "ways.geom"),
                str(cls.dist_v1 / "ways.geom.lookup"),
            ]
        )

        run_cmd(
            [
                sys.executable,
                str(BUILD_V3),
                "--v1-dist",
                str(cls.dist_v1),
                "--out-db",
                str(cls.db_v3),
            ]
        )
        run_cmd(
            [
                sys.executable,
                str(BUILD_V3),
                "--v1-dist",
                str(cls.dist_v1),
                "--out-db",
                str(cls.db_v3_waylinks),
                "--build-way-links",
            ]
        )
        run_cmd(
            [
                sys.executable,
                str(BUILD_V4),
                "--v1-dist",
                str(cls.dist_v1),
                "--out-db",
                str(cls.db_v4),
                "--tile-size-m",
                "1024",
            ]
        )

    @classmethod
    def tearDownClass(cls):
        cls.tmpdir_ctx.cleanup()

    @staticmethod
    def _fixture_osm() -> str:
        return textwrap.dedent(
            """\
            <?xml version='1.0' encoding='UTF-8'?>
            <osm version='0.6' generator='youspeed-tests-v3v4'>
              <node id='1' lat='49.0020' lon='8.0020'/>
              <node id='2' lat='49.0020' lon='8.0040'/>
              <node id='3' lat='49.0300' lon='8.0300'/>
              <node id='4' lat='49.0300' lon='8.0320'/>
              <node id='5' lat='49.0500' lon='8.0500'/>
              <node id='6' lat='49.0500' lon='8.0520'/>
              <node id='7' lat='49.0310' lon='8.0310'/>
              <node id='8' lat='49.0320' lon='8.0320'/>
              <node id='9' lat='49.0310' lon='8.0330'/>
              <node id='10' lat='49.0320' lon='8.0340'/>
              <node id='301' lat='49.0340' lon='8.0340'/>
              <node id='302' lat='49.0340' lon='8.0350'/>
              <node id='303' lat='49.0350' lon='8.0350'/>
              <node id='304' lat='49.0350' lon='8.0340'/>
              <node id='401' lat='49.0000' lon='8.0000'/>
              <node id='402' lat='49.0000' lon='8.0100'/>
              <node id='403' lat='49.0100' lon='8.0100'/>
              <node id='404' lat='49.0100' lon='8.0000'/>
              <node id='501' lat='49.0010' lon='8.0010'/>
              <node id='502' lat='49.0010' lon='8.0060'/>
              <node id='503' lat='49.0060' lon='8.0060'/>
              <node id='504' lat='49.0060' lon='8.0010'/>
              <node id='601' lat='49.0400' lon='8.0000'/>
              <node id='602' lat='49.0400' lon='8.0060'/>
              <node id='701' lat='49.0025' lon='8.0025'>
                <tag k='traffic_sign' v='DE:310'/>
              </node>
              <node id='702' lat='49.0495' lon='8.0515'>
                <tag k='traffic_sign' v='DE:311'/>
              </node>
              <node id='801' lat='49.0700' lon='8.0700'/>
              <node id='802' lat='49.0700' lon='8.0720'/>
              <node id='803' lat='49.0700' lon='8.0740'/>

              <way id='100'>
                <nd ref='1'/>
                <nd ref='2'/>
                <tag k='highway' v='service'/>
              </way>
              <way id='101'>
                <nd ref='3'/>
                <nd ref='4'/>
                <tag k='highway' v='residential'/>
                <tag k='maxspeed' v='30'/>
                <tag k='ref' v='L 1'/>
              </way>
              <way id='102'>
                <nd ref='4'/>
                <nd ref='5'/>
                <nd ref='6'/>
                <tag k='highway' v='service'/>
                <tag k='ref' v='L 1'/>
              </way>
              <way id='103'>
                <nd ref='4'/>
                <nd ref='9'/>
                <nd ref='10'/>
                <tag k='highway' v='secondary'/>
              </way>
              <way id='109'>
                <nd ref='601'/>
                <nd ref='602'/>
                <tag k='highway' v='secondary'/>
                <tag k='tunnel' v='yes'/>
                <tag k='location' v='underground'/>
              </way>
              <way id='110'>
                <nd ref='801'/>
                <nd ref='802'/>
                <tag k='highway' v='secondary'/>
                <tag k='maxspeed' v='70'/>
              </way>
              <way id='111'>
                <nd ref='802'/>
                <nd ref='803'/>
                <tag k='highway' v='secondary'/>
                <tag k='maxspeed' v='50'/>
              </way>
              <way id='200'>
                <nd ref='7'/>
                <nd ref='8'/>
                <tag k='highway' v='footway'/>
                <tag k='maxspeed' v='5'/>
              </way>
              <way id='300'>
                <nd ref='301'/>
                <nd ref='302'/>
                <nd ref='303'/>
                <nd ref='304'/>
                <nd ref='301'/>
                <tag k='building' v='yes'/>
              </way>
              <way id='400'>
                <nd ref='401'/>
                <nd ref='402'/>
                <nd ref='403'/>
                <nd ref='404'/>
                <nd ref='401'/>
                <tag k='boundary' v='administrative'/>
                <tag k='admin_level' v='8'/>
                <tag k='name' v='Teststadt Boundary'/>
              </way>
              <way id='410'>
                <nd ref='501'/>
                <nd ref='502'/>
                <nd ref='503'/>
                <nd ref='504'/>
                <nd ref='501'/>
                <tag k='residential' v='yes'/>
                <tag k='name' v='Teststadt Residential Zone'/>
              </way>
              <relation id='900'>
                <member type='way' ref='110' role=''/>
                <member type='way' ref='111' role=''/>
                <tag k='type' v='route'/>
                <tag k='route' v='road'/>
                <tag k='ref' v='L 9'/>
              </relation>
            </osm>
            """
        )

    def run_query_v3(self, lat, lon, heading=90.0, distance_mode=None):
        args = [
            sys.executable,
            str(QUERY_V3),
            "--db",
            str(self.db_v3),
            "--lat",
            str(lat),
            "--lon",
            str(lon),
            "--heading",
            str(heading),
        ]
        if distance_mode:
            args.extend(["--distance-mode", distance_mode])
        result = run_cmd(args)
        return result, json.loads(result.stdout)

    def run_query_v4(self, lat, lon, heading=90.0, distance_mode=None):
        args = [
            sys.executable,
            str(QUERY_V4),
            "--db",
            str(self.db_v4),
            "--lat",
            str(lat),
            "--lon",
            str(lon),
            "--heading",
            str(heading),
            "--tile-radius",
            "1",
        ]
        if distance_mode:
            args.extend(["--distance-mode", distance_mode])
        result = run_cmd(args)
        return result, json.loads(result.stdout)

    @unittest.skipUnless(importlib.util.find_spec("shapely"), "complete settlement build requires Shapely >= 2")
    def test_complete_v3_build_passes_current_testing_readiness(self):
        complete_db = self.tmpdir / "complete_v3.sqlite"
        report_path = self.tmpdir / "complete_v3.readiness.json"
        run_cmd([
            sys.executable, str(BUILD_V3), "--v1-dist", str(self.dist_v1),
            "--out-db", str(complete_db), "--input-pbf", str(self.input_osm),
            "--country-code", "DE", "--build-settlement-context", "--build-way-links",
            "--way-links-schema", "detailed", "--corridor-mode", "paired",
        ])
        run_cmd([
            sys.executable, str(REPO_ROOT / "scripts/map/validate_v3_testing_bundle.py"),
            "--db", str(complete_db), "--require-settlement", "--out-json", str(report_path),
        ])
        report = json.loads(report_path.read_text())
        self.assertTrue(report["ready"], report["errors"])
        self.assertEqual(report["metadata"]["road_geometry_policy"], "source_vertices_v1")
        self.assertEqual(report["metadata"]["way_links_mode"], "shared_endpoint_detailed")
        self.assertEqual(report["metadata"]["motorway_exit_approach_version"], "1")

    def test_runtime_requires_inventory_before_replacing_an_existing_database(self):
        existing = self.tmpdir / "runtime_missing_inventory.sqlite"
        existing.write_bytes(b"preserve-existing-output")
        result = run_cmd([
            sys.executable, str(BUILD_V3), "--v1-dist", str(self.dist_v1),
            "--out-db", str(existing), "--build-traffic-sign-runtime",
        ], check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("requires --traffic-sign-geojson", result.stderr)
        self.assertEqual(existing.read_bytes(), b"preserve-existing-output")

    @unittest.skipUnless(importlib.util.find_spec("shapely"), "complete settlement build requires Shapely >= 2")
    def test_bw_osm_town_runtime_preserves_directed_boundaries_lookahead_and_reviews(self):
        root = self.tmpdir / "bw"
        dist = root / "baden-wuerttemberg"
        dist.mkdir(parents=True)
        osm = root / "roads.osm"
        osm.write_text(self._fixture_osm().replace(
            "<node id='801' lat='49.0700' lon='8.0700'/>",
            "<node id='801' lat='49.0700' lon='8.0700'><tag k='traffic_sign:forward' v='DE:310'/></node>"))
        fields = ["ways.idx", "ways.meta", "areas.idx", "ways.lookup", "ways.geom", "ways.geom.lookup"]
        run_cmd([sys.executable, str(PACKER), str(osm), *(str(dist / field) for field in fields)])
        poly = root / "coverage.poly"
        poly.write_text("test\n1\n 8 49\n 9 49\n 9 50\n 8 50\n 8 49\nEND\nEND\n")
        approvals = root / "approvals.json"
        approvals.write_text(json.dumps({"schema_version": 1, "region": dist.name, "rows": [{
            "group_id": "review", "revision": "a" * 64, "sign_code": "DE:206",
            "longitude": 8.07, "latitude": 49.07, "front_azimuth_deg": 270,
        }]}))
        db_path = root / "bw.sqlite"
        command = [
            sys.executable, str(BUILD_V3), "--v1-dist", str(dist), "--out-db", str(db_path),
            "--country-code", "DE", "--input-pbf", str(osm), "--build-settlement-context",
            "--build-way-links", "--way-links-schema", "detailed", "--corridor-mode", "paired",
            "--build-upcoming-path", "--build-osm-town-runtime",
            "--approved-sign-groups", str(approvals), "--approved-sign-coverage", str(poly),
        ]
        conflict = run_cmd(command + ["--traffic-sign-geojson", "stale.geojson"], check=False)
        self.assertNotEqual(conflict.returncode, 0)
        self.assertIn("cannot be combined", conflict.stderr)
        run_cmd(command)
        run_cmd([sys.executable, str(REPO_ROOT / "scripts/map/validate_traffic_sign_runtime.py"),
                 "--db", str(db_path), "--out-json", str(root / "signs.json"), "--require"])
        with sqlite3.connect(db_path) as db:
            caps = dict(db.execute("SELECT key,value FROM traffic_sign_capability"))
            self.assertEqual(caps["osm_town_fallback"], "materialized")
            self.assertNotIn("mobidata", caps["report_json"].lower())
            self.assertNotIn("openlr", caps["report_json"].lower())
            self.assertEqual(json.loads(caps["report_json"])["source_snapshots"],
                             {"osm-settlement": hashlib.sha256(osm.read_bytes()).hexdigest()})
            self.assertEqual(db.execute("SELECT source_id FROM traffic_sign_source ORDER BY 1").fetchall(),
                             [("osm-settlement",), ("streetshots-approved",)])
            self.assertEqual(db.execute("SELECT source_id FROM traffic_sign_inventory").fetchall(),
                             [("streetshots-approved",)])
            self.assertEqual(db.execute("""
                SELECT s.source_id,s.sign_code,a.status,r.way_id,r.inside_city,r.speed_kmh
                FROM traffic_sign_runtime s JOIN traffic_sign_association a USING(sign_id)
                LEFT JOIN traffic_sign_way_rule r USING(sign_id) ORDER BY s.source_id
            """).fetchall(), [("osm-settlement", "DE:310", "accepted", 110, 1, None),
                              ("streetshots-approved", "DE:206", "inventory_only", None, None, None)])
            self.assertEqual(db.execute("SELECT value FROM upcoming_path_capability WHERE key='completeness'").fetchone(),
                             ("complete",))

    def test_lookahead_bundle_can_be_built_without_a_sign_feed(self):
        db_path = self.tmpdir / "lookahead.sqlite"
        report = self.tmpdir / "lookahead.json"
        snapshot = hashlib.sha256(self.input_osm.read_bytes()).hexdigest()
        run_cmd([
            sys.executable, str(BUILD_V3), "--v1-dist", str(self.dist_v1),
            "--out-db", str(db_path), "--input-pbf", str(self.input_osm), "--build-upcoming-path",
            "--disk-backed-build",
        ])
        run_cmd([
            sys.executable, str(REPO_ROOT / "scripts/map/validate_upcoming_path.py"),
            "--db", str(db_path), "--report", str(report), "--require",
        ])
        with sqlite3.connect(db_path) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM traffic_sign_runtime").fetchone(), (0,))
            self.assertEqual(db.execute("SELECT count(*) FROM traffic_sign_way_rule").fetchone(), (0,))
            self.assertEqual(db.execute("SELECT value FROM upcoming_path_capability WHERE key='road_snapshot_sha256'").fetchone(), (snapshot,))
            boundary = db.execute("""
                SELECT next.way_id, speed.raw_value, speed.source_snapshot
                FROM upcoming_path_segment current
                JOIN upcoming_path_successor successor ON successor.from_segment_id=current.segment_id
                JOIN upcoming_path_segment next ON next.segment_id=successor.to_segment_id
                JOIN way_continuity_membership a ON a.way_id=current.way_id
                JOIN way_continuity_membership b ON b.way_id=next.way_id AND b.continuity_group_id=a.continuity_group_id
                JOIN road_speed_source_tag speed ON speed.way_id=next.way_id AND speed.key='maxspeed'
                WHERE current.way_id=110 AND current.direction=1 AND successor.status='certified'
                  AND a.continuity_kind='route_relation_connected'
            """).fetchall()
            self.assertEqual(boundary, [(111, "50", snapshot)])

    @unittest.skipUnless(importlib.util.find_spec("openlr"), "optional traffic-sign build requires openlr")
    def test_optional_inventory_runtime_is_built_after_the_road_tables(self):
        runtime_db = self.tmpdir / "runtime_overlay.sqlite"
        inventory = self.tmpdir / "inventory.geojson"
        inventory.write_text(json.dumps({"type": "FeatureCollection", "numberReturned": 1, "features": [{
            "type": "Feature", "geometry": {"type": "Point", "coordinates": [8.031, 49.03]},
            "properties": {"GruppenID": "00000000-0000-0000-0000-000000000001",
                           "StandortID": "00000000-0000-0000-0000-000000000002",
                           "Verkehrszeichennummer": "DE:274-30"},
        }]}))
        run_cmd([
            sys.executable, str(BUILD_V3), "--v1-dist", str(self.dist_v1),
            "--out-db", str(runtime_db), "--traffic-sign-geojson", str(inventory),
            "--build-traffic-sign-runtime", "--input-pbf", str(self.input_osm), "--build-upcoming-path",
        ])
        with sqlite3.connect(runtime_db) as db:
            self.assertEqual(db.execute("SELECT value FROM traffic_sign_capability WHERE key='version'").fetchone()[0], "1")
            self.assertEqual(db.execute("SELECT count(*) FROM traffic_sign_runtime").fetchone()[0], 1)
            # A raw point with no decoded directed OpenLR link is never promoted
            # to a speed action merely because a source speed number exists.
            self.assertEqual(db.execute("SELECT count(*) FROM traffic_sign_way_rule").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT status FROM traffic_sign_association").fetchone()[0], "missing_openlr")
            self.assertEqual(db.execute("SELECT value FROM upcoming_path_capability WHERE key='completeness'").fetchone(), ("complete",))

    def test_build_outputs_databases(self):
        self.assertTrue(self.db_v3.exists())
        self.assertTrue(self.db_v3_waylinks.exists())
        self.assertTrue(self.db_v4.exists())
        self.assertGreater(self.db_v3.stat().st_size, 0)
        self.assertGreater(self.db_v3_waylinks.stat().st_size, 0)
        self.assertGreater(self.db_v4.stat().st_size, 0)

    def test_v3_way_links_table_is_optional(self):
        with sqlite3.connect(self.db_v3) as conn:
            self.assertEqual(
                conn.execute(
                    "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='way_links'"
                ).fetchone()[0],
                0,
            )
            self.assertEqual(
                conn.execute(
                    "SELECT value FROM metadata WHERE key='way_links_mode'"
                ).fetchone()[0],
                "none",
            )
            self.assertEqual(
                conn.execute(
                    "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='corridor_progress'"
                ).fetchone()[0],
                0,
            )

        with sqlite3.connect(self.db_v3_waylinks) as conn:
            self.assertEqual(
                conn.execute(
                    "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='way_links'"
                ).fetchone()[0],
                1,
            )
            self.assertEqual(
                conn.execute(
                    "SELECT value FROM metadata WHERE key='way_links_mode'"
                ).fetchone()[0],
                "shared_endpoint_detailed",
            )
            self.assertEqual(
                conn.execute(
                    "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='corridor_progress'"
                ).fetchone()[0],
                0,
            )
            self.assertEqual(
                conn.execute(
                    "SELECT value FROM metadata WHERE key='corridor_progress_mode'"
                ).fetchone()[0],
                "none",
            )
            links = conn.execute(
                """
                SELECT linked_way_id, shared_ref
                FROM way_links
                WHERE way_id = 101
                ORDER BY linked_way_id
                """
            ).fetchall()

        self.assertEqual(
            links,
            [
                (102, 1),
                (103, 0),
            ],
        )

    def test_non_car_ways_not_present_in_v3_v4(self):
        with sqlite3.connect(self.db_v3) as conn:
            rows = conn.execute("SELECT DISTINCT highway FROM ways").fetchall()
            values = {r[0] for r in rows if r[0] is not None}
        self.assertTrue(values.issubset(ALLOWED_CAR_HIGHWAYS))
        self.assertNotIn("footway", values)

        with sqlite3.connect(self.db_v4) as conn:
            rows = conn.execute("SELECT DISTINCT highway FROM ways").fetchall()
            values = {r[0] for r in rows if r[0] is not None}
        self.assertTrue(values.issubset(ALLOWED_CAR_HIGHWAYS))
        self.assertNotIn("footway", values)

    def test_query_v3_explicit_speed(self):
        _, payload = self.run_query_v3(49.0300, 8.0310)
        summary = payload["summary"]
        self.assertEqual(summary["effective_speed_source"], "map_explicit")
        self.assertEqual(summary["effective_speed_kmh"], 30)
        self.assertGreaterEqual(summary["matched_way_rows"], 1)
        self.assertIn("query_time_ms=", _.stderr)

    def test_query_v4_explicit_speed(self):
        _, payload = self.run_query_v4(49.0300, 8.0310)
        summary = payload["summary"]
        self.assertEqual(summary["effective_speed_source"], "map_explicit")
        self.assertEqual(summary["effective_speed_kmh"], 30)
        self.assertGreaterEqual(summary["matched_way_rows"], 1)
        self.assertIn("/", payload["input"]["query_tile"])

    def test_query_defaults_inside_and_outside_city(self):
        _, inside_v3 = self.run_query_v3(49.0020, 8.0030)
        _, outside_v3 = self.run_query_v3(49.0500, 8.0510)
        self.assertTrue(inside_v3["summary"]["inside_built_up_guess"])
        self.assertEqual(inside_v3["summary"]["effective_speed_kmh"], 50)
        self.assertFalse(outside_v3["summary"]["inside_built_up_guess"])
        self.assertEqual(outside_v3["summary"]["effective_speed_kmh"], 100)

        _, inside_v4 = self.run_query_v4(49.0020, 8.0030)
        _, outside_v4 = self.run_query_v4(49.0500, 8.0510)
        self.assertTrue(inside_v4["summary"]["inside_built_up_guess"])
        self.assertEqual(inside_v4["summary"]["effective_speed_kmh"], 50)
        self.assertFalse(outside_v4["summary"]["inside_built_up_guess"])
        self.assertEqual(outside_v4["summary"]["effective_speed_kmh"], 100)

    def test_query_modes_polyline_active(self):
        _, payload_v3 = self.run_query_v3(49.0300, 8.0310, distance_mode="polyline")
        _, payload_v4 = self.run_query_v4(49.0300, 8.0310, distance_mode="polyline")
        self.assertEqual(payload_v3["summary"]["distance_mode_effective"], "polyline")
        self.assertEqual(payload_v4["summary"]["distance_mode_effective"], "polyline")

    def test_query_v3_negative_missing_db(self):
        missing_db = self.tmpdir / "missing.sqlite"
        result = run_cmd(
            [
                sys.executable,
                str(QUERY_V3),
                "--db",
                str(missing_db),
                "--lat",
                "49.0",
                "--lon",
                "8.0",
            ],
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Missing artifact", result.stderr)

    def test_query_v4_negative_invalid_coordinates(self):
        result = run_cmd(
            [
                sys.executable,
                str(QUERY_V4),
                "--db",
                str(self.db_v4),
                "--lat",
                "200.0",
                "--lon",
                "8.0",
            ],
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Invalid coordinate range", result.stderr)

    def test_query_v3_v4_consistent_effective_limits(self):
        probe_points = [
            (49.0300, 8.0310),  # explicit 30
            (49.0020, 8.0030),  # inside city default
            (49.0500, 8.0510),  # outside city default
        ]
        for lat, lon in probe_points:
            _, p3 = self.run_query_v3(lat, lon)
            _, p4 = self.run_query_v4(lat, lon)
            self.assertEqual(p3["summary"]["effective_speed_kmh"], p4["summary"]["effective_speed_kmh"])
            self.assertEqual(p3["summary"]["effective_speed_source"], p4["summary"]["effective_speed_source"])

    def test_tunnel_tag_persists_in_v3_and_v4(self):
        with sqlite3.connect(self.db_v3) as conn:
            tunnel = conn.execute("SELECT tunnel FROM ways WHERE way_id=109").fetchone()
            self.assertIsNotNone(tunnel)
            self.assertEqual((tunnel[0] or "").lower(), "yes")

        with sqlite3.connect(self.db_v4) as conn:
            tunnel = conn.execute("SELECT tunnel FROM ways WHERE way_id=109").fetchone()
            self.assertIsNotNone(tunnel)
            self.assertEqual((tunnel[0] or "").lower(), "yes")

    def test_v3_and_v4_build_isolated_way_network_tables(self):
        for db_path in (self.db_v3, self.db_v4):
            with self.subTest(db=db_path.name), sqlite3.connect(db_path) as conn:
                for table_name in (
                    "surface_way_network",
                    "surface_way_network_rtree",
                    "tunnel_way_network",
                    "tunnel_way_network_rtree",
                    "motorway_way_network",
                    "motorway_way_network_rtree",
                ):
                    self.assertEqual(
                        conn.execute(
                            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?",
                            (table_name,),
                        ).fetchone()[0],
                        1,
                    )

                self.assertEqual(
                    conn.execute("SELECT value FROM metadata WHERE key='way_network_mode'").fetchone()[0],
                    "surface_tunnel_motorway_split_v1",
                )

                total_way_count = conn.execute("SELECT COUNT(*) FROM ways").fetchone()[0]
                network_way_count = sum(
                    conn.execute(f"SELECT COUNT(*) FROM {kind}_way_network").fetchone()[0]
                    for kind in ("surface", "tunnel", "motorway")
                )
                self.assertEqual(network_way_count, total_way_count)
                self.assertEqual(
                    conn.execute("SELECT COUNT(*) FROM tunnel_way_network WHERE way_id=109").fetchone()[0],
                    1,
                )
                self.assertEqual(
                    conn.execute("SELECT COUNT(*) FROM surface_way_network WHERE way_id=109").fetchone()[0],
                    0,
                )
                self.assertEqual(
                    conn.execute("SELECT COUNT(*) FROM motorway_way_network").fetchone()[0],
                    0,
                )

    def test_residential_polygons_exist_in_v3_and_v4(self):
        with sqlite3.connect(self.db_v3) as conn:
            area_columns = {row[1] for row in conn.execute("PRAGMA table_info(areas)").fetchall()}
            self.assertIn("residential", area_columns)
            residential_rows = conn.execute(
                "SELECT COUNT(*) FROM areas WHERE residential IS NOT NULL AND trim(residential) <> ''"
            ).fetchone()[0]
            self.assertGreaterEqual(residential_rows, 1)

        with sqlite3.connect(self.db_v4) as conn:
            area_columns = {row[1] for row in conn.execute("PRAGMA table_info(areas)").fetchall()}
            self.assertIn("residential", area_columns)
            residential_rows = conn.execute(
                "SELECT COUNT(*) FROM areas WHERE residential IS NOT NULL AND trim(residential) <> ''"
            ).fetchone()[0]
            self.assertGreaterEqual(residential_rows, 1)


if __name__ == "__main__":
    unittest.main()
