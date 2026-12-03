import unittest

import numpy as np

from scripts.tsr.train_de_field_end_specialist import (
    DRAWS_PER_CLASS,
    REJECT,
    class_draws,
    decision,
)


class FieldEndSpecialistTest(unittest.TestCase):
    def test_quality_control_and_gate_precedence(self):
        positive = ("DE:282", 0.94, 0.8)
        admitted = ("maxspeed:end", 0.91, 0.6)
        self.assertEqual(decision(positive, admitted, (24, 25))["code"], "DE:282")
        self.assertIsNone(decision(positive, admitted, (23, 100))["code"])
        self.assertIsNone(
            decision(positive, ("no_overtaking:end", 0.71, 0.16), (40, 40))["code"]
        )
        self.assertIsNone(decision((REJECT, 0.99, 0.98), admitted, (60, 60))["code"])
        self.assertIsNone(decision(("DE:282", 0.899, 0.8), admitted, (60, 60))["code"])
        self.assertIsNone(decision(("DE:282", 0.92, 0.29), admitted, (60, 60))["code"])
        self.assertEqual(
            decision(positive, ("bad", 0.99, 0.98), (60, 60))["code"], "DE:282"
        )

    def test_equal_site_sampling_even_when_a_site_has_repeated_views(self):
        rows = [
            dict(code="DE:282", group="art", real=False),
            dict(code="DE:280", group="art2", real=False),
        ]
        rows += [dict(code="DE:282", group="site-a", real=True)] * 4
        rows += [dict(code="DE:282", group="site-b", real=True)]
        draws = class_draws(rows, ["DE:282", REJECT], np.random.default_rng(42))
        self.assertEqual(len(draws), 2 * DRAWS_PER_CLASS)
        self.assertIn(0, draws)
        n_a = sum(rows[i]["group"] == "site-a" for i in draws)
        n_b = sum(rows[i]["group"] == "site-b" for i in draws)
        self.assertLessEqual(abs(n_a - n_b), 1)
