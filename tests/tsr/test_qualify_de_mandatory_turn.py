import unittest

from scripts.tsr.qualify_de_mandatory_turn import TARGETS, decide, group_correct


def row(code, group, accepted=None, base="other", cohort="fresh", family=None):
    return dict(
        truth=code,
        group=group,
        accepted=accepted,
        base=base,
        composed=TARGETS.get(accepted, base),
        cohort=cohort,
        family=family,
    )


class TurnQualificationTest(unittest.TestCase):
    def setUp(self):
        self.rows = [
            row(code, f"{code}-{i}", code) for code in TARGETS for i in range(5)
        ]
        for family in (
            "curve_warning",
            "straight_or_turn",
            "keep_side",
            "straight_only",
        ):
            self.rows.extend(
                row("other", f"{family}-{i}", family=family) for i in range(3)
            )

    def test_publisher_controls_and_diagnostics_can_veto(self):
        self.assertTrue(
            all(
                v["decision"] == "review_only_preview"
                for v in decide(self.rows).values()
            )
        )
        for cohort in ("gtsrb", "diagnostic"):
            with self.subTest(cohort=cohort):
                results = decide(
                    self.rows + [row("other", None, "DE:209", cohort=cohort)]
                )
                self.assertEqual(
                    results["DE:209"]["wrong_suggestions_touching_class"], {cohort: 1}
                )
                self.assertEqual(results["DE:209"]["decision"], "hold")
                self.assertEqual(
                    results["DE:209-10"]["decision"], "review_only_preview"
                )
        wrong = decide(self.rows + [row("DE:209-10", None, "DE:209", cohort="gtsrb")])
        self.assertTrue(all(v["decision"] == "hold" for v in wrong.values()))

    def test_abstention_does_not_count_as_an_accepted_correction(self):
        unchanged = [
            row("DE:209", f"site-{i}", base="arrow_turn_right") for i in range(5)
        ]
        verdict = decide([r for r in self.rows if r["truth"] != "DE:209"] + unchanged)[
            "DE:209"
        ]
        self.assertEqual(
            (verdict["fresh_correct_composed"], verdict["fresh_accepted_correct"]),
            (5, 0),
        )
        self.assertEqual(verdict["decision"], "hold")

    def test_repeated_observations_do_not_supply_independent_support(self):
        rows = [
            row("DE:209", "same", "DE:209"),
            row("DE:209", "same"),
            row("DE:209", "conflict", "DE:209"),
            row("DE:209", "conflict", "DE:209-10"),
        ]
        self.assertEqual(group_correct(rows, "accepted", "DE:209"), 1)
        repeated = [dict(r, group="one") for r in self.rows]
        verdict = decide(repeated)["DE:209"]
        self.assertEqual(verdict["fresh_positive_sites"], 1)
        self.assertFalse(verdict["checks"]["control_family_coverage"])
