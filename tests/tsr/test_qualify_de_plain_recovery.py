import unittest

from scripts.tsr import qualify_de_plain_recovery as recovery
from tests.tsr.test_qualify_de_field_end_specialist import RULES


class RecoveryQualificationTests(unittest.TestCase):
    def cases(self):
        rows = []
        for code in sorted(recovery.block.TARGETS | {"DE:280"}):
            end = code != "DE:280"
            for site in range(5):
                rows.append(
                    dict(
                        group=f"{code}-{site}",
                        truth=code,
                        new=code if end else None,
                        parent=code if end else None,
                        first=code if end else None,
                        cohort="field",
                        role="fresh",
                    )
                )
        return rows

    def test_require_improvement_for_plain_and_preserved_numbered_sites(self):
        fresh = self.cases()
        regression = self.cases()
        codes = sorted(recovery.block.TARGETS)
        stable = recovery.decisions(fresh, regression, [], codes, RULES)
        self.assertIn("plain_coverage_not_recovered_on_21", stable["DE:282"]["reasons"])
        next(r for r in regression if r["truth"] == "DE:282")["parent"] = None
        next(r for r in regression if r["truth"] == "DE:278-80")["new"] = None
        verdict = recovery.decisions(fresh, regression, [], codes, RULES)
        self.assertEqual(verdict["DE:282"]["decision"], "review_only_preview")
        self.assertIn("lost_numbered_sites_on_21", verdict["DE:278-80"]["reasons"])
        self.assertEqual(verdict["DE:278-70"]["decision"], "review_only_preview")

    def test_a_wrong_plain_recovery_vetoes_both_affected_codes(self):
        current = self.cases()
        baseline = self.cases()
        next(r for r in baseline if r["truth"] == "DE:282")["parent"] = None
        old = [
            dict(
                truth="DE:278-80",
                new="DE:282",
                group="one",
                cohort="published",
                role="reserved",
            )
        ]
        verdict = recovery.decisions(
            current, baseline, old, sorted(recovery.block.TARGETS), RULES
        )
        for code in ("DE:282", "DE:278-80"):
            self.assertIn("wrong_accepted_class", verdict[code]["reasons"])
        self.assertEqual(verdict["DE:278-70"]["decision"], "review_only_preview")
