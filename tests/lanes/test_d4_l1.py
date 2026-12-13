import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import torch

sys.path.insert(0, str(Path(__file__).parents[2]))
from scripts.lanes import d4_l1, inventory_d4_l1


class RoadMaskTest(unittest.TestCase):
    def test_padding_and_unknown_labels_are_excluded(self):
        image = np.zeros((2, 4, 3), dtype=np.uint8)
        mask = np.array([[1, 0, 255, 0], [1, 255, 255, 0]], dtype=np.uint8)
        _, transform = d4_l1.full_frame(image)
        target, valid = d4_l1.targets(mask, transform)
        self.assertEqual(transform["padTop"], 256)
        self.assertFalse(bool(valid[:, :256].any()))
        self.assertFalse(bool(valid[:, -256:].any()))
        self.assertTrue(bool(valid[0, 350, 350]))
        self.assertFalse(bool(valid[0, 350, 650]))
        self.assertFalse(bool(target[0, 350, 350]))
        self.assertTrue(bool(target[0, 350, 100]))
        self.assertFalse(bool((target & ~valid).any()))

    def test_unknown_pixels_do_not_affect_loss_or_gradients(self):
        target = torch.tensor([[[[1.0, 0.0, 0.0]]]])
        valid = torch.tensor([[[[1.0, 1.0, 0.0]]]])
        logits = torch.tensor([[[[0.0, 0.0, 50.0]]]], requires_grad=True)
        loss = d4_l1.shared.masked_loss(logits, target, valid, 1.0)
        alternative = d4_l1.shared.masked_loss(torch.zeros_like(logits), target, valid, 1.0)
        torch.testing.assert_close(loss, alternative)
        loss.backward()
        self.assertEqual(float(logits.grad[0, 0, 0, 2]), 0.0)
        self.assertNotEqual(float(logits.grad[0, 0, 0, 1]), 0.0)

    def test_mobile_window_geometry_at_two_to_one_boundary(self):
        self.assertEqual(d4_l1.edge_windows(720, 1280), [(0, 0, 720, 1280)])
        self.assertEqual(d4_l1.edge_windows(1440, 720), [(0, 0, 720, 720), (720, 0, 1440, 720)])
        self.assertEqual(d4_l1.edge_windows(1441, 720),
                         [(0, 0, 720, 720), (721, 0, 1441, 720), (0, 0, 1441, 720)])


class SourceInventoryTest(unittest.TestCase):
    def test_crop_and_owner_only_frame_do_not_enter_public_full_frame_pool(self):
        frame = dict(source="panoramax", task="detector", sample_id="f1", status="active",
                     visibility="anyone", media_verified=True, annotation_sha256="marker",
                     label_origin="source_annotation", sha256="shared-bytes",
                     picture_id="picture", group_id="provisional", group_status="provisional")
        rows = [frame, dict(frame, sample_id="f2", visibility="owner-only"),
                dict(frame, sample_id="c1", task="classificator")]
        content = "".join(json.dumps(row) + "\n" for row in rows).encode()
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "metadata.jsonl"
            path.write_bytes(content)
            with patch.multiple(inventory_d4_l1, METADATA_SHA256=hashlib.sha256(content).hexdigest(),
                                SOURCE_COUNTS={"frame": 2, "panoramax": 1}):
                result = inventory_d4_l1.inventory(path)
                self.assertEqual(result["rows"], 3)
                self.assertEqual(result["sources"]["frame"]["public_full_frame_candidates"], 1)
                self.assertEqual(result["public_full_frame_identities"]["media_sha256"]["distinct"], 1)
                self.assertEqual(result["road_training_rows_verified"], 0)
                self.assertEqual(result["temporal_links_verified"], 0)
            with self.assertRaisesRegex(ValueError, "pinned StreetShots snapshot"):
                inventory_d4_l1.inventory(path)


if __name__ == "__main__":
    unittest.main()
