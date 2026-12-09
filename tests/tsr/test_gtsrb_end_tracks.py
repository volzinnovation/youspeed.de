from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from scripts.tsr.evaluate_gtsrb_end_tracks import CROSSWALK, assessment_classes, summarize_tracks


class GtsrbEndTracksTest(unittest.TestCase):
    def test_changed_source_crosswalk_fails_before_scoring(self):
        with TemporaryDirectory() as tmp:
            core = Path(tmp)
            path = core / CROSSWALK
            path.parent.mkdir(parents=True)
            path.write_text('gtsrb_class_id,vzkat_code\n6,DE:282\n32,DE:278-80\n')
            with self.assertRaisesRegex(ValueError, 'crosswalk hash differs'):
                assessment_classes(core)

    def test_strict_majority_counts_abstentions_and_wrong_proposals_on_same_track(self):
        rows = []
        for track, truth, counts in [
            ('00006/00000', 'DE:278-80', [('DE:278-80', 15), (None, 14), ('DE:282', 1)]),
            ('00032/00000', 'DE:282', [('DE:282', 16), ('DE:278-30', 14)]),
            ('00032/00001', 'DE:282', [('DE:278-30', 16), ('DE:282', 14)]),
        ]:
            for choice, n in counts:
                rows.extend(dict(track=track, printed_code=truth, candidate_code=choice) for _ in range(n))
        tracks, scores = summarize_tracks(rows)
        self.assertEqual([r['majority_code'] for r in tracks], [None, 'DE:282', 'DE:278-30'])
        self.assertEqual(scores['DE:278-80']['tracks'], {'correct': 0, 'wrong': 0, 'abstain': 1})
        self.assertEqual(scores['DE:282']['tracks'], {'correct': 1, 'wrong': 1, 'abstain': 0})
        self.assertEqual(scores['DE:282']['tracks_with_any_wrong_frame'], 2)
        self.assertEqual(scores['DE:282']['numbered_unlimited_confusion_frames'], 30)
        self.assertEqual(scores['DE:278-80']['tracks_with_numbered_unlimited_confusion'], 1)
