#!/usr/bin/env python3
"""Score frozen end-limit classifiers on GTSRB's publisher-labelled sign tracks."""

import argparse
from collections import Counter, defaultdict
import csv
from io import BytesIO, TextIOWrapper
import json
from pathlib import Path
import re
import tempfile
from zipfile import ZipFile

from PIL import Image

if __package__:
    from . import predict_panoramax_reclassification as model
    from .evaluate_gtsrb_end_limits import ARCHIVE, CROSSWALK, DIGESTS, archive_hash
else:
    import predict_panoramax_reclassification as model
    from evaluate_gtsrb_end_limits import ARCHIVE, CROSSWALK, DIGESTS, archive_hash

ARCHIVE_SHA256 = 'd32ac4b5fa9a1cbd1994768413902e8193599d9434cf0a8eb9cfd00a6d3a290c'
TRACK_COUNTS = {6: 14, 32: 8}
ABSTAIN = 'abstain'


def assessment_classes(core):
    path = core / CROSSWALK
    model.require(archive_hash(path) == DIGESTS[CROSSWALK], 'Publisher field-class crosswalk hash differs')
    with path.open(encoding='ascii') as f:
        classes = {int(row['gtsrb_class_id']): row['vzkat_code'] for row in csv.DictReader(f)}
    model.require(TRACK_COUNTS.keys() <= classes.keys(), 'Missing track assessment class in crosswalk')
    return {class_id: classes[class_id] for class_id in TRACK_COUNTS}


def publisher_faces(archive, classes):
    model.require(archive_hash(archive) == ARCHIVE_SHA256, 'Publisher training archive hash differs')
    with ZipFile(archive) as images:
        for class_id, printed in classes.items():
            directory = f'GTSRB/Final_Training/Images/{class_id:05}/'
            seen = defaultdict(set)
            with images.open(directory + f'GT-{class_id:05}.csv') as stream:
                for r in csv.DictReader(TextIOWrapper(stream, encoding='ascii'), delimiter=';'):
                    name = r['Filename']
                    parts = re.fullmatch(r'(\d{5})_(\d{5})\.ppm', name)
                    model.require(parts and int(r['ClassId']) == class_id, 'Unexpected GTSRB identity')
                    track = f'{class_id:05}/{parts[1]}'
                    frame = int(parts[2])
                    model.require(frame not in seen[track], 'Duplicate frame in publisher track')
                    seen[track].add(frame)
                    member = directory + name
                    data = images.read(member)
                    x1, y1, x2, y2 = (int(r['Roi.' + axis]) for axis in ('X1', 'Y1', 'X2', 'Y2'))
                    box = (x1, y1, x2 + 1, y2 + 1)  # Publisher reports both endpoints inclusively.
                    with Image.open(BytesIO(data)) as im:
                        model.require(im.format == 'PPM' and im.size == (int(r['Width']), int(r['Height']))
                                      and 0 <= x1 <= x2 < im.width and 0 <= y1 <= y2 < im.height,
                                      'Invalid publisher dimensions or ROI: ' + member)
                        face = im.convert('RGB').crop(box)
                    yield dict(track=track, frame=frame, member=member, class_id=class_id, printed_code=printed,
                               roi_xyxy=box, ppm_sha256=model.sha(data), rgb_face_sha256=model.sha(face.tobytes())), face
            model.require(len(seen) == TRACK_COUNTS[class_id] and all(x == set(range(30)) for x in seen.values()),
                          'Incomplete publisher tracks')


def outcome(code, truth):
    if code == ABSTAIN:
        return ABSTAIN
    return 'correct' if code == truth else 'wrong'


def summarize_tracks(rows):
    by_track = defaultdict(list)
    for row in rows:
        by_track[row['track']].append(row)
    tracks, totals = [], {}
    for track, faces in sorted(by_track.items()):
        truth = faces[0]['printed_code']
        model.require(all(f['printed_code'] == truth for f in faces), 'Mixed printed classes in one track')
        total = totals.setdefault(truth, {
            'faces': Counter(correct=0, wrong=0, abstain=0), 'tracks': Counter(correct=0, wrong=0, abstain=0),
            'tracks_with_any_wrong_frame': 0, 'tracks_with_numbered_unlimited_confusion': 0,
            'numbered_unlimited_confusion_frames': 0,
        })
        votes = Counter(f['candidate_code'] or ABSTAIN for f in faces)
        top, n = votes.most_common(1)[0]
        code = top if 2 * n > len(faces) else ABSTAIN
        per_face = Counter(correct=0, wrong=0, abstain=0)
        for choice, count in votes.items():
            per_face[outcome(choice, truth)] += count
        result = outcome(code, truth)
        total['faces'].update(per_face)
        total['tracks'][result] += 1
        cross = sum(n for choice, n in votes.items()
                    if choice != ABSTAIN and (choice == 'DE:282') != (truth == 'DE:282'))
        total['tracks_with_any_wrong_frame'] += int(per_face['wrong'] > 0)
        total['tracks_with_numbered_unlimited_confusion'] += int(cross > 0)
        total['numbered_unlimited_confusion_frames'] += cross
        tracks.append(dict(track=track, printed_code=truth, frames=len(faces), face_results=per_face,
                           predictions=votes, majority_code=None if code == ABSTAIN else code, track_result=result))
    return tracks, totals


def evaluate(archive, core, inspector, weights, specialist, output):
    model.require(not output.exists(), 'Choose a new results directory')
    classes = assessment_classes(core)
    catalogue = model.catalogue(inspector)
    identity = model.model_info(inspector, specialist)
    codes = json.loads((specialist / 'classes.json').read_bytes())
    model.require(set(classes.values()) <= set(codes), 'Specialist lacks one or both assessment classes')
    predict = model.load_predictor(inspector, weights, specialist, catalogue['output_labels'][model.C7])
    rows = []
    incumbent_labels = defaultdict(Counter)
    for row, face in publisher_faces(archive, classes):
        base, head = predict(face, True)
        binding = dict(crop_id=row['member'], crop_sha256=row['rgb_face_sha256'], source_label='maxspeed:end',
                       source_fingerprint=row['ppm_sha256'], render_key=str(row['roi_xyxy']))
        incumbent = model.classify(binding, base, None, catalogue)
        candidate = model.classify(binding, base, head, catalogue)
        incumbent_labels[row['printed_code']][base[0]] += 1
        rows.append(dict(**row, incumbent_label=base[0], incumbent_score=base[1], incumbent_margin=base[2],
                         incumbent_code=incumbent['code'], incumbent_reason=incumbent['reason'],
                         candidate_code=candidate['code'], candidate_reason=candidate['reason'],
                         head_code=head[0] if head else None, head_score=head[1] if head else None,
                         head_margin=head[2] if head else None))
    tracks, totals = summarize_tracks(rows)
    base_tracks, base_totals = summarize_tracks([dict(row, candidate_code=row['incumbent_code']) for row in rows])
    for track, base_track in zip(tracks, base_tracks):
        track.update(incumbent_face_results=base_track['face_results'], incumbent_track_result=base_track['track_result'])
    report = dict(schema='gtsrb-end-limit-tracks-v1', publisher='Stallkamp et al., IJCNN 2011',
                  archive=ARCHIVE + 'GTSRB_Final_Training_Images.zip', archive_sha256=ARCHIVE_SHA256,
                  crosswalk=CROSSWALK, crosswalk_sha256=DIGESTS[CROSSWALK], model=identity,
                  split='GTSRB Final Training, evaluation only in this study', faces=len(rows), tracks=len(tracks),
                  rule='A printed code needs a strict majority of all 30 frames. Otherwise the track abstains.',
                  scenario='Every image is offered as a historical end-limit candidate; all production gates are retained.',
                  incumbent=base_totals, candidate=totals, incumbent_raw_labels=incumbent_labels,
                  exposure_status='Audit separately against each model ancestor. Publisher split is not an exposure certificate.',
                  promotion='hold')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / 'results'
        stage.mkdir(mode=0o700)
        for name, result in [('evaluation', report), ('predictions', rows), ('tracks', tracks)]:
            model.write_json(stage / (name + '.json'), result)
        stage.rename(output)
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('archive', 'core', 'inspector', 'weights', 'specialist', 'output'):
        parser.add_argument('--' + name, required=True, type=Path)
    report = evaluate(**{k: p.resolve() for k, p in vars(parser.parse_args()).items()})
    print(json.dumps({k: report[k] for k in ('faces', 'tracks', 'incumbent', 'candidate', 'promotion')}, indent=2))
