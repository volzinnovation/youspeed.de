"""Offline behavior checks for the planner, run from a YouSpeed checkout."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("plan.py")
ROOT = SCRIPT.resolve().parents[3]
SEED = SCRIPT.parent.parent / "references/countries/AT.json"


class PlannerTest(unittest.TestCase):
    def run_plan(self, *args, valid=True):
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT), "--root", str(ROOT), *args],
            text=True, capture_output=True,
        )
        self.assertEqual(result.returncode, 0 if valid else 2, result.stderr)
        return json.loads(result.stdout) if valid else result.stderr

    def test_seed_drafts_and_totals(self):
        markets = self.run_plan("UK", "ES", "IT", "AT", "--issues")
        self.assertEqual(set(markets), {"GB", "ES", "IT", "AT"})
        for entry in markets.values():
            budget = entry["budget"]
            self.assertEqual(budget["in_country_days"], budget["pilot_days"] + budget["transfer_days"])
            issues = entry["issues"]
            self.assertEqual(set(issues), {"law", "map", "app", "signs", "model", "field"})
            self.assertEqual(issues["field"]["repo"], "streetshots-inspector")
            self.assertEqual(issues["law"]["repo"], "youspeed.de")
            self.assertIn(entry["iso3"] + "-rules.json", issues["law"]["body"])
        self.assertEqual(sum(m["budget"]["in_country_days"] for m in markets.values()), 24)

    def test_rates_are_reflected_in_drafts(self):
        gates = json.loads((ROOT / "shared/tsr/applicability/qualification-gates-v1.json").read_text())
        for rate in (40, 60, 100):
            entry = self.run_plan("GB", "--issues", "--encounters", str(rate))
            b = entry["GB"]["budget"]
            needed = (gates["minimumReviewedEncounters"] + rate - 1) // rate
            self.assertEqual(b["benchmark_days_by_measure"]["encounters"], needed)
            days = max(b["benchmark_days_by_measure"].values())
            self.assertEqual(b["benchmark_day_floor_before_scenarios"], days)
            self.assertIn(f"{days} productive days", entry["GB"]["issues"]["field"]["body"])
        zero = self.run_plan("AT", "--issues", "--encounters", "0")["AT"]
        self.assertIsNone(zero["budget"]["benchmark_day_floor_before_scenarios"])
        self.assertIn("no finite estimate", zero["issues"]["field"]["body"])

    def test_new_market_and_invalid_profiles(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "example.json"
            # Synthetic data used only to exercise the external profile interface.
            base = dict(json.loads(SEED.read_text()), iso2="PT", iso3="PRT", country="Portugal")
            path.write_text(json.dumps(base))
            item = self.run_plan(str(path), "--issues")["PT"]
            self.assertEqual(item["iso3"], "PRT")
            self.assertIn("PRT-rules.json", item["issues"]["law"]["body"])
            for edit in (dict(iso3="DEU"), dict(iso3="GBR"), dict(vision=None),
                         dict(law_sources={"invalid": "https://"}), dict(routes=[]), dict(reserve=-1)):
                path.write_text(json.dumps({**base, **edit}))
                self.run_plan(str(path), valid=False)
        self.run_plan("GB", "UK", valid=False)
        self.run_plan("AT", "--km", "nan", valid=False)


if __name__ == "__main__":
    unittest.main()
