import unittest

import numpy as np
from PIL import Image
import torch

from scripts.tsr import train_de_60_80_recovery as verifier


class NumberedRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.base = ("maxspeed:end", 0.99, 0.98)
        self.old = dict(
            code=None,
            raw_code="DE:278-60",
            base_veto=False,
            reason="uncertain_field_specialist",
            score=0.61,
            margin=0.3,
        )
        self.first = ("DE:278-80", 0.65, 0.40)
        self.size = (48, 48)

    def test_existing_decisions_and_non_end_routes_are_preserved(self):
        for parent, base, size in [
            (dict(self.old, code="DE:278-70"), self.base, self.size),
            (dict(self.old, code="DE:278-60"), self.base, self.size),
            (dict(self.old, base_veto=True), self.base, self.size),
            (self.old, ("bad", 0.95, 0.9), self.size),
            (self.old, ("maxspeed:end", 0.45, 0.1), self.size),
            (self.old, self.base, (23, 45)),
        ]:
            with self.subTest(parent=parent, base=base, size=size):
                self.assertFalse(verifier.may_recover(parent, base, self.first, size))

    def test_either_earlier_reader_can_supply_a_numbered_hint(self):
        other = dict(self.old, raw_code="DE:282")
        self.assertTrue(verifier.may_recover(self.old, self.base, None, self.size))
        self.assertTrue(verifier.may_recover(other, self.base, self.first, self.size))
        self.assertFalse(verifier.may_recover(other, self.base, None, self.size))
        self.assertFalse(
            verifier.may_recover(other, self.base, ("DE:278-70", 1.0, 1.0), self.size)
        )

    def test_three_views_must_agree_and_pass_both_cutoffs(self):
        clear = ("DE:278-80", 0.99, 0.95)
        for weak in [
            ("DE:278-60", 0.98, 0.95),
            ("DE:278-80", 0.89, 0.70),
            ("DE:278-80", 0.93, 0.29),
            (verifier.LABELS[0], 0.99, 0.97),
        ]:
            v = [clear, weak, clear]
            out = verifier.recovery_decision(self.old, v)
            self.assertEqual(out, dict(self.old, numbered_views=v))
        out = verifier.recovery_decision(
            self.old, [clear, ("DE:278-80", 0.9, 0.6), clear]
        )
        self.assertEqual(
            (out["code"], out["score"], out["margin"], out["parent_raw_code"]),
            ("DE:278-80", 0.9, 0.6, "DE:278-60"),
        )

    def test_view_offsets_replicate_edge_without_wraparound(self):
        image = np.zeros((48, 48, 3), np.uint8)
        image[:, 7, :] = 255
        batch = verifier.shifted_views(Image.fromarray(image))
        self.assertEqual(batch.shape, (3, 3, 48, 48))
        torch.testing.assert_close(
            batch.sum((1, 2)).argmax(-1), torch.tensor([7, 9, 5])
        )
