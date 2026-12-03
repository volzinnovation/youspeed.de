import unittest

from scripts.tsr import train_de_plain_recovery as recovery


class PlainRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.base = ("maxspeed:end", 0.99, 0.98)
        self.first = ("DE:282", 0.98, 0.95)
        self.old = dict(
            code=None,
            base_veto=False,
            reason="uncertain_field_specialist",
            raw_code="DE:278-80",
            score=0.51,
            margin=0.09,
        )

    def test_requires_native_gate_both_readers_and_original_route(self):
        self.assertTrue(recovery.may_recover(self.old, self.base, self.first, (52, 60)))
        for parent, base, first, size in [
            (dict(self.old, code="DE:278-70"), self.base, self.first, (52, 60)),
            (dict(self.old, code="DE:282"), self.base, self.first, (52, 60)),
            (dict(self.old, base_veto=True), self.base, self.first, (52, 60)),
            (self.old, self.base, self.first, (23, 48)),
            (self.old, ("bad", 0.98, 0.96), self.first, (52, 60)),
            (self.old, self.base, ("DE:282", 0.89, 0.78), (52, 60)),
            (self.old, self.base, ("DE:278-80", 0.99, 0.98), (52, 60)),
            (self.old, self.base, None, (52, 60)),
        ]:
            with self.subTest(parent=parent, base=base, first=first, size=size):
                self.assertFalse(recovery.may_recover(parent, base, first, size))
        for verifier in [
            (recovery.OTHER, 0.99, 0.98),
            (recovery.PLAIN, 0.89, 0.78),
            (recovery.PLAIN, 0.98, 0.20),
        ]:
            self.assertIsNone(
                recovery.recovery_decision(self.old, self.first, verifier)["code"]
            )
        confirmed = recovery.recovery_decision(
            self.old, self.first, ("DE:282", 0.95, 0.90)
        )
        self.assertEqual(
            (
                confirmed["code"],
                confirmed["reason"],
                confirmed["score"],
                confirmed["margin"],
            ),
            ("DE:282", "confirmed_plain_end", 0.95, 0.90),
        )
