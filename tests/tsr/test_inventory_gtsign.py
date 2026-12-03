import json
from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

from PIL import Image

from scripts.tsr import inventory_gtsign as inventory


def member(frame, index=1):
    return f"036/{frame}_{index}_S_2.jpg"


MAPPING = {36: {"scope": "alternatives", "printed_codes": ["DE:209", "DE:209-10", "DE:209-30"]}}


def training(entry):
    return dict(source="gtsign", publisher_path=entry["member"], source_class=36,
                picture_id=entry["picture_id"], native_source_sha256=entry["publisher_sha256"],
                code="DE:209-10", visual_readings=["L", "L"], training_eligible=True, split="train",
                unreflected=True, coordinates=[10, 52], sequence_id="sequence", group_id="installation")


class GtsignInventoryTests(unittest.TestCase):
    def test_reserved_frames_quarantine_siblings_and_transitive_identical_bytes(self):
        # Frame 10 has two held-out siblings. Shared bytes join 10 -> 20 -> 30.
        images = {member(10): b"a", member(10, 2): b"b", member(20): b"b",
                  member(20, 2): b"c", member(30): b"c", member(30, 2): b"d", member(40): b"e"}
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "sources.zip"
            with ZipFile(path, "w") as archive:
                for name, pixels in images.items():
                    archive.writestr("GTSIGN-220/" + name, pixels)
            rows, _ = inventory.screen(path, dict.fromkeys(images, "train"), MAPPING, {"10"})
        by_member = {r["member"]: r for r in rows}
        self.assertEqual(by_member[member(40)]["disposition"], "needs_visual_class")
        for r in rows:
            if r["picture_id"] != "40":
                self.assertEqual(r["disposition"], "reserved_evaluation_frame")
                with self.assertRaisesRegex(ValueError, "Reserved"):
                    inventory.verified_turn_members(rows, [training(r)])
        clear = training(by_member[member(40)])
        self.assertEqual(inventory.verified_turn_members(rows, [clear]), {member(40): "DE:209-10"})
        for reads in ([], ["L"], ["L", "R"], ["R", "R"]):
            with self.assertRaisesRegex(ValueError, "Independent visual"):
                inventory.verified_turn_members(rows, [dict(clear, visual_readings=reads)])

    def test_missing_and_unlisted_members_and_publisher_validation_protect_train_siblings(self):
        paths = {member(1): "train", member(1, 2): "val", member(2): "train",
                 member(2, 2): "train", member(3): "train", member(4): "test"}
        archive_names = (set(paths) - {member(2, 2)}) | {member(3, 2)}
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "sources.zip"
            with ZipFile(path, "w") as archive:
                for name in archive_names:
                    archive.writestr("GTSIGN-220/" + name, name.encode())
            rows, _ = inventory.screen(path, paths, MAPPING, set())
        actions = {r["member"]: r["disposition"] for r in rows}
        self.assertEqual(actions[member(2, 2)], "archive_split_mismatch")
        self.assertEqual(actions[member(3, 2)], "archive_split_mismatch")
        for name in (member(1), member(1, 2), member(2), member(3), member(4)):
            self.assertEqual(actions[name], "reserved_publisher_group")

    def test_receipt_requires_same_ledger_inventory_bytes_and_held_partition(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            entry = dict(member=member(40), publisher_id=36, picture_id="40",
                         publisher_sha256="b" * 64, frame_group="40", disposition="needs_visual_class",
                         printed_codes=["DE:209", "DE:209-10"])
            rows = [training(entry)]
            ledger = root / "train.jsonl"
            ledger.write_text(json.dumps(rows[0]) + "\n")
            crops = root / "crops.jsonl"
            crops.write_text(json.dumps(entry) + "\n")
            path = root / "receipt.json"
            partition = "d" * 64
            members = inventory.verified_turn_members([entry], rows)
            summary = dict(schema="gtsign-training-inventory-v1", archive_sha256=inventory.ARCHIVE,
                           crosswalk_sha256=inventory.CROSSWALK, publisher_splits=inventory.SPLITS,
                           training_ledger_sha256=inventory.archive_hash(ledger), reviewed_training_rows=1,
                           reviewed_members_sha256=inventory.model.sha(inventory.model.canon(members)),
                           crops_sha256=inventory.archive_hash(crops), reservations=[dict(sha256=partition)])
            path.write_text(json.dumps(summary))
            self.assertEqual(inventory.require_training_receipt(path, ledger, rows, reserved_partition_sha256=partition),
                             inventory.archive_hash(path))
            with self.assertRaisesRegex(ValueError, "split"):
                inventory.require_training_receipt(path, ledger, rows, reserved_partition_sha256="0" * 64)
            crops.write_text(crops.read_text() + "\n")
            with self.assertRaisesRegex(ValueError, "inventory rows changed"):
                inventory.require_training_receipt(path, ledger, rows, reserved_partition_sha256=partition)

    def test_rejects_another_source_crop_even_when_its_own_hash_is_correct(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            Image.new("RGB", (8, 8), "white").save(root / "parent.jpg")
            path = root / "sources.zip"
            with ZipFile(path, "w") as archive:
                archive.write(root / "parent.jpg", "GTSIGN-220/" + member(40))
            im = Image.new("RGB", (4, 4), "black")
            im.save(root / "crop.png")
            row = dict(source="gtsign", publisher_path=member(40), bbox=[0, 0, 4, 4],
                       source_size=[8, 8], native_size=[4, 4], path="crop.png",
                       sha256=inventory.archive_hash(root / "crop.png"), sha256_rgb=inventory.model.sha(im.tobytes()))
            with self.assertRaisesRegex(ValueError, "pixels differ"):
                inventory.verify_native_turn_crops(path, [row], root)


if __name__ == "__main__":
    unittest.main()
