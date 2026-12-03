import unittest

from scripts.tsr import qualify_de_60_80_recovery as recovery
from tests.tsr.test_qualify_de_field_end_specialist import RULES


class NumberedQualificationTests(unittest.TestCase):
    def setUp(self):
        self.codes = sorted(recovery.TARGETS)
        self.rows = []
        for code in [*self.codes, "DE:280"]:
            choice = None if code == "DE:280" else code
            for site in range(5):
                self.rows.append(
                    dict(
                        group=f"{code}_{site}",
                        truth=code,
                        new=choice,
                        parent=choice,
                        first=choice,
                        role="fresh",
                        cohort="field",
                    )
                )

    def test_require_the_other_speed_even_with_plain_signs_and_controls(self):
        fewer = [
            r
            for r in self.rows
            if r["truth"] != "DE:278-60" or r["group"].endswith("_0")
        ]
        decisions = recovery.decisions(fewer, [], self.codes, RULES)
        self.assertIn(
            "insufficient_60_80_comparison_sites", decisions["DE:278-80"]["reasons"]
        )
        self.assertEqual(decisions["DE:282"]["decision"], "review_only_preview")

    def test_wrong_speed_on_old_evidence_vetoes_both_speeds(self):
        prior = dict(
            self.rows[0],
            truth="DE:278-80",
            new="DE:278-60",
            role="diagnostic",
            group="one",
            block="issue21",
        )
        decisions = recovery.decisions(self.rows, [prior], self.codes, RULES)
        for code in recovery.PAIR:
            self.assertIn("wrong_accepted_class", decisions[code]["reasons"])
        self.assertEqual(decisions["DE:278-70"]["decision"], "review_only_preview")
        self.assertEqual(decisions["DE:282"]["decision"], "review_only_preview")

    def test_only_new_physical_sites_supply_qualification(self):
        prior = [dict(r, block="issue22") for r in self.rows]
        decisions = recovery.decisions([], prior, self.codes, RULES)
        for code in self.codes:
            self.assertEqual(decisions[code]["positive_sites"], 0)
            self.assertEqual(decisions[code]["decision"], "hold")
