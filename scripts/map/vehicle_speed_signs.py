"""Resolve MobiData sign assemblies without inferring panel order from location."""

from itertools import groupby
import json

from approved_sign_groups import danger_sign_artwork, numeric_limit
from traffic_sign_inventory import SOURCE_ID as MOBIDATA

PLATE_CODES = ('DE:1052-30', 'DE:1052-31')


def inventory_danger_signs(db):
    """Return only changed links, so an unchanged packed source needs no writable copy."""
    required = {
        'traffic_sign_inventory': {'source_id', 'record_key', 'sign_code', 'group_id', 'location_id'},
        'traffic_sign_runtime': {'source_id', 'record_key', 'sign_code', 'sign_id'},
        'traffic_sign_association': {'sign_id', 'evidence_json'},
    }
    for table, columns in required.items():
        if not columns.issubset(row[1] for row in db.execute(f'PRAGMA table_info({table})')):
            return {}

    # Include ambiguous and unmaterialized panels in the count. A shared
    # coordinate or GruppenReihung is never proof of a shared assembly.
    rows = db.execute('''SELECT i.group_id, i.location_id, i.sign_code, a.sign_id,
                                CASE WHEN json_type(a.evidence_json, '$.danger_sign')
                                     IS NOT NULL THEN a.evidence_json END
        FROM traffic_sign_inventory i LEFT JOIN traffic_sign_runtime s
          ON s.source_id=i.source_id AND s.record_key=i.record_key AND s.sign_code=i.sign_code
        LEFT JOIN traffic_sign_association a ON a.sign_id=s.sign_id
        WHERE i.source_id=? AND (i.sign_code GLOB 'DE:274*' OR i.sign_code GLOB 'DE:1[0-9][0-9]'
                                  OR i.sign_code GLOB 'DE:1[0-9][0-9][^0-9]*')
        ORDER BY i.group_id, i.location_id''', (MOBIDATA,))
    changes = {}
    for (group, location), members in groupby(rows, key=lambda row: row[:2]):
        limits, warnings = [], []
        for _, _, code, sign, previous in members:
            if code.startswith('DE:274'):
                limits.append((code, sign, previous))
            else:
                warnings.append((code, sign))
        link = None
        if group and location and len(limits) == len(warnings) == 1:
            code, warning = warnings[0]
            if numeric_limit(limits[0][0]) and warning and code in danger_sign_artwork():
                link = {'sign_id': warning, 'sign_code': code, 'basis': 'inventory_group'}
        for _, sign, previous in limits:
            old = json.loads(previous).get('danger_sign') if previous else None
            if old is not None and (not isinstance(old, dict) or old.get('basis') != 'inventory_group'):
                continue
            if sign and old != link:
                changes[sign] = link
    return changes


def attach_inventory_danger_signs(db, pairs):
    """Update presentation evidence only, preserving the original association and rule."""
    for sign, link in pairs.items():
        if link is None:
            db.execute("""UPDATE traffic_sign_association
                SET evidence_json=json_remove(evidence_json, '$.danger_sign') WHERE sign_id=?""", (sign,))
        else:
            db.execute("""UPDATE traffic_sign_association
                SET evidence_json=json_set(evidence_json, '$.danger_sign', json(?)) WHERE sign_id=?""",
                       (json.dumps(link), sign))


def restricted_inventory_signs(db):
    columns = {row[1] for row in db.execute('PRAGMA table_info(traffic_sign_inventory)')}
    restricted = {}
    if {'group_id', 'location_id'}.issubset(columns):
        marks = ','.join('?' for _ in PLATE_CODES)
        # MobiData gives a sign assembly one group ID. Group order distinguishes
        # different assemblies on the same support and is not a plate position.
        query = f'''SELECT p.source_id, p.record_key, z.sign_code
            FROM traffic_sign_inventory z JOIN traffic_sign_inventory p
              ON p.source_id=z.source_id AND p.group_id=z.group_id AND p.location_id=z.location_id
            WHERE z.sign_code IN ({marks}) AND (p.sign_code GLOB 'DE:274-*' OR p.sign_code GLOB 'DE:274[[]*')
              AND (SELECT count(*) FROM traffic_sign_inventory member
                   WHERE member.source_id=p.source_id AND member.group_id=p.group_id
                     AND member.location_id=p.location_id
                     AND (member.sign_code GLOB 'DE:274-*' OR member.sign_code GLOB 'DE:274[[]*'))=1
            ORDER BY p.source_id,p.record_key,z.sign_code'''
        for source, key, plate in db.execute(query, PLATE_CODES):
            restricted[f'{source}:{key}'] = plate
    return restricted


def suppress_inventory_rules(db, restricted):
    for sign, plate in restricted.items():
        # Remove successors first. The source record and associated placement remain auditable.
        db.execute('''DELETE FROM traffic_sign_rule_path WHERE rule_id IN
                      (SELECT rule_id FROM traffic_sign_way_rule WHERE sign_id=?)''', (sign,))
        db.execute('DELETE FROM traffic_sign_way_rule WHERE sign_id=?', (sign,))
        db.execute('''UPDATE traffic_sign_association SET status='vehicle_restricted',
            evidence_json=json_set(evidence_json, '$.vehicle_plate', ?) WHERE sign_id=?''', (plate, sign))
