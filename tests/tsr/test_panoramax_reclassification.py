import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from PIL import Image

from scripts.tsr import predict_panoramax_reclassification as pilot


CLASSIFIER = ("maxspeed:end", 0.96, 0.93)
SPECIALIST = ("DE:278-80", 0.92, 0.89)
MODEL = {"checkpoint_sha256": "f" * 64}
CATALOGUE = {
    "entries": [{"code": c} for c in ("DE:108", "DE:110", "DE:278-80", "DE:282")],
    "exact_matches": {pilot.C7: {}},
    "aliases": [{"source": "annotation", "value": "hazard:decline", "codes": ["DE:108"]}],
}


class PredictionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        png = self.root / "crop.png"
        image = Image.new("RGB", (8, 8), "blue")
        image.paste("red", (1, 2, 4, 6))
        image.save(png)
        self.row = {
            "source_id": "test-inventory",
            "picture_id": "p1",
            "annotation_id": "a1",
            "crop_id": "c1",
            "source_fingerprint": "a" * 64,
            "render_key": "b" * 64,
            "crop_sha256": hashlib.sha256(png.read_bytes()).hexdigest(),
            "path": "crop.png",
            "source_label": "maxspeed:end",
            "face_box_xyxy": [1, 2, 4, 6],
        }
        self.input = self.root / "input.json"
        self.output = self.root / "results.json"

    def run_inventory(self, rows, *, checkpoint=MODEL["checkpoint_sha256"]):
        self.input.write_text(
            json.dumps(
                {
                    "schema": "panoramax-reclassification-input-v1",
                    "checkpoint_sha256": checkpoint,
                    "rows": rows,
                },
                indent=2,
            )
        )

        def classifier(image, end_source):
            self.assertTrue(end_source)
            self.assertEqual(image.size, (3, 4))
            self.assertEqual(image.getextrema(), ((255, 255), (0, 0), (0, 0)))
            return CLASSIFIER, SPECIALIST

        return pilot.predict_file(self.input, self.output, MODEL, CATALOGUE, classifier)

    def test_receipt_binds_exact_input_bytes_face_pixels_and_printed_output(self):
        receipt = self.run_inventory([self.row])
        self.assertEqual(receipt["input_sha256"], hashlib.sha256(self.input.read_bytes()).hexdigest())
        self.assertEqual(receipt, json.loads(self.output.read_text()))
        (decision,) = receipt["rows"]
        self.assertEqual((decision["scope"], decision["code"], decision["score"]), ("exact", "DE:278-80", 0.92))
        for key in ("source_fingerprint", "render_key", "crop_sha256", "crop_id"):
            self.assertEqual(self.row[key], decision[key])
        self.assertTrue(receipt["policy"]["staging_only"])
        self.assertFalse(receipt["policy"]["field_qualified"])
        with self.assertRaises(FileExistsError):
            self.run_inventory([self.row])

    def test_drift_duplicate_faces_invalid_pixels_and_scope_publish_nothing(self):
        bad_inputs = [
            [dict(self.row, crop_sha256="0" * 64)],
            [dict(self.row, render_key="unknown")],
            [dict(self.row, path="../crop.png")],
            [dict(self.row, face_box_xyxy=[0, 0, 9, 8])],
            [dict(self.row, face_box_xyxy=[1, 2, 1, 2])],
            [dict(self.row, face_box_xyxy=[True, 1, 2, 3])],
            [dict(self.row, source_label="DE:278-999")],
            [self.row, dict(self.row, crop_id="c2")],
            [self.row, dict(self.row, annotation_id="a2")],
            [],
        ]
        for rows in bad_inputs:
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                self.run_inventory(rows)
            self.assertFalse(self.output.exists())
        with self.assertRaisesRegex(ValueError, "Checkpoint"):
            self.run_inventory([self.row], checkpoint="c" * 64)

    def test_legacy_number_spellings_require_real_printed_class(self):
        codes = {"DE:108-10", "DE:110-10", "DE:278-80", "DE:278"}
        for label in ("DE:108[10]", "DE:110[10]", "DE:278[80]", "DE:278", "DE:278-80", "hazard:decline"):
            self.assertTrue(pilot.supported_source(label, codes))
        for label in ("DE:278[999]", "DE:278[080]", "DE:278[]", "DE:108-99", "DE:282[80]"):
            self.assertFalse(pilot.supported_source(label, codes))
        rows = [
            dict(self.row, crop_id=f"c{i:03d}", annotation_id=f"a{i:03d}", source_label="DE:278[80]")
            for i in range(100)
        ]
        receipt = self.run_inventory(rows)
        self.assertEqual(len(receipt["rows"]), 100)
        self.assertEqual(receipt["input_sha256"], hashlib.sha256(self.input.read_bytes()).hexdigest())

    def test_direction_evidence_never_assumes_printed_grade(self):
        downhill = ("hazard:decline", 0.98, 0.95)
        decision = pilot.classify(dict(self.row, source_label="hazard:incline"), downhill, SPECIALIST, CATALOGUE)
        self.assertEqual(decision["model_label"], "hazard:decline")
        self.assertEqual(decision["candidate_codes"], ["DE:108"])
        self.assertEqual((decision["scope"], decision["code"]), ("uncertain", None))

    def test_only_agreeing_confident_specialist_and_base_resolve(self):
        cases = [
            (("unrelated", 0.99, 0.98), SPECIALIST, "outside_source_family"),
            (("maxspeed:end", 0.50, 0.01), SPECIALIST, "low_base_confidence"),
            (CLASSIFIER, ("DE:282", 0.69, 0.60), "low_specialist_confidence"),
            (CLASSIFIER, ("DE:282", 0.71, 0.05), "low_specialist_confidence"),
            (CLASSIFIER, None, "family_output_without_exact_printed_code"),
        ]
        for base, head, reason in cases:
            with self.subTest(base=base, head=head):
                result = pilot.classify(self.row, base, head, CATALOGUE)
                self.assertEqual((result["scope"], result["code"], result["reason"]), ("uncertain", None, reason))
        with self.assertRaisesRegex(ValueError, "Unknown specialist"):
            pilot.classify(self.row, CLASSIFIER, ("DE:278-999", 0.99, 0.98), CATALOGUE)


if __name__ == "__main__":
    unittest.main()
