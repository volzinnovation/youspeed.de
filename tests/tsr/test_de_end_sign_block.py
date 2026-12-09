import unittest

from scripts.tsr.qualify_de_end_sign_block import class_decisions
from tests.tsr.test_qualify_de_field_end_specialist import RULES


class IndependentBlockTests(unittest.TestCase):
    def test_only_new_sites_supply_support_and_old_errors_can_veto(self):
        def row(code, group, new, cohort):
            return dict(
                truth=code,
                group=group,
                new=new,
                first=None,
                role="fresh",
                cohort=cohort,
            )

        codes = ["DE:282", "DE:278-80", "DE:278-50"]
        block = [row("DE:282", str(i), "DE:282", "new") for i in range(5)]
        block += [row("DE:278-80", f"number-{i}", "DE:278-80", "new") for i in range(3)]
        block += [row("DE:274-70", f"control-{i}", None, "new") for i in range(3)]
        block += [row("DE:278-50", f"other-{i}", "DE:278-50", "new") for i in range(5)]
        history = [row("DE:278-80", "old", "DE:278-80", "old")]
        decisions = class_decisions(block, history, codes, RULES)
        self.assertEqual(decisions["DE:282"]["decision"], "review_only_preview")
        self.assertEqual(decisions["DE:278-80"]["positive_sites"], 3)
        self.assertEqual(decisions["DE:278-50"]["decision"], "hold")
        history.append(row("DE:278-80", "old2", "DE:282", "old"))
        decisions = class_decisions(block, history, codes, RULES)
        self.assertIn("wrong_accepted_class", decisions["DE:282"]["reasons"])
