import json
from pathlib import Path
import tempfile
import unittest

from scripts.tsr import train_de_mandatory_turn as turn


class MandatoryTurnTests(unittest.TestCase):
    def test_refine_both_directions_only_when_all_three_native_views_agree(self):
        for src, dst in [("DE:209", "DE:209-10"), ("DE:209-10", "DE:209")]:
            base = (turn.TARGETS[src], 0.99, 0.98)
            views = [(dst, 0.99, 0.92), (dst, 0.95, 0.35), (dst, 0.98, 0.9)]
            out = turn.decide(base, views)
            self.assertEqual(
                (out["code"], out["label"], out["base_label"]),
                (dst, turn.TARGETS[dst], base[0]),
            )
            self.assertEqual((out["score"], out["margin"]), (0.95, 0.35))
            for variant in [
                [],
                [views[0], (dst, 0.9499, 0.47), views[2]],
                [(dst, 0.96, 0.349), *views[1:]],
                [(src, 0.99, 0.98), *views[1:]],
                [("other_printed_face", 0.99, 0.98)] * 3,
            ]:
                with self.subTest(variant=variant):
                    self.assertIsNone(turn.decide(base, variant)["code"])
                    self.assertEqual(turn.decide(base, variant)["label"], base[0])

    def test_other_outputs_pass_through_even_when_verifier_sees_a_turn(self):
        for label in [
            "arrow_straight",
            "arrow_right_down",
            "arrow_straight_right",
            "hazard:curve_left",
            "maxspeed:60",
        ]:
            r = turn.decide((label, 1, 1), [("DE:209", 1, 1)] * 3)
            self.assertEqual(r["label"], label)
            self.assertEqual(r["reason"], "outside_mandatory_turn_labels")
            self.assertIsNone(r["code"])

    def test_mixed_publisher_class_cannot_be_used_as_direction_truth(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "intake.jsonl"
            r = dict(
                source="gtsign",
                source_class=36,
                code="DE:209",
                split="train",
                unreflected=True,
                training_eligible=True,
                publisher_train_exclusive_frame=True,
                visual_readings=["R", "L"],
            )
            path.write_text(json.dumps(r))
            with self.assertRaisesRegex(ValueError, "Unverified training label"):
                turn.load_training(path)
            r.update(
                visual_readings=["R", "R"],
                publisher_train_exclusive_frame=False,
                rights={
                    "license": "CC-BY-SA-4.0",
                    "purpose": "internal_classifier_training",
                    "public_redistribution": False,
                },
            )
            path.write_text(json.dumps(r))
            with self.assertRaisesRegex(ValueError, "Unverified training source"):
                turn.load_training(path)
