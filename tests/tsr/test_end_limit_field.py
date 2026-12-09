import copy
from pathlib import Path
import tempfile
import unittest

from PIL import Image

from scripts.tsr import evaluate_end_limit_field as field
from scripts.tsr import predict_panoramax_reclassification as pilot


class PairedFieldTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        image = self.root / "face.png"
        Image.new("RGB", (4, 3), "orange").save(image)
        ids = {"source_id": "test-provider", "annotation_id": "annotation", "picture_id": "picture"}
        native = [7, 4, 11, 7]
        geometry = {
            "registered_dimensions": [16, 8],
            "original_box": native,
            "transform": "registered-raster-identity",
        }
        poly = {"type": "Polygon", "coordinates": [[[7, 4], [11, 4], [11, 7], [7, 7], [7, 4]]]}
        self.source = dict(ids, geometry=geometry, feature={"id": "annotation", "shape": poly})
        self.binding = dict(
            ids,
            id="01",
            status="verified",
            source_collection="route",
            variant="hd",
            exif_orientation=1,
            scale_xy=[1, 1],
            annotation_shape_verified=True,
            registered_dimensions=[16, 8],
            current_registered_dimensions=[16, 8],
            asset_dimensions=[16, 8],
            original_box=native,
            asset_sha256="b" * 64,
            face={
                "dimensions": [4, 3],
                "file": "face.png",
                "pixel_box": native,
                "sha256": pilot.sha(image.read_bytes()),
            },
        )
        self.lead = dict(
            ids,
            lead_id="lead",
            provider_label="DE:278",
            source_row_sha256="a" * 64,
            source_evidence={"shape": poly, "registered_geometry": geometry},
            incumbent_exposure="unknown",
            candidate_exposure="unknown",
            physical_group=None,
            evaluation_partition=None,
        )
        self.codes = ["DE:278-50", "DE:282"]
        self.catalogue = {"entries": [{"code": c} for c in ["DE:278", *self.codes]]}

    def predict(
        self, *, code="DE:282", source="DE:278", base=("maxspeed:end", 0.98, 0.95), head=("DE:282", 0.88, 0.8)
    ):
        def model(face, end, *, force_specialist):
            self.assertTrue(force_specialist and end)
            self.assertEqual(face.size, (4, 3))
            return base, head

        lead = dict(self.lead, provider_label=source)
        box = field.registered_face(self.binding, lead, self.source)
        return field.predict_row(
            self.root,
            (self.binding, lead, {"teacher_proposed_code": code}, box),
            model,
            self.catalogue,
            self.codes,
        )

    def test_registered_source_and_polygon_must_match_exactly(self):
        self.assertEqual(field.registered_face(self.binding, self.lead, self.source), [0, 0, 4, 3])
        for bad in (
            dict(self.binding, annotation_id="other"),
            dict(self.binding, scale_xy=[0.5, 0.5]),
            dict(self.binding, exif_orientation=6),
        ):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                field.registered_face(bad, self.lead, self.source)
        source = copy.deepcopy(self.source)
        ring = source["feature"]["shape"]["coordinates"][0]
        ring[1], ring[2] = ring[2], ring[1]
        with self.assertRaisesRegex(ValueError, "polygon"):
            field.registered_face(self.binding, self.lead, source)

    def test_forced_answer_does_not_bypass_the_actual_route_or_confidence_gates(self):
        malformed = self.predict(source="DE:282-50")
        self.assertEqual(malformed["specialist_forced"]["code"], "DE:282")
        self.assertFalse(malformed["staged"]["source_admitted"])
        self.assertIsNone(malformed["staged"]["code"])
        for result in (
            self.predict(base=("city:end", 0.98, 0.95)),
            self.predict(base=("maxspeed:end", 0.50, 0.01)),
        ):
            self.assertFalse(result["staged"]["routed"])
            self.assertIsNone(result["staged"]["code"])
        weak = self.predict(head=("DE:282", 0.82, 0.07))
        self.assertTrue(weak["staged"]["routed"])
        self.assertIsNone(weak["staged"]["code"])
        self.assertEqual(self.predict()["staged"]["code"], "DE:282")
        (self.root / "face.png").write_bytes(b"substituted")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            self.predict()

    def test_training_lineage_audit_is_bound_to_the_source_face(self):
        rows = [self.predict()]
        audit = {
            "id": "01",
            "picture_id": "picture",
            "annotation_id": "annotation",
            "sequence_id": "route",
            "known_matches": {"c6_training": ["picture_id"], "s1_direct_train": ["sequence_id"]},
        }
        field.bind_exposure(rows, [audit])
        self.assertEqual(rows[0]["training_lineage_status"], "exposed")
        with self.assertRaisesRegex(ValueError, "identity"):
            field.bind_exposure(rows, [dict(audit, annotation_id="other")])

    def test_unresolved_teacher_coverage_collapse_and_holdout_denominators(self):
        rows = [
            self.predict(),
            self.predict(code="DE:278-50", head=("DE:278-50", 0.55, 0.09)),
            self.predict(code="", head=("DE:282", 0.90, 0.80)),
        ]
        report = field.summarize(rows, [*self.codes, "DE:278-40"])
        self.assertEqual(report["observations"], 3)
        self.assertEqual(report["unresolved_teacher"], 1)
        self.assertEqual(report["staged_exact_proposals"], 2)
        self.assertEqual(report["staged_printed"]["scorable"], 2)
        self.assertEqual(report["staged_printed"]["matched"], 1)
        self.assertEqual(report["staged_printed"]["abstained"], 1)
        self.assertEqual(report["incumbent_coarse"]["confusion"]["no:end"], {"maxspeed:end": 1})
        self.assertEqual(report["staged_coarse_with_incumbent_fallback"]["matched"], 2)
        self.assertEqual(report["teacher_coverage_per_output"]["DE:278-40"], 0)
        self.assertIsNone(report["strict_independent_holdout"]["accuracy"])
        self.assertEqual(report["strict_independent_holdout"]["qualified_rows"], 0)
