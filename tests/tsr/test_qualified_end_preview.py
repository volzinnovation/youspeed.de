from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts.tsr import preview_qualified_end_signs as preview


class QualifiedPreviewTests(unittest.TestCase):
    def test_only_qualified_and_operationally_accepted_outputs_reach_provider(self):
        bindings = dict(
            crop_id="c",
            crop_sha256="a" * 64,
            render_key="b" * 64,
            source_fingerprint="c" * 64,
        )
        base = ("maxspeed:end", 0.98, 0.93)
        for candidate, qualified, expected, reason in [
            ("DE:282", ["DE:282"], "DE:282", "accepted_field_specialist"),
            ("DE:278-80", ["DE:282"], None, "withheld_by_field_qualification"),
            ("DE:282", [], None, "withheld_by_field_qualification"),
            (None, ["DE:282"], None, "confident_base_non_end"),
        ]:
            with self.subTest(candidate=candidate, qualified=qualified):
                raw = dict(
                    code=candidate,
                    raw_code=candidate or "DE:282",
                    reason="accepted_field_specialist"
                    if candidate
                    else "confident_base_non_end",
                    score=0.99,
                    margin=0.98,
                )
                p = preview.proposal(bindings, raw, base, qualified)
                self.assertEqual(
                    (p["code"], p["scope"], p["reason"], p["raw_candidate_code"]),
                    (expected, "exact" if expected else "uncertain", reason, candidate),
                )
                self.assertEqual({k: p[k] for k in bindings}, bindings)

    def test_qualification_binds_candidate_partition_and_class_membership(self):
        model = preview.model
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            card = root / "candidate.json"
            report = root / "qualification.json"
            meta = dict(
                weights_sha256="a" * 64,
                base_checkpoint_sha256=model.C7,
                ontology_sha256="b" * 64,
                catalogue_sha256=model.CATALOGUE,
                physical_partition_seal_sha256="c" * 64,
                labels=["DE:282", "DE:278-80", preview.field.REJECT],
            )
            card.write_bytes(model.canon(meta))
            catalog = dict(
                ontology_sha256=meta["ontology_sha256"],
                entries=[{"code": x} for x in ("DE:282", "DE:278-80", "DE:280")],
            )
            decisions = {
                "DE:282": {"decision": "hold"},
                "DE:278-80": {"decision": "review_only_preview"},
            }
            good = dict(
                schema="de-printed-end-qualification-v1",
                new_checkpoint_manifest_sha256=model.sha(card.read_bytes()),
                new_weights_sha256=meta["weights_sha256"],
                base_checkpoint_sha256=model.C7,
                physical_partition_sha256=meta["physical_partition_seal_sha256"],
                decisions=decisions,
            )
            with patch.object(model, "catalogue", return_value=catalog):

                def do(doc):
                    report.write_bytes(model.canon(doc))
                    return preview.preview_model(
                        root, root, report, model.sha(report.read_bytes())
                    )

                info, accepted = do(good)
                self.assertEqual(accepted, ["DE:278-80"])
                self.assertEqual(
                    info["candidate_manifest_sha256"],
                    good["new_checkpoint_manifest_sha256"],
                )
                for invalid in [
                    dict(good, physical_partition_sha256="f" * 64),
                    dict(good, new_weights_sha256="0" * 64),
                    dict(good, decisions={"DE:282": {"decision": "hold"}}),
                    dict(
                        good,
                        decisions=dict(
                            decisions, **{"DE:282": {"decision": "release"}}
                        ),
                    ),
                ]:
                    with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                        do(invalid)
                report.write_bytes(model.canon(good))
                with self.assertRaisesRegex(ValueError, "Content SHA-256"):
                    preview.preview_model(root, root, report, "0" * 64)
                card.write_bytes(card.read_bytes() + b"\n")
                with self.assertRaisesRegex(ValueError, "Qualification differs"):
                    do(good)


if __name__ == "__main__":
    unittest.main()
