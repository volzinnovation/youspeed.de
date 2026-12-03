import unittest

from scripts.tsr.qualify_de_field_end_specialist import decide

CODES = ["DE:282", "DE:278-80", "DE:278-30"]
RULES = dict(
    min_fresh_positive_sites=5,
    min_fresh_opposite_sites=3,
    min_fresh_control_sites=3,
    min_fresh_correct_site_recall=0.5,
    max_wrong_accepted_touching_class=0,
)


class PhysicalSignQualificationTest(unittest.TestCase):
    def row(self, code, site, choice, role="fresh"):
        return dict(
            truth=code, group=site, role=role, cohort=role, new=choice, first=None
        )

    def test_duplicates_cannot_supply_missing_sites(self):
        rows = [self.row("DE:282", "same", "DE:282") for _ in range(50)]
        result = decide(rows, CODES, RULES)["DE:282"]
        self.assertEqual(result["positive_sites"], 1)
        self.assertEqual(result["decision"], "hold")

    def test_independent_support_and_harmful_regression(self):
        rows = [self.row("DE:282", f"plain-{i}", "DE:282") for i in range(5)]
        rows += [self.row("DE:278-80", f"speed-{i}", "DE:278-80") for i in range(3)]
        rows += [self.row("DE:281", f"control-{i}", None) for i in range(3)]
        self.assertEqual(
            decide(rows, CODES, RULES)["DE:282"]["decision"], "review_only_preview"
        )
        rows.append(self.row("DE:278-80", "prior-track", "DE:282", "regression"))
        verdicts = decide(rows, CODES, RULES)
        for code in ("DE:282", "DE:278-80"):
            self.assertIn("wrong_accepted_class", verdicts[code]["reasons"])
        self.assertEqual(verdicts["DE:278-30"]["positive_sites"], 0)
